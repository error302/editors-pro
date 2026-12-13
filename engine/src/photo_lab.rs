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
/// Brush-mask caps: at most 64 strokes and 200 points in total per mask
/// (the editor decimates pointer input before a stroke is committed).
const MAX_BRUSH_STROKES: usize = 64;
const MAX_BRUSH_POINTS: usize = 200;
/// Unsharp detail strength at `sharpen_amount = 1` (detail term is
/// `luma - blurred luma`, from the Texture or Clarity blur grid).
const SHARPEN_STRENGTH: f32 = 0.6;
/// Per-zone colour-grading offset at a slider value of +/-1, in linear
/// light, scaled by the zone weight (see `grading_offsets`).
const GRADING_STRENGTH: f32 = 0.15;
/// Keystone strength at a perspective slider of +/-1: the projective
/// denominator is `1 - PERSPECTIVE_STRENGTH * slider * coord`.
const PERSPECTIVE_STRENGTH: f32 = 0.35;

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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PhotoMaskShape {
    Radial,
    Linear,
    Brush,
}

/// One painted brush stroke. Points are `[x, y]` fractions of the
/// orientation-corrected original image (0..=1), in painting order;
/// the stroke is the union of discs swept along the segments between
/// consecutive points (a lone point is a single disc). Documented
/// erase representation: each stroke carries an `erase` flag (serde
/// default false); erase strokes rasterize into a separate field and
/// the effective brush weight is `paint * (1 - erase)`, so erasing
/// subtracts from what was painted without rewriting paint strokes —
/// and "undo stroke" is simply dropping the last stroke of either kind.
#[derive(Debug, Clone, Deserialize)]
pub struct PhotoBrushStroke {
    #[serde(default)]
    pub erase: bool,
    pub points: Vec<[f32; 2]>,
}

impl PhotoBrushStroke {
    fn is_valid(&self) -> bool {
        !self.points.is_empty()
            && self.points.len() <= MAX_BRUSH_POINTS
            && self
                .points
                .iter()
                .all(|point| (0.0..=1.0).contains(&point[0]) && (0.0..=1.0).contains(&point[1]))
    }
}

#[derive(Debug, Clone, Deserialize)]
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
    /// Paint strokes for `PhotoMaskShape::Brush` only (serde default
    /// empty, so legacy masks load unchanged). For a brush mask,
    /// `size` is the brush radius as a fraction of the original short
    /// edge (0.005..=0.5) and `feather` is the soft-edge fraction of
    /// that radius; `center_x/center_y/angle` are unused.
    #[serde(default)]
    pub strokes: Vec<PhotoBrushStroke>,
}

impl Default for PhotoMask {
    fn default() -> Self {
        PhotoMask {
            shape: PhotoMaskShape::Radial,
            center_x: 0.5,
            center_y: 0.5,
            size: 0.35,
            angle: 0.0,
            feather: 0.5,
            exposure: 0.0,
            opacity: 1.0,
            contrast: 0.0,
            saturation: 0.0,
            warmth: 0.0,
            strokes: Vec::new(),
        }
    }
}

impl PhotoMask {
    fn is_valid(&self) -> bool {
        let common = [self.center_x, self.center_y, self.feather, self.opacity]
            .into_iter()
            .all(|value| (0.0..=1.0).contains(&value))
            && (-180.0..=180.0).contains(&self.angle)
            && (-3.0..=3.0).contains(&self.exposure)
            && (-1.0..=1.0).contains(&self.contrast)
            && (-1.0..=1.0).contains(&self.saturation)
            && (-1.0..=1.0).contains(&self.warmth);
        if !common {
            return false;
        }
        match self.shape {
            PhotoMaskShape::Brush => {
                (0.005..=0.5).contains(&self.size)
                    && self.strokes.len() <= MAX_BRUSH_STROKES
                    && self
                        .strokes
                        .iter()
                        .map(|stroke| stroke.points.len())
                        .sum::<usize>()
                        <= MAX_BRUSH_POINTS
                    && self.strokes.iter().all(|stroke| stroke.is_valid())
            }
            _ => (0.05..=1.0).contains(&self.size) && self.strokes.is_empty(),
        }
    }

    /// Whether the mask moves any pixel at all: a mask with neutral
    /// exposure *and* neutral bounded adjustments is a no-op and is
    /// skipped entirely (keeping legacy exposure-only behaviour, and
    /// its pixel output, unchanged). A brush mask additionally needs
    /// at least one paint stroke (erase-only brushes subtract nothing).
    fn is_active(&self) -> bool {
        self.opacity != 0.0
            && (self.exposure != 0.0
                || self.contrast != 0.0
                || self.saturation != 0.0
                || self.warmth != 0.0)
            && (self.shape != PhotoMaskShape::Brush
                || self
                    .strokes
                    .iter()
                    .any(|stroke| !stroke.erase && !stroke.points.is_empty()))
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

/// Per-zone colour-grading tints: shadows/midtones/highlights, each an
/// `[r, g, b]` offset in -1..=1 (neutral 0). Applied in linear light
/// scaled by `GRADING_STRENGTH` and by the same perceptual-luminance
/// zone weights as `tone_delta` (see `grading_offsets`).
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct PhotoGrading {
    pub shadows: [f32; 3],
    pub midtones: [f32; 3],
    pub highlights: [f32; 3],
}

impl PhotoGrading {
    fn is_valid(&self) -> bool {
        [self.shadows, self.midtones, self.highlights]
            .into_iter()
            .flatten()
            .all(|value| (-1.0..=1.0).contains(&value))
    }

    pub fn is_neutral(&self) -> bool {
        self.shadows.iter().chain(&self.midtones).chain(&self.highlights).all(|value| *value == 0.0)
    }
}

/// White-balance gains in linear light for `temp`/`tint` (-1..=1;
/// the editor sliders present them as -100..100). Temp moves red vs
/// blue around a fixed green (warm/cool); Tint moves green vs
/// magenta (green up, red/blue down a little). At 0/0 every gain is
/// exactly 1, so existing Warmth recipes render bit-identically:
/// Temp/Tint are additional gains applied *before* the legacy Warmth
/// stage, which is unchanged.
fn wb_gains(temp: f32, tint: f32) -> [f32; 3] {
    [
        (1.0 + temp * 0.25) * (1.0 - tint * 0.09),
        1.0 + tint * 0.18,
        (1.0 - temp * 0.25) * (1.0 - tint * 0.09),
    ]
}

/// Weighted-luma for the B&W mixer. Each slider `s` (-1..=1) scales
/// its Rec.709-derived base weight by `1 + s` (0..2): red/green/blue
/// use their luma weights, yellow/cyan/magenta use the mean of their
/// two channel weights and the mean of their two channels. The mix
/// is normalized by the effective weight sum, so a neutral grey
/// keeps its brightness at any slider setting; -100 on a channel
/// removes it from the mix. All -1 (denominator 0) falls back to
/// plain Rec.709 luma.
fn mono_luma(r: f32, g: f32, b: f32, weights: &[f32; 6]) -> f32 {
    const BASE: [f32; 6] = [0.2126, 0.7152, 0.0722, 0.4639, 0.3937, 0.1424];
    let components = [r, g, b, (r + g) / 2.0, (g + b) / 2.0, (r + b) / 2.0];
    let (mut numerator, mut denominator) = (0.0f32, 0.0f32);
    for index in 0..6 {
        let weight = BASE[index] * (1.0 + weights[index]);
        numerator += weight * components[index];
        denominator += weight;
    }
    if denominator <= 0.0 {
        r * 0.2126 + g * 0.7152 + b * 0.0722
    } else {
        numerator / denominator
    }
}

/// Colour-grading offsets in linear light for one pixel, reusing the
/// `tone_delta` zone machinery: with `l = sqrt(luminance)`, shadows
/// weight `1 - smoothstep(0, .5, l)`, highlights `smoothstep(.5, 1, l)`
/// and a parabolic midtone bell `1 - ((l-.5)/.5)^2`. Each channel
/// offset is `GRADING_STRENGTH` times the zone-weighted sum, so a
/// shadows tint cannot touch whites and vice versa.
fn grading_offsets(luminance: f32, grading: &PhotoGrading) -> [f32; 3] {
    let l = luminance.clamp(0.0, 1.0).sqrt();
    let shadow_w = 1.0 - smoothstep01(0.0, 0.5, l);
    let highlight_w = smoothstep01(0.5, 1.0, l);
    let midtone_w = (1.0 - ((l - 0.5) / 0.5).powi(2)).clamp(0.0, 1.0);
    [
        GRADING_STRENGTH
            * (shadow_w * grading.shadows[0]
                + midtone_w * grading.midtones[0]
                + highlight_w * grading.highlights[0]),
        GRADING_STRENGTH
            * (shadow_w * grading.shadows[1]
                + midtone_w * grading.midtones[1]
                + highlight_w * grading.highlights[1]),
        GRADING_STRENGTH
            * (shadow_w * grading.shadows[2]
                + midtone_w * grading.midtones[2]
                + highlight_w * grading.highlights[2]),
    ]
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

/// Geometric warp (fine straighten + keystone perspective) over an
/// RGBA16 buffer. Canvas size is unchanged; sampling is bilinear with
/// edge replication (out-of-canvas source coordinates clamp to the
/// border pixel) so straightening never invents transparent corners.
///
/// Coordinates: isotropic centred pixel coords `n = (p - centre) / S`
/// with `S = max(w, h) / 2`. Forward (content) transform is
/// `dest = R(fine) ∘ P(src)` where `R` is a visual clockwise rotation
/// by `fine_rotate` degrees in screen coords (y down:
/// `[[c,-s],[s,c]]`) and `P` is the homography
/// `dest = src / (1 - a·src_y - b·src_x)`, `a = pv·0.35`, `b = ph·0.35`.
/// +vertical (a > 0) shrinks the top edge toward the centre (verticals
/// converge when the camera tilts up); +horizontal does the same to
/// the left edge. Inverse sampling per output pixel:
/// `t = R⁻¹·dest`, `src = t / (1 + a·t_y + b·t_x)` (denominator
/// clamped to >= 0.2 to stay clear of the horizon line at extreme
/// slider + corner combinations). Neutral (angle 0, perspective 0)
/// is skipped by the caller, never a copy-resample.
fn warp_geometric(
    source: &[u16],
    width: u32,
    height: u32,
    fine_rotate: f32,
    perspective_vertical: f32,
    perspective_horizontal: f32,
) -> Vec<u16> {
    let (w, h) = (width as usize, height as usize);
    let (sin, cos) = fine_rotate.to_radians().sin_cos();
    let a = perspective_vertical * PERSPECTIVE_STRENGTH;
    let b = perspective_horizontal * PERSPECTIVE_STRENGTH;
    let scale = (width.max(height) as f32) / 2.0;
    let (cx, cy) = ((width as f32 - 1.0) / 2.0, (height as f32 - 1.0) / 2.0);
    let sample = |sx: f32, sy: f32, channel: usize| -> f32 {
        let x0 = sx.floor() as usize;
        let y0 = sy.floor() as usize;
        let x1 = (x0 + 1).min(w - 1);
        let y1 = (y0 + 1).min(h - 1);
        let (fx, fy) = (sx - x0 as f32, sy - y0 as f32);
        let at = |x: usize, y: usize| source[(y * w + x) * 4 + channel] as f32;
        let top = at(x0, y0) * (1.0 - fx) + at(x1, y0) * fx;
        let bottom = at(x0, y1) * (1.0 - fx) + at(x1, y1) * fx;
        top * (1.0 - fy) + bottom * fy
    };
    let mut output = vec![0u16; source.len()];
    for y in 0..h {
        let ny = (y as f32 - cy) / scale;
        for x in 0..w {
            let nx = (x as f32 - cx) / scale;
            // Inverse rotation (R is orthogonal: transpose).
            let tx = nx * cos + ny * sin;
            let ty = -nx * sin + ny * cos;
            // Inverse perspective (closed form derived above).
            let denominator = (1.0 + a * ty + b * tx).max(0.2);
            let sx = ((tx / denominator) * scale + cx).clamp(0.0, (w - 1) as f32);
            let sy = ((ty / denominator) * scale + cy).clamp(0.0, (h - 1) as f32);
            for channel in 0..4 {
                output[(y * w + x) * 4 + channel] = sample(sx, sy, channel).round() as u16;
            }
        }
    }
    output
}

/// Distance from point `p` to segment `a..b` (single points use a==b).
fn point_segment_distance(px: f32, py: f32, a: [f32; 2], b: [f32; 2]) -> f32 {
    let (dx, dy) = (b[0] - a[0], b[1] - a[1]);
    let length_sq = dx * dx + dy * dy;
    let t = if length_sq == 0.0 {
        0.0
    } else {
        (((px - a[0]) * dx + (py - a[1]) * dy) / length_sq).clamp(0.0, 1.0)
    };
    (px - (a[0] + dx * t)).hypot(py - (a[1] + dy * t))
}

/// Brush soft-edge weight: 1 within `radius*(1-feather)`, smoothstep
/// down to 0 at `radius`; feather 0 is a hard disc edge.
fn brush_weight(distance: f32, radius: f32, feather: f32) -> f32 {
    if feather == 0.0 {
        if distance <= radius { 1.0 } else { 0.0 }
    } else {
        1.0 - smoothstep01(radius * (1.0 - feather), radius, distance)
    }
}

/// Rasterized brush field for one mask, in original-image space on
/// the same `BLUR_GRID_CELL` (4 px) grid as the Clarity/Texture maps:
/// at most 1/4 resolution per axis, bilinearly sampled per pixel.
/// `paint`/`erase` hold the max weight over paint/erase strokes
/// (stroke union); the effective weight is `paint * (1 - erase)`.
struct BrushField {
    paint: Vec<f32>,
    erase: Vec<f32>,
    width: usize,
    height: usize,
}

fn rasterize_brush(mask: &PhotoMask, source_width: u32, source_height: u32) -> BrushField {
    let (sw, sh) = (source_width as f32, source_height as f32);
    let grid_width = (source_width.div_ceil(BLUR_GRID_CELL)) as usize;
    let grid_height = (source_height.div_ceil(BLUR_GRID_CELL)) as usize;
    let mut field = BrushField {
        paint: vec![0.0; grid_width * grid_height],
        erase: vec![0.0; grid_width * grid_height],
        width: grid_width,
        height: grid_height,
    };
    let short_edge = sw.min(sh);
    let radius = mask.size * short_edge;
    if radius <= 0.0 {
        return field;
    }
    for stroke in &mask.strokes {
        let points: Vec<[f32; 2]> = stroke
            .points
            .iter()
            .map(|point| [point[0] * sw, point[1] * sh])
            .collect();
        let target = if stroke.erase { &mut field.erase } else { &mut field.paint };
        // Segments (a lone point is one degenerate segment).
        let segments: Vec<([f32; 2], [f32; 2])> = if points.len() == 1 {
            vec![(points[0], points[0])]
        } else {
            points.windows(2).map(|pair| (pair[0], pair[1])).collect()
        };
        for (a, b) in segments {
            let min_x = a[0].min(b[0]) - radius;
            let max_x = a[0].max(b[0]) + radius;
            let min_y = a[1].min(b[1]) - radius;
            let max_y = a[1].max(b[1]) + radius;
            let cell_x0 = ((min_x / BLUR_GRID_CELL as f32).floor() as i32).max(0);
            let cell_y0 = ((min_y / BLUR_GRID_CELL as f32).floor() as i32).max(0);
            let cell_x1 = ((max_x / BLUR_GRID_CELL as f32).floor() as i32).min(grid_width as i32 - 1);
            let cell_y1 = ((max_y / BLUR_GRID_CELL as f32).floor() as i32).min(grid_height as i32 - 1);
            if cell_x0 > cell_x1 || cell_y0 > cell_y1 {
                continue;
            }
            for cell_y in cell_y0..=cell_y1 {
                let py = (cell_y as f32 + 0.5) * BLUR_GRID_CELL as f32;
                for cell_x in cell_x0..=cell_x1 {
                    let px = (cell_x as f32 + 0.5) * BLUR_GRID_CELL as f32;
                    let distance = point_segment_distance(px, py, a, b);
                    if distance <= radius {
                        let weight = brush_weight(distance, radius, mask.feather);
                        let index = cell_y as usize * grid_width + cell_x as usize;
                        if weight > target[index] {
                            target[index] = weight;
                        }
                    }
                }
            }
        }
    }
    field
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
    /// Fine straighten rotation in degrees (-45..=45, neutral 0).
    /// Applied with the perspective warp before the crop rectangle
    /// (see `warp_geometric`); rotations commute with quarter turns,
    /// so +angle stays visually clockwise in the displayed image
    /// (flips applied afterwards mirror it, as they mirror everything).
    #[serde(default)]
    pub fine_rotate: f32,
    /// Keystone perspective (-1..=1, neutral 0), in the original
    /// (pre-quarter-turn) orientation: +vertical converges the top
    /// edge toward the centre; +horizontal converges the left edge.
    #[serde(default)]
    pub perspective_vertical: f32,
    #[serde(default)]
    pub perspective_horizontal: f32,
    /// White balance (-1..=1, neutral 0; editor shows -100..100):
    /// per-channel linear gains from `wb_gains`, applied before the
    /// legacy Warmth stage.
    #[serde(default)]
    pub temp: f32,
    #[serde(default)]
    pub tint: f32,
    /// Detail: unsharp sharpening (`sharpen_amount` 0..=2) over the
    /// Texture (radius < 0.5) or Clarity (radius >= 0.5) blur grid,
    /// gated by `sharpen_threshold` (0..1 of the 0.25 linear edge
    /// range); luminance/colour noise reduction (0..=1) toward the
    /// Clarity-radius local mean.
    #[serde(default)]
    pub sharpen_amount: f32,
    #[serde(default)]
    pub sharpen_radius: f32,
    #[serde(default)]
    pub sharpen_threshold: f32,
    #[serde(default)]
    pub luminance_nr: f32,
    #[serde(default)]
    pub color_nr: f32,
    /// B&W mixer: when enabled the pixel is replaced by its weighted
    /// luma (`mono_luma`, weights -1..=1 in R,G,B,Y,C,M order) in
    /// linear light, before tone/curves.
    #[serde(default)]
    pub mono_enabled: bool,
    #[serde(default)]
    pub mono_weights: [f32; 6],
    /// Shadows/midtones/highlights colour-grading tints.
    #[serde(default)]
    pub grading: PhotoGrading,
    /// Lens correction on the full source before geometry: Brown-Conrady
    /// radial coefficient (-1..=1, fed as k1 * 0.3; negative pulls edge
    /// samples inward to correct barrel, positive pushes outward for
    /// pincushion) and lateral chromatic aberration amount (0..=1, splits
    /// the red/blue samples radially by up to 4 px per 1000 px). Neutral 0
    /// skips the stage so legacy recipes keep their exact pixels.
    #[serde(default)]
    pub lens_distortion: f32,
    #[serde(default)]
    pub lens_ca: f32,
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
            || !(-45.0..=45.0).contains(&self.fine_rotate)
            || ![
                self.perspective_vertical,
                self.perspective_horizontal,
                self.temp,
                self.tint,
            ]
            .into_iter()
            .all(|value| (-1.0..=1.0).contains(&value))
            || !(0.0..=2.0).contains(&self.sharpen_amount)
            || !(0.0..=1.0).contains(&self.sharpen_radius)
            || !(0.0..=1.0).contains(&self.sharpen_threshold)
            || !(0.0..=1.0).contains(&self.luminance_nr)
            || !(0.0..=1.0).contains(&self.color_nr)
            || self
                .mono_weights
                .iter()
                .any(|value| !(-1.0..=1.0).contains(value))
            || !self.grading.is_valid()
            || !(-1.0..=1.0).contains(&self.lens_distortion)
            || !(0.0..=1.0).contains(&self.lens_ca)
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
    /// 16-bit-per-channel RGBA PNG from the same float pipeline
    /// (serde name `png16`); JPEG stays 8-bit.
    Png16,
}

#[derive(Debug, Serialize)]
pub struct PhotoDimensions {
    pub width: u32,
    pub height: u32,
    /// True when the pixels came from a camera RAW file's embedded JPEG
    /// preview (honesty flag for the UI; omitted from JSON when false).
    #[serde(default, skip_serializing_if = "is_false")]
    pub is_raw_preview: bool,
    /// Uppercase RAW container label (e.g. "CR3", "NEF") for a preview.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub raw_format: Option<String>,
}

fn is_false(value: &bool) -> bool {
    !*value
}

pub fn probe(source: &str) -> Result<PhotoDimensions, String> {
    let (image, raw) = crate::decoder::still_image::load_oriented_with_info(
        source,
        Some(MAX_PHOTO_PIXELS),
    )?;
    Ok(PhotoDimensions {
        width: image.width(),
        height: image.height(),
        is_raw_preview: raw.is_some(),
        raw_format: raw.map(|info| info.format),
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

/// Insert normative sRGB tagging chunks (`sRGB`, `gAMA` 0.45455,
/// `cHRM` with the sRGB primaries/white point) right after IHDR in an
/// encoded PNG. The `image` crate's encoder exposes no gamma/chromaticity
/// controls, so the chunks are spliced in directly (length + type +
/// data + CRC32 over type+data, per the PNG spec); decoders that only
/// honour an ICC profile still see correct sRGB primaries from cHRM.
/// Display P3 tagging is deferred: it would need a gamut-mapping
/// conversion of the sRGB working space, not just a tag. A buffer
/// that does not start with a PNG signature + IHDR is left untouched.
fn insert_srgb_chunks(png: &mut Vec<u8>) {
    const IHDR_END: usize = 33; // signature(8) + length/type(8) + data(13) + crc(4)
    if png.len() < IHDR_END
        || png[..8] != [137, 80, 78, 71, 13, 10, 26, 10]
        || png[12..16] != *b"IHDR"
    {
        return;
    }
    let chunk = |kind: &[u8; 4], data: &[u8]| -> Vec<u8> {
        let mut out = Vec::with_capacity(data.len() + 12);
        out.extend_from_slice(&(data.len() as u32).to_be_bytes());
        out.extend_from_slice(kind);
        out.extend_from_slice(data);
        let mut crc_input = Vec::with_capacity(4 + data.len());
        crc_input.extend_from_slice(kind);
        crc_input.extend_from_slice(data);
        out.extend_from_slice(&crc32fast::hash(&crc_input).to_be_bytes());
        out
    };
    let mut insertion = chunk(b"sRGB", &[0]);
    insertion.extend(chunk(b"gAMA", &45455u32.to_be_bytes()));
    // cHRM: white point, then R/G/B primaries, each x/y scaled by 100000.
    let mut chrm = Vec::with_capacity(32);
    for value in [31270u32, 32900, 64000, 33000, 30000, 60000, 15000, 6000] {
        chrm.extend_from_slice(&value.to_be_bytes());
    }
    insertion.extend(chunk(b"cHRM", &chrm));
    let tail: Vec<u8> = png.drain(IHDR_END..).collect();
    png.extend(insertion);
    png.extend(tail);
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
    let (mut image, raw_source) = crate::decoder::still_image::load_oriented_with_info(
        source,
        Some(MAX_PHOTO_PIXELS),
    )?;
    if !recipe.clone_spots.is_empty() {
        let mut pixels = image.into_rgba16();
        apply_clone_spots(&mut pixels, &recipe.clone_spots);
        image = image::DynamicImage::ImageRgba16(pixels);
    }
    // Lens correction (radial distortion + lateral CA) runs on the full
    // source before any geometry, exactly where a lens profile would be
    // applied in a RAW editor: the crop and straighten then operate on
    // the corrected frame. Skipped when neutral so legacy recipes keep
    // their exact pixels.
    if recipe.lens_distortion != 0.0 || recipe.lens_ca != 0.0 {
        use crate::effects::lens_correction::{
            apply_lens_correction, ChromaticAberrationParams, LensCorrectionConfig,
            LensDistortionParams, VignetteParams,
        };
        let (lens_width, lens_height) = (image.width(), image.height());
        let mut pixels = image.into_rgba8().into_raw();
        let config = LensCorrectionConfig {
            enabled: true,
            distortion: LensDistortionParams {
                k1: f64::from(recipe.lens_distortion) * 0.3,
                ..Default::default()
            },
            ca: ChromaticAberrationParams {
                red_offset_x: recipe.lens_ca * 4.0,
                blue_offset_x: -recipe.lens_ca * 4.0,
                ..Default::default()
            },
            vignette: VignetteParams::default(),
            selected_profile: None,
            crop_to_original: false,
        };
        apply_lens_correction(&mut pixels, lens_width, lens_height, &config);
        image = image::DynamicImage::ImageRgba8(
            image::ImageBuffer::from_raw(lens_width, lens_height, pixels)
                .ok_or("Invalid lens-corrected photo size")?,
        );
    }
    // Geometric stage (fine straighten + keystone perspective) runs
    // before the crop rectangle, on the full clone-retouched source,
    // and is skipped entirely when neutral so legacy recipes keep
    // their exact pixels. Crop/quarter-turns/flips then proceed as
    // before; fine rotation commutes with quarter turns, while the
    // perspective axes are defined in this original orientation.
    // Mask fields (below) keep their legacy framing-anchored mapping
    // and deliberately do not follow warped content: the editor
    // paints brush points through the same mapping, so strokes land
    // under the finger on the warped preview.
    if recipe.fine_rotate != 0.0
        || recipe.perspective_vertical != 0.0
        || recipe.perspective_horizontal != 0.0
    {
        let (warped_width, warped_height) = (image.width(), image.height());
        let rgba = image.into_rgba16();
        let warped = warp_geometric(
            rgba.as_raw(),
            warped_width,
            warped_height,
            recipe.fine_rotate,
            recipe.perspective_vertical,
            recipe.perspective_horizontal,
        );
        image = image::DynamicImage::ImageRgba16(
            image::ImageBuffer::from_raw(warped_width, warped_height, warped)
                .ok_or("Invalid warped photo size")?,
        );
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
    // Brush distance fields, rasterized once per render in original
    // space (<= 1/4 res grid) and aligned with `masks`; None for
    // radial/linear masks.
    let brush_fields: Vec<Option<BrushField>> = masks
        .iter()
        .map(|(mask, _)| {
            if mask.shape == PhotoMaskShape::Brush {
                Some(rasterize_brush(mask, source_width, source_height))
            } else {
                None
            }
        })
        .collect();
    let wb_gains = wb_gains(recipe.temp, recipe.tint);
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
            for (mask_index, (mask, (sin, cos))) in masks.iter().enumerate() {
                // Brush masks sample their pre-rasterized distance
                // field at this pixel's original-space coordinate;
                // radial/linear masks keep the legacy analytic field.
                let smoothstep = match mask.shape {
                    PhotoMaskShape::Brush => match &brush_fields[mask_index] {
                        Some(field) => {
                            let gx = x / BLUR_GRID_CELL as f32 - 0.5;
                            let gy = y / BLUR_GRID_CELL as f32 - 0.5;
                            let paint = sample_grid(&field.paint, field.width, field.height, gx, gy);
                            let erase = sample_grid(&field.erase, field.width, field.height, gx, gy);
                            (paint * (1.0 - erase)).clamp(0.0, 1.0)
                        }
                        None => 0.0,
                    },
                    _ => {
                        let dx = (x - mask.center_x * source_width as f32) / short_edge;
                        let dy = (y - mask.center_y * source_height as f32) / short_edge;
                        let edge = match mask.shape {
                            PhotoMaskShape::Radial => mask.size - dx.hypot(dy),
                            _ => dx * cos + dy * sin,
                        };
                        let position = match mask.shape {
                            PhotoMaskShape::Radial if mask.feather == 0.0 => {
                                if edge >= 0.0 { 1.0 } else { 0.0 }
                            }
                            PhotoMaskShape::Radial => edge / (mask.size * mask.feather),
                            _ => 0.5 + edge / mask.size,
                        };
                        let t = position.clamp(0.0, 1.0);
                        t * t * (3.0 - 2.0 * t)
                    }
                };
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
    let needs_sharpen = recipe.sharpen_amount != 0.0;
    // Radius selector: < 0.5 sharpens from the fine Texture grid,
    // >= 0.5 from the wide Clarity grid (the only two blur radii).
    let sharpen_uses_clarity = recipe.sharpen_radius >= 0.5;
    let needs_luminance_nr = recipe.luminance_nr != 0.0;
    let needs_color_nr = recipe.color_nr != 0.0;
    let needs_texture_map = needs_texture || (needs_sharpen && !sharpen_uses_clarity);
    let needs_clarity_map =
        needs_clarity || needs_luminance_nr || (needs_sharpen && sharpen_uses_clarity);
    let needs_detail_grid = needs_texture_map || needs_clarity_map || needs_color_nr;
    let grading_neutral = recipe.grading.is_neutral();
    let (clarity_map, texture_map, color_maps, blur_width, blur_height) = if needs_detail_grid {
        let blur_width = width.div_ceil(BLUR_GRID_CELL) as usize;
        let blur_height = height.div_ceil(BLUR_GRID_CELL) as usize;
        let mut grid = vec![0.0f32; blur_width * blur_height];
        let mut color_grids = if needs_color_nr {
            [vec![0.0f32; blur_width * blur_height], vec![0.0f32; blur_width * blur_height], vec![0.0f32; blur_width * blur_height]]
        } else {
            [Vec::new(), Vec::new(), Vec::new()]
        };
        for (index, pixel) in image.as_raw().chunks_exact(4).enumerate() {
            let (with_gain, _, _, mask_warmth) = pixel_mask(index);
            let [r, g, b] = [pixel[0], pixel[1], pixel[2]]
                .map(|code| decode_linear(code, with_gain));
            // Same effective WB + warmth + mono as the main pass, so
            // detail is measured against the pixel actually drawn.
            let warmth = (recipe.warmth + mask_warmth).clamp(-1.0, 1.0);
            let mut r = r * wb_gains[0] * (1.0 + warmth * 0.18);
            let mut g = g * wb_gains[1];
            let mut b = b * wb_gains[2] * (1.0 - warmth * 0.18);
            if recipe.mono_enabled {
                let mono = mono_luma(r, g, b, &recipe.mono_weights);
                r = mono;
                g = mono;
                b = mono;
            }
            let luminance = r * 0.2126 + g * 0.7152 + b * 0.0722;
            let tone = tone_delta(luminance, &recipe);
            let grading_luma = if grading_neutral {
                0.0
            } else {
                let offsets = grading_offsets(luminance, &recipe.grading);
                offsets[0] * 0.2126 + offsets[1] * 0.7152 + offsets[2] * 0.0722
            };
            let cell_x = ((index % width as usize) as u32 / BLUR_GRID_CELL) as usize;
            let cell_y = ((index / width as usize) as u32 / BLUR_GRID_CELL) as usize;
            let cell = cell_y * blur_width + cell_x;
            grid[cell] += luminance + tone + grading_luma;
            if needs_color_nr {
                let offsets = if grading_neutral {
                    [0.0; 3]
                } else {
                    grading_offsets(luminance, &recipe.grading)
                };
                for channel in 0..3 {
                    let value = [r, g, b][channel] + tone + offsets[channel];
                    color_grids[channel][cell] += value;
                }
            }
        }
        for cell_y in 0..blur_height {
            let cell_height = (height
                .min((cell_y as u32 + 1) * BLUR_GRID_CELL)
                - cell_y as u32 * BLUR_GRID_CELL) as f32;
            for cell_x in 0..blur_width {
                let cell_width = (width
                    .min((cell_x as u32 + 1) * BLUR_GRID_CELL)
                    - cell_x as u32 * BLUR_GRID_CELL) as f32;
                let cell = cell_y * blur_width + cell_x;
                let area = cell_width * cell_height;
                grid[cell] /= area;
                if needs_color_nr {
                    for channel in 0..3 {
                        color_grids[channel][cell] /= area;
                    }
                }
            }
        }
        let texture_map = if needs_texture_map {
            box_blur_grid(&grid, blur_width, blur_height, TEXTURE_BLUR_RADIUS_CELLS)
        } else {
            Vec::new()
        };
        let clarity_map = if needs_clarity_map {
            box_blur_grid(&grid, blur_width, blur_height, CLARITY_BLUR_RADIUS_CELLS)
        } else {
            Vec::new()
        };
        let color_maps = if needs_color_nr {
            color_grids
                .iter()
                .map(|grid| box_blur_grid(grid, blur_width, blur_height, CLARITY_BLUR_RADIUS_CELLS))
                .collect::<Vec<_>>()
        } else {
            Vec::new()
        };
        (clarity_map, texture_map, color_maps, blur_width, blur_height)
    } else {
        (Vec::new(), Vec::new(), Vec::new(), 0, 0)
    };
    // Returns clamped encoded RGB floats plus the source alpha at
    // 16-bit; quantizing here (8-bit `(v*255).round()`) is unchanged
    // from the legacy u8 path, and PNG-16 quantizes the same floats
    // at 65535 instead of rounding through 8-bit first.
    let adjust = |(index, pixel): (usize, &[u16])| -> ([f32; 3], u16) {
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
        // White balance (Temp/Tint gains, neutral = 1) applies before
        // the legacy Warmth stage, which is itself unchanged.
        let mut r = r * wb_gains[0] * (1.0 + effective_warmth * 0.18);
        let mut g = g * wb_gains[1];
        let mut b = b * wb_gains[2] * (1.0 - effective_warmth * 0.18);
        // B&W mixer: replace the pixel by its weighted luma in linear
        // light; tone/curves below still apply to the mono value.
        if recipe.mono_enabled {
            let mono = mono_luma(r, g, b, &recipe.mono_weights);
            r = mono;
            g = mono;
            b = mono;
        }
        let luminance = r * 0.2126 + g * 0.7152 + b * 0.0722;
        // Highlights/Shadows/Whites/Blacks: one luminance-weighted
        // delta (see `tone_delta`) added to every channel, before
        // contrast, so hue survives and only tonal placement moves.
        let tone = tone_delta(luminance, &recipe);
        let [mut r, mut g, mut b] = [r + tone, g + tone, b + tone];
        // Colour grading: per-zone channel offsets (see
        // `grading_offsets`) added in linear light after tone.
        if !grading_neutral {
            let offsets = grading_offsets(luminance, &recipe.grading);
            r += offsets[0];
            g += offsets[1];
            b += offsets[2];
        }
        // Detail stage (all share the pre-pass blur grids):
        // 1) Colour NR blends chroma toward the local mean colour
        //    (blurred RGB grids); luminance is preserved by
        //    reconstruction. 2) Luminance NR blends luma toward the
        //    Clarity-radius blurred luma (edge-aware filtering is
        //    deliberately not claimed). 3) Clarity/Texture local
        //    contrast and unsharp sharpening add a gated
        //    `(luma - blurred luma)` detail term measured after NR,
        //    so NR also softens detail tools instead of fighting them.
        if needs_detail_grid {
            let gx = ((index % width as usize) as f32 + 0.5) / BLUR_GRID_CELL as f32 - 0.5;
            let gy = ((index / width as usize) as f32 + 0.5) / BLUR_GRID_CELL as f32 - 0.5;
            if needs_color_nr {
                let blurred = [
                    sample_grid(&color_maps[0], blur_width, blur_height, gx, gy),
                    sample_grid(&color_maps[1], blur_width, blur_height, gx, gy),
                    sample_grid(&color_maps[2], blur_width, blur_height, gx, gy),
                ];
                let luma_now = r * 0.2126 + g * 0.7152 + b * 0.0722;
                let blurred_luma = blurred[0] * 0.2126 + blurred[1] * 0.7152 + blurred[2] * 0.0722;
                let amount = recipe.color_nr;
                let rgb = [r, g, b];
                r = luma_now + (rgb[0] - luma_now) * (1.0 - amount)
                    + (blurred[0] - blurred_luma) * amount;
                g = luma_now + (rgb[1] - luma_now) * (1.0 - amount)
                    + (blurred[1] - blurred_luma) * amount;
                b = luma_now + (rgb[2] - luma_now) * (1.0 - amount)
                    + (blurred[2] - blurred_luma) * amount;
            }
            if needs_luminance_nr {
                let blurred_luma = sample_grid(&clarity_map, blur_width, blur_height, gx, gy);
                let luma_now = r * 0.2126 + g * 0.7152 + b * 0.0722;
                let delta = recipe.luminance_nr * (blurred_luma - luma_now);
                r += delta;
                g += delta;
                b += delta;
            }
            let post_luma = r * 0.2126 + g * 0.7152 + b * 0.0722;
            let mut detail = 0.0;
            if needs_clarity {
                detail += recipe.clarity
                    * CLARITY_STRENGTH
                    * (post_luma - sample_grid(&clarity_map, blur_width, blur_height, gx, gy));
            }
            if needs_texture {
                detail += recipe.texture
                    * TEXTURE_STRENGTH
                    * (post_luma - sample_grid(&texture_map, blur_width, blur_height, gx, gy));
            }
            if needs_sharpen {
                let blurred = if sharpen_uses_clarity {
                    sample_grid(&clarity_map, blur_width, blur_height, gx, gy)
                } else {
                    sample_grid(&texture_map, blur_width, blur_height, gx, gy)
                };
                let edge = post_luma - blurred;
                // Threshold gate: no boost below `threshold * 0.25`
                // linear edge amplitude, ramping in over the next 0.05.
                let gate_edge = recipe.sharpen_threshold * 0.25;
                let gate = smoothstep01(gate_edge, gate_edge + 0.05, edge.abs());
                detail += recipe.sharpen_amount * SHARPEN_STRENGTH * edge * gate;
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
        (
            curved.map(|sample| (sample + grain).clamp(0.0, 1.0)),
            pixel[3],
        )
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
            PhotoFormat::Png | PhotoFormat::Png16 => {
                // Encode in memory so the sRGB tagging chunks can be
                // spliced after IHDR (see `insert_srgb_chunks`).
                let mut cursor = std::io::Cursor::new(Vec::new());
                if matches!(format, PhotoFormat::Png16) {
                    let pixels: Vec<u16> = image
                        .as_raw()
                        .chunks_exact(4)
                        .enumerate()
                        .flat_map(|pixel| {
                            let (rgb, alpha) = adjust(pixel);
                            [
                                (rgb[0] * 65535.0).round() as u16,
                                (rgb[1] * 65535.0).round() as u16,
                                (rgb[2] * 65535.0).round() as u16,
                                alpha,
                            ]
                        })
                        .collect();
                    // `write_image` wants the 16-bit samples as a
                    // native-endian byte slice.
                    let bytes: Vec<u8> =
                        pixels.iter().flat_map(|sample| sample.to_ne_bytes()).collect();
                    PngEncoder::new(&mut cursor)
                        .write_image(&bytes, width, height, ExtendedColorType::Rgba16)
                        .map_err(|error| format!("PNG encoding failed: {error}"))?;
                } else {
                    let pixels: Vec<u8> = image
                        .as_raw()
                        .chunks_exact(4)
                        .enumerate()
                        .flat_map(|pixel| {
                            let (rgb, alpha) = adjust(pixel);
                            [
                                (rgb[0] * 255.0).round() as u8,
                                (rgb[1] * 255.0).round() as u8,
                                (rgb[2] * 255.0).round() as u8,
                                ((u32::from(alpha) + 128) / 257) as u8,
                            ]
                        })
                        .collect();
                    let image = RgbaImage::from_raw(width, height, pixels)
                        .ok_or("Invalid edited photo size")?;
                    PngEncoder::new(&mut cursor)
                        .write_image(image.as_raw(), width, height, ExtendedColorType::Rgba8)
                        .map_err(|error| format!("PNG encoding failed: {error}"))?;
                }
                let mut png = cursor.into_inner();
                insert_srgb_chunks(&mut png);
                output
                    .write_all(&png)
                    .map_err(|error| format!("Could not write photo: {error}"))?;
            }
            PhotoFormat::Jpeg => {
                let pixels: Vec<u8> = image
                    .as_raw()
                    .chunks_exact(4)
                    .enumerate()
                    .flat_map(|pixel| {
                        let (rgb, alpha16) = adjust(pixel);
                        let alpha = ((u32::from(alpha16) + 128) / 257) as u16;
                        rgb.map(|sample| (sample * 255.0).round() as u8)
                            .map(|color| {
                                ((u16::from(color) * alpha + 255 * (255 - alpha) + 127) / 255)
                                    as u8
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
    Ok(PhotoDimensions {
        width,
        height,
        is_raw_preview: raw_source.is_some(),
        raw_format: raw_source.map(|info| info.format),
    })
}
