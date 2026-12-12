use image::codecs::jpeg::JpegEncoder;
use image::codecs::png::PngEncoder;
use image::{ExtendedColorType, ImageEncoder, RgbImage, RgbaImage};
use serde::{Deserialize, Serialize};
use std::fs::OpenOptions;
use std::io::{BufWriter, Write};

const MAX_PHOTO_PIXELS: u64 = 24_000_000;
const MAX_PHOTO_MASKS: usize = 8;
const MAX_CLONE_SPOTS: usize = 12;
const MAX_CURVE_POINTS: usize = 8;
/// Centre hue (degrees) of each HSL mixer band, in recipe order:
/// red, orange, yellow, green, aqua, blue, purple, magenta.
const HSL_BAND_CENTERS: [f32; 8] = [0.0, 30.0, 60.0, 120.0, 180.0, 240.0, 270.0, 300.0];
/// Side (pixels) of one cell in the downscaled luminance grid that feeds
/// the Clarity/Texture local-contrast blur. A 24 MP frame needs a
/// ~1500x1000 f32 grid (~6 MB per map), never a second full-res buffer.
const BLUR_GRID_CELL: u32 = 4;
/// Box-blur radii in grid cells: Texture works on fine detail (one cell,
/// ~4 px), Clarity on broader local contrast (four cells, ~16 px).
const TEXTURE_BLUR_RADIUS_CELLS: usize = 1;
const CLARITY_BLUR_RADIUS_CELLS: usize = 4;
/// Linear-stage strengths: the most a slider at +/-1 can move a pixel.
/// Clarity/Texture scale the (luma - blurred luma) detail term; Vignette
/// scales the corner falloff; Grain is the peak encoded-space offset.
const CLARITY_STRENGTH: f32 = 0.5;
const TEXTURE_STRENGTH: f32 = 0.4;
const VIGNETTE_STRENGTH: f32 = 0.75;
const GRAIN_STRENGTH: f32 = 0.12;

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PhotoCloneSpot {
    pub source_x: f32,
    pub source_y: f32,
    pub target_x: f32,
    pub target_y: f32,
    pub radius: f32,
}

impl PhotoCloneSpot {
    fn is_valid(&self) -> bool {
        [self.source_x, self.source_y, self.target_x, self.target_y]
            .into_iter()
            .all(|value| (0.0..=1.0).contains(&value))
            && (0.005..=0.06).contains(&self.radius)
    }
}

#[derive(Debug, Clone, Copy, Deserialize)]
pub struct PhotoCrop {
    pub left: f64,
    pub top: f64,
    pub width: f64,
    pub height: f64,
}

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PhotoMaskShape {
    Radial,
    Linear,
}

#[derive(Debug, Clone, Copy, Deserialize)]
pub struct PhotoMask {
    pub shape: PhotoMaskShape,
    pub center_x: f32,
    pub center_y: f32,
    pub size: f32,
    pub angle: f32,
    pub feather: f32,
    pub exposure: f32,
    pub opacity: f32,
    /// Bounded local adjustments (-1..=1, neutral 0), added after
    /// exposure-only masks. `#[serde(default)]` keeps legacy mask
    /// JSON (which omits them) loading at neutral, and Dart omits
    /// neutral values when serializing, so old recipes round-trip
    /// byte-identically.
    #[serde(default)]
    pub contrast: f32,
    #[serde(default)]
    pub saturation: f32,
    #[serde(default)]
    pub warmth: f32,
}

impl PhotoMask {
    fn is_valid(self) -> bool {
        [self.center_x, self.center_y, self.feather, self.opacity]
            .into_iter()
            .all(|value| (0.0..=1.0).contains(&value))
            && (0.05..=1.0).contains(&self.size)
            && (-180.0..=180.0).contains(&self.angle)
            && (-3.0..=3.0).contains(&self.exposure)
            && (-1.0..=1.0).contains(&self.contrast)
            && (-1.0..=1.0).contains(&self.saturation)
            && (-1.0..=1.0).contains(&self.warmth)
    }

    /// Whether the mask moves any pixel at all: a mask with neutral
    /// exposure *and* neutral bounded adjustments is a no-op and is
    /// skipped entirely (keeping legacy exposure-only behaviour, and
    /// its pixel output, unchanged).
    fn is_active(self) -> bool {
        self.opacity != 0.0
            && (self.exposure != 0.0
                || self.contrast != 0.0
                || self.saturation != 0.0
                || self.warmth != 0.0)
    }
}

/// Per-channel tone curves. Each channel is a list of `[x, y]` control
/// points in `0..=1`; an empty channel is the identity. Non-empty
/// channels must start at x=0, end at x=1 and increase strictly in x.
/// The master curve applies to every channel first, then the
/// red/green/blue curves apply to their own channel.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct PhotoCurves {
    pub master: Vec<[f32; 2]>,
    pub red: Vec<[f32; 2]>,
    pub green: Vec<[f32; 2]>,
    pub blue: Vec<[f32; 2]>,
}

fn curve_is_valid(points: &[[f32; 2]]) -> bool {
    points.is_empty()
        || ((2..=MAX_CURVE_POINTS).contains(&points.len())
            && points.first().is_some_and(|point| point[0] == 0.0)
            && points.last().is_some_and(|point| point[0] == 1.0)
            && points
                .iter()
                .all(|point| (0.0..=1.0).contains(&point[0]) && (0.0..=1.0).contains(&point[1]))
            && points.windows(2).all(|pair| pair[1][0] > pair[0][0]))
}

impl PhotoCurves {
    fn is_valid(&self) -> bool {
        curve_is_valid(&self.master)
            && curve_is_valid(&self.red)
            && curve_is_valid(&self.green)
            && curve_is_valid(&self.blue)
    }
}

/// HSL mixer with eight colour bands. `hue` is a shift in degrees
/// (-180..=180); `saturation` (-1..=1) scales that band's saturation
/// by `1 + value`; `luminance` (-1..=1) shifts lightness by `0.35 * value`.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct PhotoHsl {
    pub hue: [f32; 8],
    pub saturation: [f32; 8],
    pub luminance: [f32; 8],
}

impl PhotoHsl {
    fn is_valid(&self) -> bool {
        self.hue.iter().all(|value| (-180.0..=180.0).contains(value))
            && self
                .saturation
                .iter()
                .all(|value| (-1.0..=1.0).contains(value))
            && self
                .luminance
                .iter()
                .all(|value| (-1.0..=1.0).contains(value))
    }

    fn is_neutral(&self) -> bool {
        self.hue.iter().all(|value| *value == 0.0)
            && self.saturation.iter().all(|value| *value == 0.0)
            && self.luminance.iter().all(|value| *value == 0.0)
    }
}

/// Evaluate a curve at `x` with Catmull-Rom interpolation through the
/// control points. The Flutter editor draws the identical sampling.
fn evaluate_curve(points: &[[f32; 2]], x: f32) -> f32 {
    if points.is_empty() {
        return x;
    }
    let x = x.clamp(0.0, 1.0);
    let segment = points
        .windows(2)
        .position(|pair| x <= pair[1][0])
        .unwrap_or(points.len() - 2);
    let (p1, p2) = (points[segment], points[segment + 1]);
    if p2[0] <= p1[0] {
        return p1[1];
    }
    // Phantom points are mirrored copies of the end segments, so a
    // two-point curve stays exactly linear instead of easing.
    let p0 = if segment == 0 {
        [2.0 * p1[0] - p2[0], 2.0 * p1[1] - p2[1]]
    } else {
        points[segment - 1]
    };
    let p3 = if segment + 2 >= points.len() {
        [2.0 * p2[0] - p1[0], 2.0 * p2[1] - p1[1]]
    } else {
        points[segment + 2]
    };
    let t = (x - p1[0]) / (p2[0] - p1[0]);
    let t2 = t * t;
    let t3 = t2 * t;
    (0.5
        * (2.0 * p1[1] + (-p0[1] + p2[1]) * t
            + (2.0 * p0[1] - 5.0 * p1[1] + 4.0 * p2[1] - p3[1]) * t2
            + (-p0[1] + 3.0 * p1[1] - 3.0 * p2[1] + p3[1]) * t3))
        .clamp(0.0, 1.0)
}

fn curve_lut(points: &[[f32; 2]]) -> [f32; 256] {
    let mut lut = [0.0; 256];
    for (index, entry) in lut.iter_mut().enumerate() {
        *entry = evaluate_curve(points, index as f32 / 255.0);
    }
    lut
}

fn sample_lut(lut: &[f32; 256], value: f32) -> f32 {
    let scaled = value.clamp(0.0, 1.0) * 255.0;
    let lower = scaled.floor() as usize;
    if lower >= 255 {
        return lut[255];
    }
    let fraction = scaled - lower as f32;
    lut[lower] + (lut[lower + 1] - lut[lower]) * fraction
}

fn rgb_to_hsl([r, g, b]: [f32; 3]) -> [f32; 3] {
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let lightness = (max + min) / 2.0;
    let delta = max - min;
    if delta == 0.0 {
        return [0.0, 0.0, lightness];
    }
    let saturation = if lightness > 0.5 {
        delta / (2.0 - max - min)
    } else {
        delta / (max + min)
    };
    let hue = if max == r {
        60.0 * (((g - b) / delta) % 6.0)
    } else if max == g {
        60.0 * ((b - r) / delta + 2.0)
    } else {
        60.0 * ((r - g) / delta + 4.0)
    };
    [hue.rem_euclid(360.0), saturation, lightness]
}

fn hsl_to_rgb([hue, saturation, lightness]: [f32; 3]) -> [f32; 3] {
    let chroma = (1.0 - (2.0 * lightness - 1.0).abs()) * saturation;
    let sector = (hue.rem_euclid(360.0) / 60.0) % 6.0;
    let x = chroma * (1.0 - (sector % 2.0 - 1.0).abs());
    let offset = lightness - chroma / 2.0;
    let (r, g, b) = match sector as u8 {
        0 => (chroma, x, 0.0),
        1 => (x, chroma, 0.0),
        2 => (0.0, chroma, x),
        3 => (0.0, x, chroma),
        4 => (x, 0.0, chroma),
        _ => (chroma, 0.0, x),
    };
    [r + offset, g + offset, b + offset]
}

fn apply_hsl(rgb: [f32; 3], hsl: &PhotoHsl) -> [f32; 3] {
    let [hue, saturation, lightness] = rgb_to_hsl(rgb);
    let mut weight_sum = 0.0;
    let mut hue_shift = 0.0;
    let mut saturation_shift = 0.0;
    let mut luminance_shift = 0.0;
    for band in 0..8 {
        let distance = (hue - HSL_BAND_CENTERS[band] + 540.0)
            .rem_euclid(360.0)
            - 180.0;
        let weight = (1.0 - distance.abs() / 60.0).max(0.0);
        weight_sum += weight;
        hue_shift += weight * hsl.hue[band];
        saturation_shift += weight * hsl.saturation[band];
        luminance_shift += weight * hsl.luminance[band];
    }
    if weight_sum == 0.0 {
        return rgb;
    }
    let hue = hue + hue_shift / weight_sum;
    let saturation = (saturation * (1.0 + saturation_shift / weight_sum)).clamp(0.0, 1.0);
    let lightness = (lightness + luminance_shift / weight_sum * 0.35).clamp(0.0, 1.0);
    hsl_to_rgb([hue, saturation, lightness])
}

/// Smoothstep on `edge0..=edge1` clamped to 0..1: 0 below the range,
/// 1 above it, cubic Hermite in between.
fn smoothstep01(edge0: f32, edge1: f32, value: f32) -> f32 {
    let t = ((value - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// Additive linear-light tone delta shared by every channel, derived
/// from the pixel luminance. The weights are indexed by perceptual
/// luminance `sqrt(l)` (a gamma-1/2 approximation), so the bands line
/// up with what the eye calls shadow/midtone/highlight in the encoded
/// image rather than clustering at the top of the linear range:
///
/// * Shadows  (+/-0.35): weight `1 - smoothstep(0.00, 0.50, sqrt(l))` —
///   full strength at black, gone by encoded mid-grey, so +1 lifts
///   shadows and grips them at -1 without touching whites.
/// * Highlights (+/-0.35): weight `smoothstep(0.50, 1.00, sqrt(l))` —
///   the mirror image in the upper half.
/// * Blacks (+/-0.25): weight `1 - smoothstep(0.00, 0.25, sqrt(l))` —
///   moves the black point: +1 raises near-blacks, -1 crushes them.
/// * Whites (+/-0.25): weight `smoothstep(0.75, 1.00, sqrt(l))` —
///   moves the white point: +1 pushes near-whites toward clipping,
///   -1 pulls the top end down to grey.
///
/// Adding the same delta to R/G/B preserves channel differences (hue);
/// the existing contrast stage clamps the result into 0..1.
fn tone_delta(luminance: f32, recipe: &PhotoRecipe) -> f32 {
    let l = luminance.clamp(0.0, 1.0).sqrt();
    recipe.shadows * 0.35 * (1.0 - smoothstep01(0.0, 0.5, l))
        + recipe.highlights * 0.35 * smoothstep01(0.5, 1.0, l)
        + recipe.blacks * 0.25 * (1.0 - smoothstep01(0.0, 0.25, l))
        + recipe.whites * 0.25 * smoothstep01(0.75, 1.0, l)
}

/// Separable box blur (edge-replicated) over the low-res luminance grid.
/// Direct summation is fine at grid sizes: at most ~1.5 M cells times a
/// 9-tap window per pass.
fn box_blur_grid(source: &[f32], width: usize, height: usize, radius: usize) -> Vec<f32> {
    if radius == 0 || width == 0 || height == 0 {
        return source.to_vec();
    }
    let span = (2 * radius + 1) as f32;
    let mut tmp = vec![0.0; source.len()];
    for y in 0..height {
        for x in 0..width {
            let mut sum = 0.0;
            for k in -(radius as i32)..=(radius as i32) {
                let sx = (x as i32 + k).clamp(0, width as i32 - 1) as usize;
                sum += source[y * width + sx];
            }
            tmp[y * width + x] = sum / span;
        }
    }
    let mut blurred = vec![0.0; source.len()];
    for y in 0..height {
        for x in 0..width {
            let mut sum = 0.0;
            for k in -(radius as i32)..=(radius as i32) {
                let sy = (y as i32 + k).clamp(0, height as i32 - 1) as usize;
                sum += tmp[sy * width + x];
            }
            blurred[y * width + x] = sum / span;
        }
    }
    blurred
}

/// Bilinear sample of a blurred grid at fractional cell coordinates
/// (already centred: pixel centre maps to `(px + 0.5) / cell - 0.5`).
fn sample_grid(grid: &[f32], width: usize, height: usize, gx: f32, gy: f32) -> f32 {
    let x = gx.clamp(0.0, (width - 1) as f32);
    let y = gy.clamp(0.0, (height - 1) as f32);
    let x0 = x.floor() as usize;
    let y0 = y.floor() as usize;
    let x1 = (x0 + 1).min(width - 1);
    let y1 = (y0 + 1).min(height - 1);
    let fx = x - x0 as f32;
    let fy = y - y0 as f32;
    let top = grid[y0 * width + x0] * (1.0 - fx) + grid[y0 * width + x1] * fx;
    let bottom = grid[y1 * width + x0] * (1.0 - fx) + grid[y1 * width + x1] * fx;
    top * (1.0 - fy) + bottom * fy
}

/// Deterministic grain hash in 0..1 derived only from the rendered
/// pixel coordinates (integer avalanche mix). Same coordinates always
/// produce the same value, so re-renders at one size are byte-stable
/// and preview/export share the same distribution and mean; there is
/// no RNG state anywhere in the render path.
fn grain_unit(x: u32, y: u32) -> f32 {
    let mut hash = x
        .wrapping_mul(0x8da6_b343)
        .wrapping_add(y.wrapping_mul(0xd816_3841))
        .wrapping_add(0x9e37_79b9);
    hash ^= hash >> 16;
    hash = hash.wrapping_mul(0x7feb_352d);
    hash ^= hash >> 15;
    hash = hash.wrapping_mul(0x846c_a68b);
    hash ^= hash >> 16;
    (hash >> 8) as f32 / 16_777_216.0
}

fn deserialize_masks<'de, D>(deserializer: D) -> Result<Vec<PhotoMask>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum SavedMasks {
        Stack(Vec<PhotoMask>),
        Single(PhotoMask),
    }
    Ok(match Option::<SavedMasks>::deserialize(deserializer)? {
        Some(SavedMasks::Stack(masks)) => masks,
        Some(SavedMasks::Single(mask)) => vec![mask],
        None => Vec::new(),
    })
}

#[derive(Debug, Clone, Deserialize)]
pub struct PhotoRecipe {
    pub crop: PhotoCrop,
    pub quarter_turns: u8,
    pub flip_horizontal: bool,
    pub flip_vertical: bool,
    pub exposure: f32,
    pub contrast: f32,
    pub saturation: f32,
    pub warmth: f32,
    /// Tone controls (-1..1 unless noted); all neutral 0 in legacy
    /// recipes. Highlights/Shadows/Whites/Blacks are smooth
    /// per-luminance linear deltas applied before contrast (see
    /// `tone_delta`); Vibrance scales saturation by
    /// `1 + value * (1 - current saturation)`; Clarity/Texture add
    /// scaled (luma - blurred luma) detail; Vignette darkens (+) or
    /// brightens (-) the corners; Grain is 0..1 monochrome grain.
    #[serde(default)]
    pub highlights: f32,
    #[serde(default)]
    pub shadows: f32,
    #[serde(default)]
    pub whites: f32,
    #[serde(default)]
    pub blacks: f32,
    #[serde(default)]
    pub vibrance: f32,
    #[serde(default)]
    pub clarity: f32,
    #[serde(default)]
    pub texture: f32,
    #[serde(default)]
    pub vignette: f32,
    #[serde(default)]
    pub grain: f32,
    #[serde(default, alias = "mask", deserialize_with = "deserialize_masks")]
    pub masks: Vec<PhotoMask>,
    #[serde(default)]
    pub clone_spots: Vec<PhotoCloneSpot>,
    #[serde(default)]
    pub curves: PhotoCurves,
    #[serde(default)]
    pub hsl: PhotoHsl,
}

impl PhotoRecipe {
    fn validate(&self) -> Result<(), String> {
        let PhotoCrop {
            left,
            top,
            width,
            height,
        } = self.crop;
        if ![left, top, width, height].into_iter().all(f64::is_finite)
            || left < 0.0
            || top < 0.0
            || width <= 0.0
            || height <= 0.0
            || left + width > 1.000000001
            || top + height > 1.000000001
            || self.quarter_turns > 3
            || !(-3.0..=3.0).contains(&self.exposure)
            || ![
                self.contrast,
                self.saturation,
                self.warmth,
                self.highlights,
                self.shadows,
                self.whites,
                self.blacks,
                self.vibrance,
                self.clarity,
                self.texture,
                self.vignette,
            ]
            .into_iter()
            .all(|value| (-1.0..=1.0).contains(&value))
            || !(0.0..=1.0).contains(&self.grain)
            || self.masks.len() > MAX_PHOTO_MASKS
            || self.masks.iter().any(|mask| !mask.is_valid())
            || self.clone_spots.len() > MAX_CLONE_SPOTS
            || self.clone_spots.iter().any(|spot| !spot.is_valid())
            || !self.curves.is_valid()
            || !self.hsl.is_valid()
        {
            return Err("Invalid photo edit recipe".into());
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PhotoFormat {
    Jpeg,
    Png,
}

#[derive(Debug, Serialize)]
pub struct PhotoDimensions {
    pub width: u32,
    pub height: u32,
}

pub fn probe(source: &str) -> Result<PhotoDimensions, String> {
    let image = crate::decoder::still_image::load_oriented(source, Some(MAX_PHOTO_PIXELS))?;
    Ok(PhotoDimensions {
        width: image.width(),
        height: image.height(),
    })
}

fn apply_clone_spots(
    image: &mut image::ImageBuffer<image::Rgba<u16>, Vec<u16>>,
    spots: &[PhotoCloneSpot],
) {
    let width = image.width() as i32;
    let height = image.height() as i32;
    let radius_scale = width.min(height) as f32;
    // Read only the needed source tiles before writing, so overlapping repairs
    // always sample the original and never copy an earlier retouch.
    let patches = spots.iter().filter_map(|spot| {
        let x = spot.target_x * width as f32;
        let y = spot.target_y * height as f32;
        let dx = (spot.source_x * width as f32 - x).round() as i32;
        let dy = (spot.source_y * height as f32 - y).round() as i32;
        let radius = (spot.radius * radius_scale).max(1.0);
        let left = ((x - radius).floor() as i32).max(0).max(-dx);
        let top = ((y - radius).floor() as i32).max(0).max(-dy);
        let right = ((x + radius).ceil() as i32).min(width).min(width - dx);
        let bottom = ((y + radius).ceil() as i32).min(height).min(height - dy);
        if (dx == 0 && dy == 0) || left >= right || top >= bottom {
            return None;
        }
        let source = image::imageops::crop_imm(
            image, (left + dx) as u32, (top + dy) as u32,
            (right - left) as u32, (bottom - top) as u32,
        ).to_image();
        Some((left as u32, top as u32, x, y, radius, source))
    }).collect::<Vec<_>>();
    for (left, top, x, y, radius, source) in patches {
        for (u, v, pixel) in source.enumerate_pixels() {
            let column = left + u;
            let row = top + v;
            let distance = (column as f32 + 0.5 - x).hypot(row as f32 + 0.5 - y);
            let t = ((1.0 - distance / radius) / 0.45).clamp(0.0, 1.0);
            let weight = t * t * (3.0 - 2.0 * t) * (f32::from(pixel[3]) / 65535.0);
            let target = image.get_pixel_mut(column, row);
            for channel in 0..3 {
                let previous = f32::from(target[channel]);
                target[channel] = (previous + (f32::from(pixel[channel]) - previous) * weight)
                    .round() as u16;
            }
        }
    }
}

pub fn render(
    source: &str,
    destination: &str,
    recipe: PhotoRecipe,
    format: PhotoFormat,
    preview_size: Option<u32>,
) -> Result<PhotoDimensions, String> {
    recipe.validate()?;
    if preview_size.is_some_and(|size| !(32..=2048).contains(&size)) {
        return Err("Preview edge must be between 32 and 2048 pixels".into());
    }
    let mut image = crate::decoder::still_image::load_oriented(source, Some(MAX_PHOTO_PIXELS))?;
    if !recipe.clone_spots.is_empty() {
        let mut pixels = image.into_rgba16();
        apply_clone_spots(&mut pixels, &recipe.clone_spots);
        image = image::DynamicImage::ImageRgba16(pixels);
    }
    let source_width = image.width();
    let source_height = image.height();
    let width = source_width;
    let height = source_height;
    let crop = recipe.crop;
    let left = ((crop.left * f64::from(width)).round() as u32).min(width - 1);
    let top = ((crop.top * f64::from(height)).round() as u32).min(height - 1);
    let right =
        (((crop.left + crop.width) * f64::from(width)).round() as u32).clamp(left + 1, width);
    let bottom =
        (((crop.top + crop.height) * f64::from(height)).round() as u32).clamp(top + 1, height);
    if (left, top, right, bottom) != (0, 0, width, height) {
        image = image.crop_imm(left, top, right - left, bottom - top);
    }
    if let Some(size) = preview_size {
        if image.width().max(image.height()) > size {
            image = image.thumbnail(size, size);
        }
    }
    image = match recipe.quarter_turns {
        1 => image.rotate90(),
        2 => image.rotate180(),
        3 => image.rotate270(),
        _ => image,
    };
    if recipe.flip_horizontal {
        image = image.fliph();
    }
    if recipe.flip_vertical {
        image = image.flipv();
    }
    let width = image.width();
    let height = image.height();
    let image = image.into_rgba16();
    let gain = 2.0_f32.powf(recipe.exposure);
    let masks = recipe
        .masks
        .iter()
        .filter(|mask| mask.is_active())
        .map(|mask| (mask, mask.angle.to_radians().sin_cos()))
        .collect::<Vec<_>>();
    let short_edge = source_width.min(source_height) as f32;
    // Curves and the HSL mixer run on the encoded (sRGB) values after
    // exposure/contrast, shared by preview and export renders alike.
    let master_lut = curve_lut(&recipe.curves.master);
    let channel_luts = [
        curve_lut(&recipe.curves.red),
        curve_lut(&recipe.curves.green),
        curve_lut(&recipe.curves.blue),
    ];
    let hsl_neutral = recipe.hsl.is_neutral();
    // Per-pixel mask field for one rendered pixel: the exposure gain
    // plus the blended bounded adjustments (contrast, saturation,
    // warmth). Shared by the Clarity/Texture blur-map pre-pass and the
    // main pass, so local detail is measured against the same gain
    // (and warmth) the pixel is drawn with.
    //
    // Formulation (identity-preserving by construction):
    // - Each mask contributes `weight = smoothstep(position) * opacity`
    //   (0..1) from the same radial/linear falloff as before.
    // - Exposure keeps its legacy meaning exactly: stops are summed
    //   (`Σ weight * exposure`) and exponentiated, so an exposure-only
    //   mask renders pixel-identically to before this change.
    // - Bounded parameters accumulate as a weighted sum
    //   (`Σ weight * value`), clamped to [-1, 1]. No output-space mix
    //   is applied afterwards: the weight is already folded into the
    //   parameter (just as exposure folds it into the stops), so a
    //   mix would apply the feather twice. Consequences:
    //   * all-neutral parameters sum to exactly 0 -> identity;
    //   * one mask at weight 1 contributes its raw value, so at
    //     global-neutral it applies exactly the global formula below;
    //   * two opposite masks at full weight cancel in the overlap
    //     (mirroring the exposure-stop cancellation), and matching
    //     masks saturate at the ±1 bound instead of compounding.
    let pixel_mask = |index: usize| -> (f32, f32, f32, f32) {
        if masks.is_empty() {
            (gain, 0.0, 0.0, 0.0)
        } else {
            let mut u = ((index % width as usize) as f32 + 0.5) / width as f32;
            let mut v = ((index / width as usize) as f32 + 0.5) / height as f32;
            if recipe.flip_horizontal {
                u = 1.0 - u;
            }
            if recipe.flip_vertical {
                v = 1.0 - v;
            }
            let (u, v) = match recipe.quarter_turns {
                1 => (v, 1.0 - u),
                2 => (1.0 - u, 1.0 - v),
                3 => (1.0 - v, u),
                _ => (u, v),
            };
            let x = left as f32 + u * (right - left) as f32;
            let y = top as f32 + v * (bottom - top) as f32;
            let mut stops = 0.0f32;
            let mut contrast = 0.0f32;
            let mut saturation = 0.0f32;
            let mut warmth = 0.0f32;
            for (mask, (sin, cos)) in &masks {
                let dx = (x - mask.center_x * source_width as f32) / short_edge;
                let dy = (y - mask.center_y * source_height as f32) / short_edge;
                let edge = match mask.shape {
                    PhotoMaskShape::Radial => mask.size - dx.hypot(dy),
                    PhotoMaskShape::Linear => dx * cos + dy * sin,
                };
                let position = match mask.shape {
                    PhotoMaskShape::Radial if mask.feather == 0.0 => {
                        if edge >= 0.0 {
                            1.0
                        } else {
                            0.0
                        }
                    }
                    PhotoMaskShape::Radial => edge / (mask.size * mask.feather),
                    PhotoMaskShape::Linear => 0.5 + edge / mask.size,
                };
                let t = position.clamp(0.0, 1.0);
                let smoothstep = t * t * (3.0 - 2.0 * t);
                let weight = smoothstep * mask.opacity;
                // Exposure keeps the legacy multiplication order
                // (`exposure * opacity * weight`) so exposure-only
                // masks stay pixel-identical; the bounded sums reuse
                // the same combined weight.
                stops += mask.exposure * mask.opacity * smoothstep;
                contrast += mask.contrast * weight;
                saturation += mask.saturation * weight;
                warmth += mask.warmth * weight;
            }
            (
                gain * stops.exp2(),
                contrast.clamp(-1.0, 1.0),
                saturation.clamp(-1.0, 1.0),
                warmth.clamp(-1.0, 1.0),
            )
        }
    };
    // Encoded (sRGB) sample -> linear light, scaled by `scale`.
    let decode_linear = |code: u16, scale: f32| -> f32 {
        let sample = f32::from(code) / 65535.0;
        let linear = if sample <= 0.04045 {
            sample / 12.92
        } else {
            ((sample + 0.055) / 1.055).powf(2.4)
        };
        linear * scale
    };
    // Clarity/Texture: box-average the tone-adjusted luminance into a
    // low-res grid once, box-blur the grid at the Texture (fine) and
    // Clarity (wide) radii, and upsample bilinearly in the main pass.
    // Both sliders neutral skips the pre-pass entirely.
    let needs_clarity = recipe.clarity != 0.0;
    let needs_texture = recipe.texture != 0.0;
    let (clarity_map, texture_map, blur_width, blur_height) =
        if needs_clarity || needs_texture {
            let blur_width = width.div_ceil(BLUR_GRID_CELL) as usize;
            let blur_height = height.div_ceil(BLUR_GRID_CELL) as usize;
            let mut grid = vec![0.0f32; blur_width * blur_height];
            for (index, pixel) in image.as_raw().chunks_exact(4).enumerate() {
                let (with_gain, _, _, mask_warmth) = pixel_mask(index);
                let [r, g, b] = [pixel[0], pixel[1], pixel[2]]
                    .map(|code| decode_linear(code, with_gain));
                // Same effective warmth as the main pass: the global
                // slider plus the blended mask warmth, clamped to the
                // slider's range (see the mask-field comment above).
                let warmth = (recipe.warmth + mask_warmth).clamp(-1.0, 1.0);
                let r = r * (1.0 + warmth * 0.18);
                let b = b * (1.0 - warmth * 0.18);
                let luminance = r * 0.2126 + g * 0.7152 + b * 0.0722;
                let cell_x = ((index % width as usize) as u32 / BLUR_GRID_CELL) as usize;
                let cell_y = ((index / width as usize) as u32 / BLUR_GRID_CELL) as usize;
                grid[cell_y * blur_width + cell_x] += luminance + tone_delta(luminance, &recipe);
            }
            for cell_y in 0..blur_height {
                let cell_height = (height
                    .min((cell_y as u32 + 1) * BLUR_GRID_CELL)
                    - cell_y as u32 * BLUR_GRID_CELL) as f32;
                for cell_x in 0..blur_width {
                    let cell_width = (width
                        .min((cell_x as u32 + 1) * BLUR_GRID_CELL)
                        - cell_x as u32 * BLUR_GRID_CELL) as f32;
                    grid[cell_y * blur_width + cell_x] /= cell_width * cell_height;
                }
            }
            let texture_map = if needs_texture {
                box_blur_grid(&grid, blur_width, blur_height, TEXTURE_BLUR_RADIUS_CELLS)
            } else {
                Vec::new()
            };
            let clarity_map = if needs_clarity {
                box_blur_grid(&grid, blur_width, blur_height, CLARITY_BLUR_RADIUS_CELLS)
            } else {
                Vec::new()
            };
            (clarity_map, texture_map, blur_width, blur_height)
        } else {
            (Vec::new(), Vec::new(), 0, 0)
        };
    let adjust = |(index, pixel): (usize, &[u16])| -> [u8; 4] {
        // Effective parameters: each bounded mask adjustment adds to
        // its global counterpart and clamps back to the slider range,
        // then runs through the exact global formula at the exact
        // global stage. Application order is therefore: exposure gain
        // (already in `with_gain`) -> warmth -> tone/clarity/vignette
        // -> saturation+contrast -> HSL/curves/grain. At global
        // neutral a full-weight mask value equals the same global
        // slider value; at mask neutral the effective value is the
        // global one bit-for-bit, so legacy recipes render unchanged.
        let (with_gain, mask_contrast, mask_saturation, mask_warmth) = pixel_mask(index);
        let effective_warmth = (recipe.warmth + mask_warmth).clamp(-1.0, 1.0);
        let effective_saturation = (recipe.saturation + mask_saturation).clamp(-1.0, 1.0);
        let effective_contrast = (recipe.contrast + mask_contrast).clamp(-1.0, 1.0);
        let [r, g, b] = [pixel[0], pixel[1], pixel[2]].map(|code| decode_linear(code, with_gain));
        let r = r * (1.0 + effective_warmth * 0.18);
        let b = b * (1.0 - effective_warmth * 0.18);
        let luminance = r * 0.2126 + g * 0.7152 + b * 0.0722;
        // Highlights/Shadows/Whites/Blacks: one luminance-weighted
        // delta (see `tone_delta`) added to every channel, before
        // contrast, so hue survives and only tonal placement moves.
        let tone = tone_delta(luminance, &recipe);
        let [mut r, mut g, mut b] = [r + tone, g + tone, b + tone];
        // Clarity/Texture local contrast: detail is how far the pixel
        // sits from its blurred neighbourhood mean; adding it back
        // scaled by the slider pushes edges apart (+), or together
        // when negative (softer local contrast).
        if needs_clarity || needs_texture {
            let gx = ((index % width as usize) as f32 + 0.5) / BLUR_GRID_CELL as f32 - 0.5;
            let gy = ((index / width as usize) as f32 + 0.5) / BLUR_GRID_CELL as f32 - 0.5;
            let toned = luminance + tone;
            let mut detail = 0.0;
            if needs_clarity {
                detail += recipe.clarity
                    * CLARITY_STRENGTH
                    * (toned - sample_grid(&clarity_map, blur_width, blur_height, gx, gy));
            }
            if needs_texture {
                detail += recipe.texture
                    * TEXTURE_STRENGTH
                    * (toned - sample_grid(&texture_map, blur_width, blur_height, gx, gy));
            }
            r += detail;
            g += detail;
            b += detail;
        }
        // Vignette: radial falloff from the rendered centre (0) to the
        // corner (1); + darkens corners, - brightens them, maximum
        // VIGNETTE_STRENGTH at the corner for a slider at +/-1.
        if recipe.vignette != 0.0 {
            let u = ((index % width as usize) as f32 + 0.5) / width as f32;
            let v = ((index / width as usize) as f32 + 0.5) / height as f32;
            let radius = (((u - 0.5) * (u - 0.5) + (v - 0.5) * (v - 0.5)).sqrt()
                / std::f32::consts::FRAC_1_SQRT_2)
                .clamp(0.0, 1.0);
            let factor = 1.0 - recipe.vignette * VIGNETTE_STRENGTH * smoothstep01(0.0, 1.0, radius);
            r *= factor;
            g *= factor;
            b *= factor;
        }
        let luminance = r * 0.2126 + g * 0.7152 + b * 0.0722;
        // Vibrance: the saturation multiplier grows by
        // `vibrance * (1 - current saturation)`, where current
        // saturation is the HSB ratio (max-min)/max of this pixel.
        // Muted pixels have room to gain colour; already-saturated
        // pixels (ratio near 1, e.g. skin-adjacent saturated colour)
        // are progressively protected, in both directions.
        let brightest = r.max(g).max(b);
        let darkest = r.min(g).min(b);
        let current_saturation = if brightest > 0.0 {
            ((brightest - darkest) / brightest).clamp(0.0, 1.0)
        } else {
            0.0
        };
        let saturation_factor =
            (1.0 + effective_saturation) * (1.0 + recipe.vibrance * (1.0 - current_saturation));
        let encoded = [r, g, b].map(|sample| {
            let saturated = luminance + (sample - luminance) * saturation_factor;
            let contrasted = (saturated - 0.18) * (1.0 + effective_contrast) + 0.18;
            let linear = contrasted.clamp(0.0, 1.0);
            if linear <= 0.0031308 {
                linear * 12.92
            } else {
                1.055 * linear.powf(1.0 / 2.4) - 0.055
            }
        });
        let encoded = if hsl_neutral {
            encoded
        } else {
            apply_hsl(encoded, &recipe.hsl)
        };
        let mut curved = encoded;
        for channel in 0..3 {
            curved[channel] =
                sample_lut(&channel_luts[channel], sample_lut(&master_lut, encoded[channel]));
        }
        // Grain last, in encoded space after the curves: one
        // monochrome offset (identical on R/G/B, so no colour speckle)
        // from the deterministic per-pixel hash. Uniform in
        // +/-GRAIN_STRENGTH at grain=1, so the mean is preserved.
        let grain = if recipe.grain == 0.0 {
            0.0
        } else {
            let px = (index % width as usize) as u32;
            let py = (index / width as usize) as u32;
            (grain_unit(px, py) - 0.5) * 2.0 * recipe.grain * GRAIN_STRENGTH
        };
        let [r, g, b] =
            curved.map(|sample| ((sample + grain).clamp(0.0, 1.0) * 255.0).round() as u8);
        [r, g, b, ((u32::from(pixel[3]) + 128) / 257) as u8]
    };

    // The caller owns a private temporary directory. Refuse an existing
    // destination so a failed encode cannot overwrite any original.
    let output = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(destination)
        .map_err(|error| format!("Could not create photo output: {error}"))?;
    let encoded = (|| -> Result<(), String> {
        let mut output = BufWriter::new(output);
        match format {
            PhotoFormat::Png => {
                let pixels: Vec<u8> = image
                    .as_raw()
                    .chunks_exact(4)
                    .enumerate()
                    .flat_map(adjust)
                    .collect();
                let image = RgbaImage::from_raw(width, height, pixels)
                    .ok_or("Invalid edited photo size")?;
                PngEncoder::new(&mut output)
                    .write_image(image.as_raw(), width, height, ExtendedColorType::Rgba8)
                    .map_err(|error| format!("PNG encoding failed: {error}"))?;
            }
            PhotoFormat::Jpeg => {
                let pixels: Vec<u8> = image
                    .as_raw()
                    .chunks_exact(4)
                    .enumerate()
                    .flat_map(|pixel| {
                        let [r, g, b, alpha] = adjust(pixel);
                        let alpha = u16::from(alpha);
                        [r, g, b].map(|color| {
                            ((u16::from(color) * alpha + 255 * (255 - alpha) + 127) / 255) as u8
                        })
                    })
                    .collect();
                let image =
                    RgbImage::from_raw(width, height, pixels).ok_or("Invalid edited photo size")?;
                JpegEncoder::new_with_quality(&mut output, 94)
                    .encode(image.as_raw(), width, height, ExtendedColorType::Rgb8)
                    .map_err(|error| format!("JPEG encoding failed: {error}"))?;
            }
        }
        output
            .flush()
            .map_err(|error| format!("Could not write photo: {error}"))
    })();
    if let Err(error) = encoded {
        let _ = std::fs::remove_file(destination);
        return Err(error);
    }
    Ok(PhotoDimensions { width, height })
}
