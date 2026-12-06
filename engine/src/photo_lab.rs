use image::codecs::jpeg::JpegEncoder;
use image::codecs::png::PngEncoder;
use image::{ExtendedColorType, ImageEncoder, RgbImage, RgbaImage};
use serde::{Deserialize, Serialize};
use std::fs::OpenOptions;
use std::io::{BufWriter, Write};

const MAX_PHOTO_PIXELS: u64 = 24_000_000;
const MAX_PHOTO_MASKS: usize = 8;
const MAX_CLONE_SPOTS: usize = 12;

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
}

impl PhotoMask {
    fn is_valid(self) -> bool {
        [self.center_x, self.center_y, self.feather, self.opacity]
            .into_iter()
            .all(|value| (0.0..=1.0).contains(&value))
            && (0.05..=1.0).contains(&self.size)
            && (-180.0..=180.0).contains(&self.angle)
            && (-3.0..=3.0).contains(&self.exposure)
    }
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
    #[serde(default, alias = "mask", deserialize_with = "deserialize_masks")]
    pub masks: Vec<PhotoMask>,
    #[serde(default)]
    pub clone_spots: Vec<PhotoCloneSpot>,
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
            || ![self.contrast, self.saturation, self.warmth]
                .into_iter()
                .all(|value| (-1.0..=1.0).contains(&value))
            || self.masks.len() > MAX_PHOTO_MASKS
            || self.masks.iter().any(|mask| !mask.is_valid())
            || self.clone_spots.len() > MAX_CLONE_SPOTS
            || self.clone_spots.iter().any(|spot| !spot.is_valid())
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
        .filter(|mask| mask.opacity != 0.0 && mask.exposure != 0.0)
        .map(|mask| (mask, mask.angle.to_radians().sin_cos()))
        .collect::<Vec<_>>();
    let short_edge = source_width.min(source_height) as f32;
    let adjust = |(index, pixel): (usize, &[u16])| -> [u8; 4] {
        let gain = if masks.is_empty() {
            gain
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
            let stops: f32 = masks
                .iter()
                .map(|(mask, (sin, cos))| {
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
                    let weight = t * t * (3.0 - 2.0 * t);
                    mask.exposure * mask.opacity * weight
                })
                .sum();
            gain * stops.exp2()
        };
        let [r, g, b] = [pixel[0], pixel[1], pixel[2]].map(|code| {
            let sample = f32::from(code) / 65535.0;
            let linear = if sample <= 0.04045 {
                sample / 12.92
            } else {
                ((sample + 0.055) / 1.055).powf(2.4)
            };
            linear * gain
        });
        let r = r * (1.0 + recipe.warmth * 0.18);
        let b = b * (1.0 - recipe.warmth * 0.18);
        let luminance = r * 0.2126 + g * 0.7152 + b * 0.0722;
        let [r, g, b] = [r, g, b].map(|sample| {
            let saturated = luminance + (sample - luminance) * (1.0 + recipe.saturation);
            let contrasted = (saturated - 0.18) * (1.0 + recipe.contrast) + 0.18;
            let linear = contrasted.clamp(0.0, 1.0);
            let encoded = if linear <= 0.0031308 {
                linear * 12.92
            } else {
                1.055 * linear.powf(1.0 / 2.4) - 0.055
            };
            (encoded * 255.0).round() as u8
        });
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
