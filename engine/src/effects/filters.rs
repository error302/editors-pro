//! Filter effects - Color adjustments and visual filters
//!
//! Provides a catalog of built-in filters that can be applied to video frames.
//! All pixel-level operations use rayon for parallel processing to achieve
//! real-time preview performance on mobile devices.

use rayon::prelude::*;

use serde::{Deserialize, Serialize};

use super::{Effect, EffectParameter, EffectType};

/// Built-in filter types
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum FilterType {
    Contrast,
    Saturation,
    Hue,
    Blur,
    Sharpen,
    Grayscale,
    Sepia,
    Invert,
    Vignette,
    Temperature,
    FilmGrain,
    Halation,
    ChromaticAberration,
    Vhs,
    LightLeak,
    Duotone,
    BleachBypass,
    TiltShift,
    Glitch,
    Posterize,
    Solarize,
    SlowPush,
    PullBack,
    DriftLeft,
    DriftRight,
    Float,
    Heartbeat,
    PopIn,
    Shake,
    Mirror,
    Scanlines,
    Frost,
    Ink,
    Pixelate,
    /// Unknown/newer filter variants deserialize as `Brightness` (the
    /// neutral default) rather than failing a load outright. Must stay
    /// the last variant for serde's `other` fallback.
    #[serde(other)]
    Brightness,
}

impl FilterType {
    /// Get the display name for this filter
    pub fn display_name(&self) -> &str {
        match self {
            FilterType::Brightness => "Brightness",
            FilterType::Contrast => "Contrast",
            FilterType::Saturation => "Saturation",
            FilterType::Hue => "Hue",
            FilterType::Blur => "Blur",
            FilterType::Sharpen => "Sharpen",
            FilterType::Grayscale => "Grayscale",
            FilterType::Sepia => "Sepia",
            FilterType::Invert => "Invert",
            FilterType::Vignette => "Vignette",
            FilterType::Temperature => "Temperature",
            FilterType::FilmGrain => "Film Grain",
            FilterType::Halation => "Halation",
            FilterType::ChromaticAberration => "Chromatic Aberration",
            FilterType::Vhs => "VHS",
            FilterType::LightLeak => "Light Leak",
            FilterType::Duotone => "Duotone",
            FilterType::BleachBypass => "Bleach Bypass",
            FilterType::TiltShift => "Tilt Shift",
            FilterType::Glitch => "Glitch",
            FilterType::Posterize => "Posterize",
            FilterType::Solarize => "Solarize",
            FilterType::SlowPush => "Slow Push",
            FilterType::PullBack => "Pull Back",
            FilterType::DriftLeft => "Drift Left",
            FilterType::DriftRight => "Drift Right",
            FilterType::Float => "Float",
            FilterType::Heartbeat => "Heartbeat",
            FilterType::PopIn => "Pop In",
            FilterType::Shake => "Shake",
            FilterType::Mirror => "Mirror",
            FilterType::Scanlines => "Scanlines",
            FilterType::Frost => "Frost",
            FilterType::Ink => "Ink",
            FilterType::Pixelate => "Pixelate",
        }
    }

    /// Grouping shown in the Effect Studio. Kept small and stable so the UI
    /// can build sections and search from one source of truth.
    pub fn category(&self) -> &'static str {
        match self {
            FilterType::Brightness
            | FilterType::Contrast
            | FilterType::Saturation
            | FilterType::Hue
            | FilterType::Temperature => "Color",
            FilterType::Grayscale
            | FilterType::Sepia
            | FilterType::Invert
            | FilterType::Vignette
            | FilterType::Solarize
            | FilterType::Pixelate
            | FilterType::Posterize => "Stylize",
            FilterType::SlowPush | FilterType::PullBack | FilterType::DriftLeft | FilterType::DriftRight | FilterType::Float | FilterType::Heartbeat | FilterType::PopIn | FilterType::Shake => "Animation",
            FilterType::Mirror | FilterType::Ink | FilterType::Scanlines | FilterType::Frost => "Stylize",
            FilterType::Blur | FilterType::Sharpen => "Detail",
            FilterType::Halation | FilterType::ChromaticAberration | FilterType::TiltShift => "Optics",
            FilterType::FilmGrain => "Analog",
            FilterType::Vhs | FilterType::Glitch => "Digital",
            FilterType::LightLeak => "Light",
            FilterType::Duotone | FilterType::BleachBypass => "Creative",
        }
    }

    /// One-line user-facing description of the effect.
    pub fn description(&self) -> &'static str {
        match self {
            FilterType::Brightness => "Lift or lower overall exposure.",
            FilterType::Contrast => "Expand or flatten tonal range.",
            FilterType::Saturation => "Boost or mute color intensity.",
            FilterType::Hue => "Rotate all colors around the wheel.",
            FilterType::Blur => "Soften detail with a separable blur.",
            FilterType::Sharpen => "Accentuate edges and micro-detail.",
            FilterType::Grayscale => "Convert to black and white.",
            FilterType::Sepia => "Warm, faded brown tone.",
            FilterType::Invert => "Flip every color to its negative.",
            FilterType::Vignette => "Darken the frame edges.",
            FilterType::Temperature => "Shift between cool and warm.",
            FilterType::FilmGrain => "Add film-like luminance grain.",
            FilterType::Halation => "Warm bloom around highlights.",
            FilterType::ChromaticAberration => "Split red and blue toward the edges.",
            FilterType::Vhs => "Tape bleed, scanlines and noise.",
            FilterType::LightLeak => "Warm light bleeding in from a corner.",
            FilterType::Duotone => "Map luminance onto a two-color palette.",
            FilterType::BleachBypass => "Desaturated, punchy contrast.",
            FilterType::TiltShift => "Miniature-fake banded focus blur.",
            FilterType::Glitch => "Banded displacement and RGB split.",
            FilterType::Posterize => "Quantize color into flat levels.",
            FilterType::Solarize => "Invert tones brighter than the threshold.",
            FilterType::SlowPush => "Ease closer over the shot.",
            FilterType::PullBack => "Start close and ease back.",
            FilterType::DriftLeft => "Pan toward the right edge.",
            FilterType::DriftRight => "Pan toward the left edge.",
            FilterType::Float => "Gently bob up and down.",
            FilterType::Heartbeat => "Pulse twice each second.",
            FilterType::PopIn => "Spring into the frame.",
            FilterType::Shake => "Add handheld camera motion.",
            FilterType::Mirror => "Reflect the left half across the center.",
            FilterType::Scanlines => "Add horizontal broadcast lines.",
            FilterType::Frost => "Cool the shadows and lift blues.",
            FilterType::Ink => "Draw dark contours over paper.",
            FilterType::Pixelate => "Reduce the frame to coarse color blocks.",
        }
    }

    /// Get an icon identifier for UI rendering
    pub fn icon(&self) -> &str {
        match self {
            FilterType::Brightness => "brightness",
            FilterType::Contrast => "contrast",
            FilterType::Saturation => "saturation",
            FilterType::Hue => "hue",
            FilterType::Blur => "blur",
            FilterType::Sharpen => "sharpen",
            FilterType::Grayscale => "grayscale",
            FilterType::Sepia => "sepia",
            FilterType::Invert => "invert",
            FilterType::Vignette => "vignette",
            FilterType::Temperature => "temperature",
            FilterType::FilmGrain => "film_grain",
            FilterType::Halation => "halation",
            FilterType::ChromaticAberration => "chromatic_aberration",
            FilterType::Vhs => "vhs",
            FilterType::LightLeak => "light_leak",
            FilterType::Duotone => "duotone",
            FilterType::BleachBypass => "bleach_bypass",
            FilterType::TiltShift => "tilt_shift",
            FilterType::Glitch => "glitch",
            FilterType::Posterize => "posterize",
            FilterType::Solarize => "solarize",
            FilterType::SlowPush => "slow_push",
            FilterType::PullBack => "pull_back",
            FilterType::DriftLeft => "drift_left",
            FilterType::DriftRight => "drift_right",
            FilterType::Float => "float",
            FilterType::Heartbeat => "heartbeat",
            FilterType::PopIn => "pop_in",
            FilterType::Shake => "shake",
            FilterType::Mirror => "mirror",
            FilterType::Scanlines => "scanlines",
            FilterType::Frost => "frost",
            FilterType::Ink => "ink",
            FilterType::Pixelate => "pixelate",
        }
    }

    /// Create an Effect instance for this filter type
    pub fn to_effect(&self) -> Effect {
        let params = self.default_parameters();
        Effect {
            id: uuid::Uuid::new_v4().to_string(),
            name: self.display_name().to_string(),
            effect_type: EffectType::Filter,
            enabled: true,
            order: 0,
            parameters: params,
            stabilization_track: None,
        }
    }

    /// Start library previews and their undoable insert at the same setting.
    pub fn library_effect(&self, amount: f32) -> Effect {
        let mut effect = self.to_effect();
        let t = if amount.is_finite() { amount.clamp(0.0, 1.0) } else { 1.0 };
        for p in &mut effect.parameters {
            p.value = match p.name.as_str() {
                "brightness" => t * 0.32,
                "contrast" => t * 0.65,
                "saturation" => 1.0 + t,
                "hue" => (t * 120.0).round(),
                "blur" => (t * 24.0).round() / 2.0,
                "sharpen" => t * 1.5,
                "temperature" => t * 0.8,
                "posterize_levels" => (16.0 - t * 12.0).round(),
                "solarize_threshold" => 1.0 - t * 0.8,
                "pixel_size" => (2.0 + t * 22.0).round(),
                "halation_threshold" | "halation_radius" | "grain_size" | "leak_hue"
                | "duotone_hue" | "tilt_focus" | "vignette_radius" => p.value,
                _ => t * p.value.max(0.8),
            };
        }
        effect
    }

    /// Get the default parameters for this filter
    pub fn default_parameters(&self) -> Vec<EffectParameter> {
        match self {
            FilterType::Brightness => vec![
                EffectParameter::new("brightness", "Brightness", 0.0, -1.0, 1.0, 0.01),
            ],
            FilterType::Contrast => vec![
                EffectParameter::new("contrast", "Contrast", 0.0, -1.0, 1.0, 0.01),
            ],
            FilterType::Saturation => vec![
                EffectParameter::new("saturation", "Saturation", 1.0, 0.0, 3.0, 0.01),
            ],
            FilterType::Hue => vec![
                EffectParameter::new("hue", "Hue Shift", 0.0, -180.0, 180.0, 1.0),
            ],
            FilterType::Blur => vec![
                EffectParameter::new("blur", "Blur Radius", 0.0, 0.0, 20.0, 0.5),
            ],
            FilterType::Sharpen => vec![
                EffectParameter::new("sharpen", "Sharpness", 0.0, 0.0, 2.0, 0.05),
            ],
            FilterType::Grayscale => vec![
                EffectParameter::new("grayscale", "Intensity", 1.0, 0.0, 1.0, 0.01),
            ],
            FilterType::Sepia => vec![
                EffectParameter::new("sepia", "Intensity", 1.0, 0.0, 1.0, 0.01),
            ],
            FilterType::Invert => vec![],
            FilterType::Vignette => vec![
                EffectParameter::new("vignette", "Intensity", 0.5, 0.0, 1.0, 0.01),
                EffectParameter::new("vignette_radius", "Radius", 0.5, 0.0, 1.0, 0.01),
            ],
            FilterType::Temperature => vec![
                EffectParameter::new("temperature", "Temperature", 0.0, -1.0, 1.0, 0.01),
            ],
            FilterType::FilmGrain => vec![
                EffectParameter::new("grain", "Grain", 0.35, 0.0, 1.0, 0.01),
                EffectParameter::new("grain_size", "Grain Size", 1.5, 1.0, 6.0, 0.5),
            ],
            FilterType::Halation => vec![
                EffectParameter::new("halation_threshold", "Threshold", 0.65, 0.0, 1.0, 0.01),
                EffectParameter::new("halation_radius", "Radius", 8.0, 1.0, 20.0, 0.5),
                EffectParameter::new("halation_intensity", "Intensity", 0.5, 0.0, 1.0, 0.01),
            ],
            FilterType::ChromaticAberration => vec![
                EffectParameter::new("aberration", "Aberration", 0.4, 0.0, 2.0, 0.01),
            ],
            FilterType::Vhs => vec![
                EffectParameter::new("vhs", "VHS", 0.5, 0.0, 1.0, 0.01),
            ],
            FilterType::LightLeak => vec![
                EffectParameter::new("leak", "Intensity", 0.5, 0.0, 1.0, 0.01),
                EffectParameter::new("leak_hue", "Color", 0.2, 0.0, 1.0, 0.01),
            ],
            FilterType::Duotone => vec![
                EffectParameter::new("duotone", "Amount", 1.0, 0.0, 1.0, 0.01),
                EffectParameter::new("duotone_hue", "Palette", 0.25, 0.0, 1.0, 0.01),
            ],
            FilterType::BleachBypass => vec![
                EffectParameter::new("bleach", "Amount", 0.6, 0.0, 1.0, 0.01),
            ],
            FilterType::TiltShift => vec![
                EffectParameter::new("tilt", "Blur", 0.5, 0.0, 1.0, 0.01),
                EffectParameter::new("tilt_focus", "Focus", 0.5, 0.0, 1.0, 0.01),
            ],
            FilterType::Glitch => vec![
                EffectParameter::new("glitch", "Glitch", 0.4, 0.0, 1.0, 0.01),
            ],
            FilterType::Posterize => vec![
                EffectParameter::new("posterize_levels", "Levels", 6.0, 2.0, 16.0, 1.0),
            ],
            FilterType::Solarize => vec![
                EffectParameter::new("solarize_threshold", "Threshold", 0.5, 0.0, 1.0, 0.01),
            ],
            FilterType::SlowPush => vec![EffectParameter::new("slow_push", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::PullBack => vec![EffectParameter::new("pull_back", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::DriftLeft => vec![EffectParameter::new("drift_left", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::DriftRight => vec![EffectParameter::new("drift_right", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::Float => vec![EffectParameter::new("float", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::Heartbeat => vec![EffectParameter::new("heartbeat", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::PopIn => vec![EffectParameter::new("pop_in", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::Shake => vec![EffectParameter::new("shake", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::Mirror => vec![EffectParameter::new("mirror", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::Scanlines => vec![EffectParameter::new("scanlines", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::Frost => vec![EffectParameter::new("frost", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::Ink => vec![EffectParameter::new("ink", "Amount", 0.8, 0.0, 1.0, 0.01)],
            FilterType::Pixelate => vec![
                EffectParameter::new("pixel_size", "Block Size", 8.0, 2.0, 32.0, 1.0),
            ],
        }
    }

    /// Get all available filter types
    pub fn all_filters() -> Vec<FilterType> {
        vec![
            FilterType::Brightness,
            FilterType::Contrast,
            FilterType::Saturation,
            FilterType::Hue,
            FilterType::Blur,
            FilterType::Sharpen,
            FilterType::Grayscale,
            FilterType::Sepia,
            FilterType::Invert,
            FilterType::Vignette,
            FilterType::Temperature,
            FilterType::FilmGrain,
            FilterType::Halation,
            FilterType::ChromaticAberration,
            FilterType::Vhs,
            FilterType::LightLeak,
            FilterType::Duotone,
            FilterType::BleachBypass,
            FilterType::TiltShift,
            FilterType::Glitch,
            FilterType::Posterize,
            FilterType::Solarize,
            FilterType::SlowPush,
            FilterType::PullBack,
            FilterType::DriftLeft,
            FilterType::DriftRight,
            FilterType::Float,
            FilterType::Heartbeat,
            FilterType::PopIn,
            FilterType::Shake,
            FilterType::Mirror,
            FilterType::Scanlines,
            FilterType::Frost,
            FilterType::Ink,
            FilterType::Pixelate,
        ]
    }

    /// Apply this filter to RGBA frame data using rayon for parallelism
    ///
    /// `data` is mutable RGBA pixel data, `width` and `height` describe
    /// the frame dimensions. Parameters are taken from the `params` slice.
    pub fn apply_to_frame(&self, data: &mut [u8], width: u32, height: u32, params: &[EffectParameter]) {
        match self {
            FilterType::Brightness => {
                let brightness = param_value(params, "brightness", 0.0);
                apply_brightness(data, brightness);
            }
            FilterType::Contrast => {
                let contrast = param_value(params, "contrast", 0.0);
                apply_contrast(data, contrast);
            }
            FilterType::Saturation => {
                let saturation = param_value(params, "saturation", 1.0);
                apply_saturation(data, saturation);
            }
            FilterType::Hue => {
                let hue_shift = param_value(params, "hue", 0.0);
                apply_hue(data, hue_shift);
            }
            FilterType::Blur => {
                let radius = param_value(params, "blur", 0.0);
                if radius > 0.0 {
                    apply_box_blur(data, width, height, radius);
                }
            }
            FilterType::Sharpen => {
                let amount = param_value(params, "sharpen", 0.0);
                if amount > 0.0 {
                    apply_sharpen(data, width, height, amount);
                }
            }
            FilterType::Grayscale => {
                let intensity = param_value(params, "grayscale", 1.0);
                apply_grayscale(data, intensity);
            }
            FilterType::Sepia => {
                let intensity = param_value(params, "sepia", 1.0);
                apply_sepia(data, intensity);
            }
            FilterType::Invert => {
                apply_invert(data);
            }
            FilterType::Vignette => {
                let intensity = param_value(params, "vignette", 0.5);
                let radius = param_value(params, "vignette_radius", 0.5);
                apply_vignette(data, width, height, intensity, radius);
            }
            FilterType::Temperature => {
                let temperature = param_value(params, "temperature", 0.0);
                apply_temperature(data, temperature);
            }
            FilterType::FilmGrain => {
                let amount = param_value(params, "grain", 0.35);
                let size = param_value(params, "grain_size", 1.5);
                apply_film_grain(data, width, amount, size);
            }
            FilterType::Halation => {
                let threshold = param_value(params, "halation_threshold", 0.65);
                let radius = param_value(params, "halation_radius", 8.0);
                let intensity = param_value(params, "halation_intensity", 0.5);
                apply_halation(data, width, height, threshold, radius, intensity);
            }
            FilterType::ChromaticAberration => {
                let amount = param_value(params, "aberration", 0.4);
                apply_chromatic_aberration(data, width, height, amount);
            }
            FilterType::Vhs => {
                let amount = param_value(params, "vhs", 0.5);
                apply_vhs(data, width, height, amount);
            }
            FilterType::LightLeak => {
                let amount = param_value(params, "leak", 0.5);
                let hue = param_value(params, "leak_hue", 0.2);
                apply_light_leak(data, width, height, amount, hue);
            }
            FilterType::Duotone => {
                let amount = param_value(params, "duotone", 1.0);
                let hue = param_value(params, "duotone_hue", 0.25);
                apply_duotone(data, amount, hue);
            }
            FilterType::BleachBypass => {
                let amount = param_value(params, "bleach", 0.6);
                apply_bleach_bypass(data, amount);
            }
            FilterType::TiltShift => {
                let amount = param_value(params, "tilt", 0.5);
                let focus = param_value(params, "tilt_focus", 0.5);
                apply_tilt_shift(data, width, height, amount, focus);
            }
            FilterType::Glitch => {
                let amount = param_value(params, "glitch", 0.4);
                apply_glitch(data, width, height, amount);
            }
            FilterType::Posterize => {
                let levels = param_value(params, "posterize_levels", 6.0);
                apply_posterize(data, levels);
            }
            FilterType::Solarize => {
                let threshold = param_value(params, "solarize_threshold", 0.5);
                apply_solarize(data, threshold);
            }
            // Motion is sampled in canvas coordinates with the clip keyframes.
            FilterType::SlowPush | FilterType::PullBack | FilterType::DriftLeft | FilterType::DriftRight | FilterType::Float | FilterType::Heartbeat | FilterType::PopIn | FilterType::Shake => {},
            FilterType::Mirror | FilterType::Ink | FilterType::Scanlines | FilterType::Frost => {
                if width == 0 || height == 0 { return; }
                let amount = param_value(params, self.icon(), 0.8).clamp(0.0,1.0);
                let stride = width as usize * 4;
                let src = data.to_vec();
                data.par_chunks_exact_mut(4).enumerate().for_each(|(i,p)| {
                    let j = i*4;
                    let x = j % stride;
                    let ink = if *self == FilterType::Ink {
                        let right = if x+4 < stride {j+4} else {j};
                        let down = if j+stride < src.len() {j+stride} else {j};
                        let edge: f32 = (0..3).map(|c| src[j+c].abs_diff(src[right+c]) as f32
                            + src[j+c].abs_diff(src[down+c]) as f32).sum();
                        (248.0 - 1.6*edge).max(0.0)
                    } else {0.0};
                    for c in 0..3 {
                        let original = p[c] as f32;
                        let target = match self {
                            FilterType::Mirror => src[j-x+x.min(stride-4-x)+c] as f32,
                            FilterType::Scanlines => if (j/stride)%3 == 0 {original*0.22} else {original},
                            FilterType::Frost => original * [0.78,0.93,0.96][c] + [3.0,18.0,46.0][c],
                            _ => ink,
                        };
                        p[c] = (original+(target-original)*amount).round() as u8;
                    }
                });
            }
            FilterType::Pixelate => {
                let size = param_value(params, "pixel_size", 8.0);
                apply_pixelate(data, width, height, size);
            }
        }
    }
}

/// Small integer hash used for deterministic, allocation-free noise.
fn hash_noise(mut x: u32) -> u32 {
    x ^= x >> 16;
    x = x.wrapping_mul(0x7feb_352d);
    x ^= x >> 15;
    x = x.wrapping_mul(0x846c_a68b);
    x ^= x >> 16;
    x
}

/// Deterministic 0..1 noise for a 2D coordinate pair.
fn noise01(x: u32, y: u32) -> f32 {
    let h = hash_noise(x.wrapping_mul(73_856_093) ^ y.wrapping_mul(19_349_663));
    (h & 0xFFFF) as f32 / 65_535.0
}

fn lerp(a: f32, b: f32, t: f32) -> f32 {
    a + (b - a) * t.clamp(0.0, 1.0)
}

/// Animated-looking but deterministic film grain. `size` groups pixels into
/// blocks so the grain reads as film rather than per-pixel static.
fn apply_film_grain(data: &mut [u8], width: u32, amount: f32, size: f32) {
    if amount <= 0.0 {
        return;
    }
    let block = size.max(1.0) as u32;
    let w = width.max(1);
    let strength = amount * 42.0;
    data.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
        let x = i as u32 % w;
        let y = i as u32 / w;
        let n = (noise01(x / block, y / block) - 0.5) * 2.0;
        let delta = n * strength;
        for channel in 0..3 {
            pixel[channel] = (pixel[channel] as f32 + delta).clamp(0.0, 255.0) as u8;
        }
    });
}

/// Warm bloom around highlights, the way film halates bright areas.
fn apply_halation(
    data: &mut [u8],
    width: u32,
    height: u32,
    threshold: f32,
    radius: f32,
    intensity: f32,
) {
    if intensity <= 0.0 || data.is_empty() {
        return;
    }
    let threshold = (threshold.clamp(0.0, 1.0) * 255.0).max(1.0);
    let mut glow = vec![0u8; data.len()];
    for (src, dst) in data.chunks_exact(4).zip(glow.chunks_exact_mut(4)) {
        let lum = 0.2126 * src[0] as f32 + 0.7152 * src[1] as f32 + 0.0722 * src[2] as f32;
        if lum > threshold {
            let energy = ((lum - threshold) / (255.0 - threshold)).min(1.0);
            dst[0] = (energy * 255.0) as u8;
            dst[1] = (energy * 96.0) as u8;
            dst[2] = (energy * 36.0) as u8;
            dst[3] = 255;
        }
    }
    apply_box_blur(&mut glow, width, height, radius);
    data.par_chunks_exact_mut(4)
        .zip(glow.par_chunks_exact(4))
        .for_each(|(pixel, halo)| {
            for channel in 0..3 {
                let base = pixel[channel] as f32 / 255.0;
                let add = halo[channel] as f32 / 255.0 * intensity;
                let screened = 1.0 - (1.0 - base) * (1.0 - add);
                pixel[channel] = (screened * 255.0).clamp(0.0, 255.0) as u8;
            }
        });
}

/// Lens-style radial RGB separation, strongest at the frame edges.
fn apply_chromatic_aberration(data: &mut [u8], width: u32, height: u32, amount: f32) {
    if amount <= 0.0 || width == 0 || height == 0 {
        return;
    }
    let source = data.to_vec();
    let w = width as i32;
    let h = height as i32;
    let cx = w as f32 / 2.0;
    let cy = h as f32 / 2.0;
    let max_radius = w.min(h) as f32 * 0.5;
    data.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
        let x = (i as i32) % w;
        let y = (i as i32) / w;
        let dx = (x as f32 - cx) / max_radius;
        let dy = (y as f32 - cy) / max_radius;
        let distance = (dx * dx + dy * dy).sqrt().min(1.0);
        let offset = (distance * amount * 6.0) as i32;
        let red_x = (x + offset).clamp(0, w - 1);
        let blue_x = (x - offset).clamp(0, w - 1);
        pixel[0] = source[((y * w + red_x) as usize) * 4];
        pixel[2] = source[((y * w + blue_x) as usize) * 4];
    });
}

/// Analog tape look: chroma bleed, scanlines, noise and a rolling bright band.
fn apply_vhs(data: &mut [u8], width: u32, height: u32, amount: f32) {
    if amount <= 0.0 || width == 0 || height == 0 {
        return;
    }
    let source = data.to_vec();
    let w = width as i32;
    let h = height.max(1) as f32;
    let shift = (1.0 + amount * 3.0) as i32;
    data.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
        let x = (i as i32) % w;
        let y = (i as i32) / w;
        let row = (y * w) as usize;
        let red_x = (x + shift).clamp(0, w - 1) as usize;
        let blue_x = (x - shift).clamp(0, w - 1) as usize;
        pixel[0] = source[(row + red_x) * 4];
        pixel[2] = source[(row + blue_x) * 4];
        let scan = if y % 2 == 0 { 1.0 - 0.12 * amount } else { 1.0 };
        let grain = (noise01(x as u32, y as u32) - 0.5) * 18.0 * amount;
        for channel in 0..3 {
            pixel[channel] =
                (pixel[channel] as f32 * scan + grain).clamp(0.0, 255.0) as u8;
        }
        let band = ((y as f32 / h) * std::f32::consts::TAU).sin().max(0.0) * 22.0 * amount;
        pixel[0] = (pixel[0] as f32 + band).clamp(0.0, 255.0) as u8;
        pixel[1] = (pixel[1] as f32 + band * 0.5).clamp(0.0, 255.0) as u8;
    });
}

fn leak_color(hue: f32) -> (f32, f32, f32) {
    let h = hue.clamp(0.0, 1.0);
    let (a, b, t) = if h < 0.5 {
        ((255.0, 140.0, 40.0), (255.0, 60.0, 140.0), h * 2.0)
    } else {
        ((255.0, 60.0, 140.0), (255.0, 200.0, 80.0), (h - 0.5) * 2.0)
    };
    (lerp(a.0, b.0, t), lerp(a.1, b.1, t), lerp(a.2, b.2, t))
}

/// Warm light bleeding in from the top-right corner.
fn apply_light_leak(data: &mut [u8], width: u32, height: u32, amount: f32, hue: f32) {
    if amount <= 0.0 || width == 0 || height == 0 {
        return;
    }
    let (cr, cg, cb) = leak_color(hue);
    let w = width as f32;
    let h = height as f32;
    data.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
        let x = (i as u32 % width) as f32 / w;
        let y = (i as u32 / width) as f32 / h;
        let dx = 1.0 - x;
        let dy = y;
        let distance = (dx * dx * 0.6 + dy * dy * 0.4).sqrt().min(1.0);
        let falloff = (1.0 - distance).max(0.0).powf(2.2) * amount;
        pixel[0] = (pixel[0] as f32 + cr * falloff).clamp(0.0, 255.0) as u8;
        pixel[1] = (pixel[1] as f32 + cg * falloff).clamp(0.0, 255.0) as u8;
        pixel[2] = (pixel[2] as f32 + cb * falloff).clamp(0.0, 255.0) as u8;
    });
}

/// Map luminance onto a two-color gradient (a cinematic duotone).
fn apply_duotone(data: &mut [u8], amount: f32, hue: f32) {
    if amount <= 0.0 {
        return;
    }
    let (sr, sg, sb, hr, hg, hb) = if hue < 0.5 {
        (18.0, 30.0, 72.0, 255.0, 172.0, 92.0)
    } else {
        (46.0, 8.0, 64.0, 120.0, 224.0, 200.0)
    };
    let amount = amount.clamp(0.0, 1.0);
    data.par_chunks_exact_mut(4).for_each(|pixel| {
        let lum = (0.2126 * pixel[0] as f32
            + 0.7152 * pixel[1] as f32
            + 0.0722 * pixel[2] as f32)
            / 255.0;
        let target = [sr + (hr - sr) * lum, sg + (hg - sg) * lum, sb + (hb - sb) * lum];
        for channel in 0..3 {
            pixel[channel] = (pixel[channel] as f32 * (1.0 - amount)
                + target[channel] * amount)
                .clamp(0.0, 255.0) as u8;
        }
    });
}

/// Desaturate plus a punchy S-curve contrast, the classic bleach-bypass look.
fn apply_bleach_bypass(data: &mut [u8], amount: f32) {
    if amount <= 0.0 {
        return;
    }
    let amount = amount.clamp(0.0, 1.0);
    data.par_chunks_exact_mut(4).for_each(|pixel| {
        let r = pixel[0] as f32;
        let g = pixel[1] as f32;
        let b = pixel[2] as f32;
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        for (channel, original) in [r, g, b].iter().enumerate() {
            let desaturated = *original * 0.4 + lum * 0.6;
            let contrasted = (desaturated - 128.0) * 1.35 + 128.0;
            pixel[channel] = (*original * (1.0 - amount) + contrasted * amount)
                .clamp(0.0, 255.0) as u8;
        }
    });
}

/// Miniature-fake look: sharp band around `focus`, blur increasing away from it.
fn apply_tilt_shift(data: &mut [u8], width: u32, height: u32, amount: f32, focus: f32) {
    if amount <= 0.0 || width == 0 || height == 0 {
        return;
    }
    let mut blurred = data.to_vec();
    apply_box_blur(&mut blurred, width, height, 2.0 + amount * 10.0);
    let h = height as f32;
    let focus_y = focus.clamp(0.0, 1.0) * h;
    let band = h * 0.18;
    data.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
        let y = (i as u32 / width.max(1)) as f32;
        let distance = ((y - focus_y).abs() - band).max(0.0);
        let t = (distance / (h * 0.45)).min(1.0);
        for channel in 0..3 {
            pixel[channel] = (pixel[channel] as f32 * (1.0 - t)
                + blurred[i * 4 + channel] as f32 * t)
                .clamp(0.0, 255.0) as u8;
        }
    });
}

/// Digital glitch: banded horizontal displacement plus RGB split.
fn apply_glitch(data: &mut [u8], width: u32, height: u32, amount: f32) {
    if amount <= 0.0 || width == 0 || height == 0 {
        return;
    }
    let source = data.to_vec();
    let w = width as i32;
    let band = (height / 12).max(1);
    let split = (amount * 4.0) as i32;
    data.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
        let x = (i as i32) % w;
        let y = (i as i32) / w;
        let band_id = y as u32 / band;
        let roll = noise01(band_id, 7);
        if roll > 1.0 - amount * 0.6 {
            let shift = ((roll - 0.5) * 2.0 * amount * 40.0) as i32;
            let sx = (x + shift).clamp(0, w - 1) as usize;
            let si = (y as usize * w as usize + sx) * 4;
            pixel[1] = source[si + 1];
        }
        let red_x = (x + split).clamp(0, w - 1) as usize;
        let blue_x = (x - split).clamp(0, w - 1) as usize;
        let row = y as usize * w as usize;
        pixel[0] = source[(row + red_x) * 4];
        pixel[2] = source[(row + blue_x) * 4];
    });
}

/// Quantize each channel to a small number of levels.
fn apply_posterize(data: &mut [u8], levels: f32) {
    let count = levels.round().clamp(2.0, 32.0);
    let step = 255.0 / (count - 1.0);
    data.par_chunks_exact_mut(4).for_each(|pixel| {
        for channel in 0..3 {
            pixel[channel] =
                ((pixel[channel] as f32 / step).round() * step).clamp(0.0, 255.0) as u8;
        }
    });
}

/// Invert every channel of pixels whose luminance exceeds the threshold,
/// the darkroom Sabattier/solarization look. Darker tones pass through.
fn apply_solarize(data: &mut [u8], threshold: f32) {
    let limit = threshold.clamp(0.0, 1.0) * 255.0;
    data.par_chunks_exact_mut(4).for_each(|pixel| {
        let lum = 0.2126 * pixel[0] as f32
            + 0.7152 * pixel[1] as f32
            + 0.0722 * pixel[2] as f32;
        if lum > limit {
            for channel in 0..3 {
                pixel[channel] = 255 - pixel[channel];
            }
        }
    });
}

/// Replace each block of pixels with the color at its top-left pixel.
/// Sampling (rather than averaging) keeps this a single cheap pass while
/// preserving the coarse mosaic read. Alpha stays per-pixel.
fn apply_pixelate(data: &mut [u8], width: u32, height: u32, size: f32) {
    if width == 0 || height == 0 || data.is_empty() {
        return;
    }
    let block = (size.round() as usize).max(1);
    let w = width as usize;
    let source = data.to_vec();
    data.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
        let x = i % w;
        let y = i / w;
        let sx = (x / block * block).min(w - 1);
        let sy = (y / block * block).min(height as usize - 1);
        let src_idx = (sy * w + sx) * 4;
        pixel[0] = source[src_idx];
        pixel[1] = source[src_idx + 1];
        pixel[2] = source[src_idx + 2];
    });
}

/// Helper to extract a parameter value from the params slice
fn param_value(params: &[EffectParameter], name: &str, default: f32) -> f32 {
    params.iter().find(|p| p.name == name).map(|p| p.value).unwrap_or(default)
}

// ─── Rayon-parallel filter implementations ──────────────────────────

/// Apply brightness adjustment using rayon for parallel pixel processing.
///
/// `intensity` ranges from -1.0 (fully dark) to +1.0 (fully bright).
fn apply_brightness(data: &mut [u8], intensity: f32) {
    let adjustment = (intensity * 255.0) as i16;
    data.par_chunks_exact_mut(4).for_each(|pixel| {
        pixel[0] = (pixel[0] as i16 + adjustment).clamp(0, 255) as u8;
        pixel[1] = (pixel[1] as i16 + adjustment).clamp(0, 255) as u8;
        pixel[2] = (pixel[2] as i16 + adjustment).clamp(0, 255) as u8;
        // Alpha stays unchanged
    });
}

/// Apply contrast adjustment using rayon for parallel pixel processing.
///
/// `intensity` ranges from -1.0 (low contrast) to +1.0 (high contrast).
fn apply_contrast(data: &mut [u8], intensity: f32) {
    let factor = (1.0 + intensity).max(0.0);
    data.par_chunks_exact_mut(4).for_each(|pixel| {
        pixel[0] = (((pixel[0] as f32 - 128.0) * factor) + 128.0).clamp(0.0, 255.0) as u8;
        pixel[1] = (((pixel[1] as f32 - 128.0) * factor) + 128.0).clamp(0.0, 255.0) as u8;
        pixel[2] = (((pixel[2] as f32 - 128.0) * factor) + 128.0).clamp(0.0, 255.0) as u8;
    });
}

/// Apply saturation adjustment using rayon for parallel pixel processing.
///
/// `intensity` of 0.0 = grayscale, 1.0 = normal, >1.0 = oversaturated.
fn apply_saturation(data: &mut [u8], intensity: f32) {
    data.par_chunks_exact_mut(4).for_each(|pixel| {
        let r = pixel[0] as f32;
        let g = pixel[1] as f32;
        let b = pixel[2] as f32;
        let gray = 0.299 * r + 0.587 * g + 0.114 * b;

        pixel[0] = (gray + (r - gray) * intensity).clamp(0.0, 255.0) as u8;
        pixel[1] = (gray + (g - gray) * intensity).clamp(0.0, 255.0) as u8;
        pixel[2] = (gray + (b - gray) * intensity).clamp(0.0, 255.0) as u8;
    });
}

/// Apply hue rotation using rayon for parallel pixel processing.
///
/// Converts each pixel to HSL, shifts the hue, then converts back.
/// `shift` is in degrees (-180 to +180).
fn apply_hue(data: &mut [u8], shift: f32) {
    if shift == 0.0 { return; }

    data.par_chunks_exact_mut(4).for_each(|pixel| {
        let r = pixel[0] as f32 / 255.0;
        let g = pixel[1] as f32 / 255.0;
        let b = pixel[2] as f32 / 255.0;

        let max = r.max(g).max(b);
        let min = r.min(g).min(b);
        let delta = max - min;

        // Lightness
        let l = (max + min) / 2.0;

        if delta == 0.0 {
            // No hue to shift (achromatic)
            return;
        }

        // Saturation
        let s = if l > 0.5 {
            delta / (2.0 - max - min)
        } else {
            delta / (max + min)
        };

        // Hue
        let h = if (max - r).abs() < f32::EPSILON {
            60.0 * (((g - b) / delta) % 6.0)
        } else if (max - g).abs() < f32::EPSILON {
            60.0 * (((b - r) / delta) + 2.0)
        } else {
            60.0 * (((r - g) / delta) + 4.0)
        };

        let new_h = ((h + shift) % 360.0 + 360.0) % 360.0;

        // Convert HSL back to RGB
        let c = (1.0 - (2.0 * l - 1.0).abs()) * s;
        let x = c * (1.0 - ((new_h / 60.0) % 2.0 - 1.0).abs());
        let m = l - c / 2.0;

        let (r1, g1, b1) = if new_h < 60.0 {
            (c, x, 0.0)
        } else if new_h < 120.0 {
            (x, c, 0.0)
        } else if new_h < 180.0 {
            (0.0, c, x)
        } else if new_h < 240.0 {
            (0.0, x, c)
        } else if new_h < 300.0 {
            (x, 0.0, c)
        } else {
            (c, 0.0, x)
        };

        pixel[0] = ((r1 + m) * 255.0).clamp(0.0, 255.0) as u8;
        pixel[1] = ((g1 + m) * 255.0).clamp(0.0, 255.0) as u8;
        pixel[2] = ((b1 + m) * 255.0).clamp(0.0, 255.0) as u8;
    });
}

/// Apply box blur using a two-pass separable filter with rayon.
///
/// `radius` controls the blur kernel size (0.0 = no blur, 20.0 = max).
/// Uses a horizontal + vertical pass for O(n) per pixel instead of O(n²).
fn apply_box_blur(data: &mut [u8], width: u32, height: u32, radius: f32) {
    // A centered box kernel must have an odd width. Fractional radii used
    // to produce an even kernel, moving highlights down and right.
    let kernel_size = radius.ceil() as usize * 2 + 1;
    if kernel_size < 2 { return; }
    // Fractional radii weight the two outside samples equally, retaining
    // the half-step strength control without introducing a spatial shift.
    let weights: Vec<f32> = (0..kernel_size)
        .map(|k| (radius + 1.0 - k.abs_diff(kernel_size / 2) as f32).clamp(0.0, 1.0))
        .collect();

    let w = width as usize;
    let h = height as usize;

    // Create a working buffer for the intermediate result
    let mut temp = vec![0u8; data.len()];

    // Horizontal pass: read from `data`, write to `temp`
    let half = kernel_size / 2;
    for y in 0..h {
        for x in 0..w {
            let mut r_sum = 0.0;
            let mut g_sum = 0.0;
            let mut b_sum = 0.0;
            let mut count = 0.0;

            for (k, &weight) in weights.iter().enumerate() {
                let nx = x as isize + k as isize - half as isize;
                if nx >= 0 && nx < w as isize {
                    let idx = (y * w + nx as usize) * 4;
                    r_sum += data[idx] as f32 * weight;
                    g_sum += data[idx + 1] as f32 * weight;
                    b_sum += data[idx + 2] as f32 * weight;
                    count += weight;
                }
            }

            let out_idx = (y * w + x) * 4;
            temp[out_idx] = (r_sum / count) as u8;
            temp[out_idx + 1] = (g_sum / count) as u8;
            temp[out_idx + 2] = (b_sum / count) as u8;
            temp[out_idx + 3] = data[out_idx + 3];
        }
    }

    // Vertical pass: read from `temp`, write to `data`
    for y in 0..h {
        for x in 0..w {
            let mut r_sum = 0.0;
            let mut g_sum = 0.0;
            let mut b_sum = 0.0;
            let mut count = 0.0;

            for (k, &weight) in weights.iter().enumerate() {
                let ny = y as isize + k as isize - half as isize;
                if ny >= 0 && ny < h as isize {
                    let idx = (ny as usize * w + x) * 4;
                    r_sum += temp[idx] as f32 * weight;
                    g_sum += temp[idx + 1] as f32 * weight;
                    b_sum += temp[idx + 2] as f32 * weight;
                    count += weight;
                }
            }

            let out_idx = (y * w + x) * 4;
            data[out_idx] = (r_sum / count) as u8;
            data[out_idx + 1] = (g_sum / count) as u8;
            data[out_idx + 2] = (b_sum / count) as u8;
            // Alpha unchanged
        }
    }
}

/// Apply sharpening using an unsharp mask approach.
///
/// `amount` ranges from 0.0 (no sharpening) to 2.0 (maximum sharpness).
/// The algorithm subtracts a blurred version from the original, then
/// adds back the difference scaled by the amount.
fn apply_sharpen(data: &mut [u8], width: u32, height: u32, amount: f32) {
    let w = width as usize;
    let h = height as usize;

    // Create a blurred copy (3x3 box blur)
    let original = data.to_vec();
    let mut blurred = vec![0u8; data.len()];

    for y in 0..h {
        for x in 0..w {
            let mut r_sum = 0u32;
            let mut g_sum = 0u32;
            let mut b_sum = 0u32;
            let mut count = 0u32;

            for dy in -1i32..=1 {
                for dx in -1i32..=1 {
                    let nx = (x as i32 + dx).clamp(0, w as i32 - 1) as usize;
                    let ny = (y as i32 + dy).clamp(0, h as i32 - 1) as usize;
                    let idx = (ny * w + nx) * 4;
                    r_sum += original[idx] as u32;
                    g_sum += original[idx + 1] as u32;
                    b_sum += original[idx + 2] as u32;
                    count += 1;
                }
            }

            let out_idx = (y * w + x) * 4;
            blurred[out_idx] = (r_sum / count) as u8;
            blurred[out_idx + 1] = (g_sum / count) as u8;
            blurred[out_idx + 2] = (b_sum / count) as u8;
            blurred[out_idx + 3] = original[out_idx + 3];
        }
    }

    // Apply unsharp mask: result = original + amount * (original - blurred)
    data.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
        let idx = i * 4;
        let orig_r = original[idx] as f32;
        let orig_g = original[idx + 1] as f32;
        let orig_b = original[idx + 2] as f32;
        let blur_r = blurred[idx] as f32;
        let blur_g = blurred[idx + 1] as f32;
        let blur_b = blurred[idx + 2] as f32;

        pixel[0] = (orig_r + amount * (orig_r - blur_r)).clamp(0.0, 255.0) as u8;
        pixel[1] = (orig_g + amount * (orig_g - blur_g)).clamp(0.0, 255.0) as u8;
        pixel[2] = (orig_b + amount * (orig_b - blur_b)).clamp(0.0, 255.0) as u8;
    });
}

/// Apply grayscale using rayon for parallel pixel processing.
///
/// `intensity` controls the blend between original and grayscale (1.0 = full grayscale).
fn apply_grayscale(data: &mut [u8], intensity: f32) {
    data.par_chunks_exact_mut(4).for_each(|pixel| {
        let gray = (0.299 * pixel[0] as f32 + 0.587 * pixel[1] as f32 + 0.114 * pixel[2] as f32) as u8;
        pixel[0] = (pixel[0] as f32 + (gray as f32 - pixel[0] as f32) * intensity) as u8;
        pixel[1] = (pixel[1] as f32 + (gray as f32 - pixel[1] as f32) * intensity) as u8;
        pixel[2] = (pixel[2] as f32 + (gray as f32 - pixel[2] as f32) * intensity) as u8;
    });
}

/// Apply sepia tone using rayon for parallel pixel processing.
///
/// `intensity` controls the blend between original and sepia (1.0 = full sepia).
fn apply_sepia(data: &mut [u8], intensity: f32) {
    data.par_chunks_exact_mut(4).for_each(|pixel| {
        let r = pixel[0] as f32;
        let g = pixel[1] as f32;
        let b = pixel[2] as f32;

        let sepia_r = (r * 0.393 + g * 0.769 + b * 0.189).min(255.0);
        let sepia_g = (r * 0.349 + g * 0.686 + b * 0.168).min(255.0);
        let sepia_b = (r * 0.272 + g * 0.534 + b * 0.131).min(255.0);

        pixel[0] = (r + (sepia_r - r) * intensity).clamp(0.0, 255.0) as u8;
        pixel[1] = (g + (sepia_g - g) * intensity).clamp(0.0, 255.0) as u8;
        pixel[2] = (b + (sepia_b - b) * intensity).clamp(0.0, 255.0) as u8;
    });
}

/// Apply color inversion using rayon for parallel pixel processing.
fn apply_invert(data: &mut [u8]) {
    data.par_chunks_exact_mut(4).for_each(|pixel| {
        pixel[0] = 255 - pixel[0];
        pixel[1] = 255 - pixel[1];
        pixel[2] = 255 - pixel[2];
    });
}

/// Apply vignette effect — darkens edges of the frame.
///
/// `intensity` controls how dark the edges become (0.0 = no darkening, 1.0 = fully black).
/// `radius` controls the size of the unaffected center (0.0 = tiny center, 1.0 = no vignette).
fn apply_vignette(data: &mut [u8], width: u32, height: u32, intensity: f32, radius: f32) {
    // Pixel coordinates span 0..width-1, not 0..width. Keep opposite
    // corners equidistant from the optical center on even and odd frames.
    let cx = width.saturating_sub(1) as f32 / 2.0;
    let cy = height.saturating_sub(1) as f32 / 2.0;
    let max_dist = (cx * cx + cy * cy).sqrt();
    let inner_radius = max_dist * radius;
    let outer_radius = max_dist;

    data.par_chunks_exact_mut(4).enumerate().for_each(|(pixel_idx, pixel)| {
        let x = (pixel_idx % (width as usize)) as f32;
        let y = (pixel_idx / (width as usize)) as f32;

        let dx = x - cx;
        let dy = y - cy;
        let dist = (dx * dx + dy * dy).sqrt();

        let factor = if dist <= inner_radius {
            1.0
        } else if dist >= outer_radius {
            1.0 - intensity
        } else {
            let t = (dist - inner_radius) / (outer_radius - inner_radius);
            1.0 - intensity * t
        };

        pixel[0] = (pixel[0] as f32 * factor).clamp(0.0, 255.0) as u8;
        pixel[1] = (pixel[1] as f32 * factor).clamp(0.0, 255.0) as u8;
        pixel[2] = (pixel[2] as f32 * factor).clamp(0.0, 255.0) as u8;
    });
}

/// Apply color temperature shift using rayon for parallel pixel processing.
///
/// Positive values add warm (orange/red) tones; negative values add cool (blue) tones.
/// Range: -1.0 (cool) to +1.0 (warm).
fn apply_temperature(data: &mut [u8], temperature: f32) {
    let r_adj = temperature * 30.0;
    let b_adj = -temperature * 30.0;

    data.par_chunks_exact_mut(4).for_each(|pixel| {
        pixel[0] = (pixel[0] as f32 + r_adj).clamp(0.0, 255.0) as u8;
        pixel[2] = (pixel[2] as f32 + b_adj).clamp(0.0, 255.0) as u8;
        // Green channel stays unchanged for natural temperature shifts
    });
}

/// Preset filter combinations for quick application
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FilterPreset {
    pub id: String,
    pub name: String,
    pub description: String,
    pub filters: Vec<FilterType>,
    pub parameter_overrides: Vec<(String, f32)>,
}

impl FilterPreset {
    /// Restrained recipes using the same implemented filters as manual adjustments.
    pub fn built_in_presets() -> Vec<FilterPreset> {
        use FilterType::*;
        let recipe = |id: &str, name: &str, description: &str, filters, values: Vec<(&str, f32)>| FilterPreset {
            id: id.into(), name: name.into(), description: description.into(), filters,
            parameter_overrides: values.into_iter().map(|(key, value)| (key.into(), value)).collect(),
        };
        vec![
            recipe("linen", "Linen", "Soft whites and quiet warm mids", vec![Brightness, Contrast, Temperature, Saturation],
                vec![("brightness", 0.035), ("contrast", -0.08), ("temperature", 0.08), ("saturation", 0.83)]),
            recipe("coast", "Coast", "Clear daylight and cool saturated shadows", vec![Temperature, Contrast, Saturation],
                vec![("temperature", -0.09), ("contrast", 0.09), ("saturation", 1.17)]),
            recipe("silver_print", "Silver Print", "Fine grain over soft monochrome", vec![Grayscale, Contrast, FilmGrain],
                vec![("grayscale", 1.0), ("contrast", -0.09), ("grain", 0.17)]),
            recipe("tungsten", "Tungsten", "Warm practical lights with a soft bloom", vec![Temperature, Halation, Contrast],
                vec![("temperature", 0.23), ("halation_intensity", 0.32), ("contrast", 0.12)]),
            recipe("newsprint", "Newsprint", "Hard monochrome with coarse paper texture", vec![Grayscale, Contrast, FilmGrain],
                vec![("grayscale", 1.0), ("contrast", 0.38), ("grain", 0.42)]),
            recipe("contact_sheet", "Contact Sheet", "Sepia print with dark corners and grain", vec![Sepia, Vignette, FilmGrain],
                vec![("sepia", 0.65), ("vignette", 0.32), ("vignette_radius", 0.58), ("grain", 0.23)]),
            recipe("split_glass", "Split Glass", "Prismatic edges on a desaturated base", vec![Saturation, ChromaticAberration, Vignette],
                vec![("saturation", 0.45), ("aberration", 0.68), ("vignette", 0.25)]),
            recipe("burn_in", "Burn In", "Light spill and halation over rough film", vec![LightLeak, FilmGrain, Halation],
                vec![("leak", 0.58), ("grain", 0.32), ("halation_intensity", 0.35)]),
            recipe("clean", "Clean", "Subtle brightness, contrast and color", vec![Brightness, Contrast, Saturation],
                vec![("brightness", 0.012), ("contrast", 0.04), ("saturation", 1.04)]),
            recipe("cinematic", "Cinematic", "Muted color, gentle warmth and contrast", vec![Temperature, Saturation, Contrast],
                vec![("temperature", 0.10), ("saturation", 0.88), ("contrast", 0.10)]),
            recipe("vintage", "Vintage", "Soft contrast with a light sepia tint", vec![Sepia, Contrast, Brightness],
                vec![("sepia", 0.22), ("contrast", -0.07), ("brightness", 0.025)]),
            recipe("dramatic", "Dramatic", "Deeper contrast, richer color and soft dark edges", vec![Contrast, Saturation, Vignette],
                vec![("contrast", 0.20), ("saturation", 1.08), ("vignette", 0.18), ("vignette_radius", 0.65)]),
            recipe("cool", "Cool", "A restrained blue tint with gentle contrast", vec![Temperature, Contrast],
                vec![("temperature", -0.18), ("contrast", 0.05)]),
            recipe("warm", "Warm", "Gentle golden warmth with richer color", vec![Temperature, Saturation],
                vec![("temperature", 0.18), ("saturation", 1.07)]),
            recipe("noir", "Noir", "Black and white with contrast and soft dark edges", vec![Grayscale, Contrast, Vignette],
                vec![("grayscale", 1.0), ("contrast", 0.16), ("vignette", 0.14), ("vignette_radius", 0.65)]),
            recipe("soft_film", "Soft Film", "Lifted shadows, softer contrast and muted color", vec![Contrast, Brightness, Saturation],
                vec![("contrast", -0.12), ("brightness", 0.015), ("saturation", 0.92)]),
            recipe("neon_nights", "Neon Nights", "Teal-and-amber duotone with a soft lens bloom", vec![Duotone, Halation],
                vec![("duotone", 0.85), ("duotone_hue", 0.2), ("halation_intensity", 0.45)]),
            recipe("vhs_89", "VHS '89", "Tape chroma bleed, scanlines and film grain", vec![Vhs, FilmGrain, ChromaticAberration],
                vec![("vhs", 0.6), ("grain", 0.28), ("aberration", 0.3)]),
            recipe("dreamscape", "Dreamscape", "Warm halation and a corner light leak", vec![Halation, LightLeak, Saturation],
                vec![("halation_intensity", 0.6), ("leak", 0.35), ("saturation", 1.05)]),
            recipe("bleach", "Bleach", "Desaturated, high-contrast bleach bypass", vec![BleachBypass, Contrast],
                vec![("bleach", 0.75), ("contrast", 0.12)]),
            recipe("miniature", "Miniature", "Tilt-shift blur with richer color", vec![TiltShift, Saturation, Contrast],
                vec![("tilt", 0.6), ("saturation", 1.1), ("contrast", 0.08)]),
            recipe("datamosh", "Datamosh", "Digital glitch bands with RGB split", vec![Glitch, ChromaticAberration],
                vec![("glitch", 0.55), ("aberration", 0.6)]),
            recipe("film_stock", "Film Stock", "Halation, grain and a soft vignette", vec![Halation, FilmGrain, Vignette],
                vec![("halation_intensity", 0.4), ("grain", 0.3), ("vignette", 0.2)]),
            recipe("golden_hour", "Golden Hour", "Warm sunset light with a soft corner leak", vec![Temperature, Saturation, Contrast, LightLeak],
                vec![("temperature", 0.32), ("saturation", 1.12), ("contrast", 0.06), ("leak", 0.25)]),
            recipe("arctic", "Arctic", "Cool blue cast, gentle contrast, bright and crisp", vec![Temperature, Saturation, Contrast, Brightness],
                vec![("temperature", -0.34), ("saturation", 0.92), ("contrast", 0.10), ("brightness", 0.02)]),
            recipe("faded_film", "Faded Film", "Lifted blacks and washed-out vintage color", vec![Contrast, Brightness, Saturation, Sepia],
                vec![("contrast", -0.18), ("brightness", 0.06), ("saturation", 0.78), ("sepia", 0.12)]),
            recipe("punchy_social", "Punchy Social", "Vivid color, snap contrast and micro-sharpening", vec![Saturation, Contrast, Sharpen, Brightness],
                vec![("saturation", 1.28), ("contrast", 0.16), ("sharpen", 0.45), ("brightness", 0.01)]),
            recipe("soft_glow", "Soft Glow", "Bloom around highlights softened into a haze", vec![Brightness, Saturation, Halation, Blur],
                vec![("brightness", 0.02), ("saturation", 0.95), ("halation_intensity", 0.55), ("blur", 0.6)]),
            recipe("retro_8mm", "Retro 8mm", "Sepia home-movie tone, heavy grain and dark edges", vec![Sepia, FilmGrain, Vignette, Contrast, Saturation],
                vec![("sepia", 0.55), ("grain", 0.5), ("vignette", 0.32), ("vignette_radius", 0.55), ("contrast", -0.10), ("saturation", 0.85)]),
            recipe("cyber_neon", "Cyber Neon", "Teal duotone pushed through glitch and RGB split", vec![Duotone, Glitch, ChromaticAberration, Contrast],
                vec![("duotone", 0.82), ("duotone_hue", 0.30), ("glitch", 0.5), ("aberration", 0.7), ("contrast", 0.12)]),
            recipe("mono_chrome", "Mono Chrome", "Hard black and white with sharpened contrast", vec![Grayscale, Contrast, Sharpen, Vignette],
                vec![("grayscale", 1.0), ("contrast", 0.28), ("sharpen", 0.5), ("vignette", 0.22), ("vignette_radius", 0.6)]),
            recipe("pastel", "Pastel", "Desaturated, bright and gently warm", vec![Saturation, Brightness, Temperature, Contrast],
                vec![("saturation", 0.62), ("brightness", 0.07), ("temperature", 0.08), ("contrast", -0.10)]),
            recipe("sunset_teaser", "Sunset Teaser", "Deep warm dusk with a light leak and soft edges", vec![Temperature, Saturation, Contrast, Vignette, LightLeak],
                vec![("temperature", 0.38), ("saturation", 1.18), ("contrast", 0.10), ("vignette", 0.18), ("vignette_radius", 0.7), ("leak", 0.30)]),
            recipe("forest", "Forest", "Rich greens with a cool, grounded grade", vec![Saturation, Temperature, Contrast, Hue],
                vec![("saturation", 1.15), ("temperature", -0.12), ("contrast", 0.12), ("hue", 12.0)]),
            recipe("midnight", "Midnight", "Cool, contrasty night grade with dark edges", vec![Contrast, Temperature, Brightness, Vignette, Saturation],
                vec![("contrast", 0.24), ("temperature", -0.28), ("brightness", -0.03), ("vignette", 0.38), ("vignette_radius", 0.55), ("saturation", 0.88)]),
            recipe("solar_pop", "Solar Pop", "Solarized highlights with boosted color and contrast", vec![Solarize, Saturation, Contrast],
                vec![("solarize_threshold", 0.45), ("saturation", 1.20), ("contrast", 0.12)]),
            // ── Cinematic look pack: film stocks ──────────────────────────
            recipe("kodak_gold", "Kodak Gold", "Warm saturated color, halation bloom, fine grain and soft edges", vec![Temperature, Saturation, Contrast, Halation, FilmGrain, Vignette],
                vec![("temperature", 0.16), ("saturation", 1.14), ("contrast", 0.06), ("halation_intensity", 0.34), ("grain", 0.22), ("vignette", 0.16), ("vignette_radius", 0.62)]),
            recipe("fuji_400h", "Fuji 400H", "Pastel, slightly green-shifted color with lifted soft contrast", vec![Brightness, Contrast, Saturation, Temperature, Hue, Halation],
                vec![("brightness", 0.03), ("contrast", -0.14), ("saturation", 0.80), ("temperature", -0.06), ("hue", -8.0), ("halation_intensity", 0.22), ("halation_threshold", 0.70)]),
            recipe("cinestill_800t", "CinéStill 800T", "Teal-and-orange duotone under strong halation and coarse grain", vec![Duotone, Contrast, Saturation, Halation, FilmGrain, Vignette],
                vec![("duotone", 0.52), ("duotone_hue", 0.18), ("contrast", 0.08), ("saturation", 1.05), ("halation_intensity", 0.55), ("halation_threshold", 0.60), ("grain", 0.34), ("vignette", 0.20), ("vignette_radius", 0.62)]),
            recipe("ektar_vivid", "Ektar Vivid", "Punchy print saturation and contrast with crisp micro-detail", vec![Saturation, Contrast, Sharpen, Temperature],
                vec![("saturation", 1.35), ("contrast", 0.20), ("sharpen", 0.30), ("temperature", -0.05)]),
            // ── Cinematic look pack: genre ────────────────────────────────
            recipe("wedding_airy", "Wedding Airy", "Lifted shadows, soft contrast, warm highlights and a gentle bloom", vec![Brightness, Contrast, Saturation, Temperature, Halation],
                vec![("brightness", 0.05), ("contrast", -0.16), ("saturation", 0.90), ("temperature", 0.14), ("halation_intensity", 0.30), ("halation_threshold", 0.68)]),
            recipe("travel_moody", "Travel Moody", "Cool shadows and warm highlights washed through a light duotone", vec![Temperature, Contrast, Saturation, Duotone, FilmGrain, Vignette],
                vec![("temperature", -0.10), ("contrast", 0.14), ("saturation", 0.92), ("duotone", 0.28), ("duotone_hue", 0.22), ("grain", 0.14), ("vignette", 0.24), ("vignette_radius", 0.60)]),
            recipe("music_video_pop", "Music Video Pop", "Boosted color and contrast, sharpened, with fringed edges", vec![Saturation, Contrast, Sharpen, ChromaticAberration, Brightness],
                vec![("saturation", 1.30), ("contrast", 0.14), ("sharpen", 0.50), ("aberration", 0.55), ("brightness", 0.015)]),
            recipe("night_neon", "Night Neon", "Muted night color under a teal duotone, halation and a light glitch", vec![Saturation, Duotone, Contrast, Halation, Glitch],
                vec![("saturation", 0.85), ("duotone", 0.60), ("duotone_hue", 0.25), ("contrast", 0.10), ("halation_intensity", 0.45), ("halation_threshold", 0.60), ("glitch", 0.18)]),
            recipe("sports_punch", "Sports Punch", "Hard contrast and saturation with aggressive sharpening", vec![Contrast, Saturation, Sharpen, Temperature],
                vec![("contrast", 0.26), ("saturation", 1.18), ("sharpen", 0.70), ("temperature", -0.04)]),
            recipe("soft_skin", "Soft Skin", "Low contrast, warm and near-neutral color with a soft bloom", vec![Contrast, Brightness, Temperature, Saturation, Halation, Blur],
                vec![("contrast", -0.10), ("brightness", 0.02), ("temperature", 0.18), ("saturation", 0.96), ("halation_intensity", 0.25), ("halation_threshold", 0.72), ("blur", 0.5)]),
            // ── Cinematic look pack: black & white ────────────────────────
            recipe("high_contrast_bw", "High Contrast B&W", "Bleach-bypass monochrome with hard contrast and sharpened edges", vec![BleachBypass, Grayscale, Contrast, Sharpen],
                vec![("bleach", 0.85), ("grayscale", 1.0), ("contrast", 0.30), ("sharpen", 0.40)]),
            recipe("soft_mono", "Soft Mono", "Gentle monochrome with lifted shadows and a light vignette", vec![Grayscale, Contrast, Brightness, FilmGrain, Vignette],
                vec![("grayscale", 1.0), ("contrast", -0.12), ("brightness", 0.03), ("grain", 0.12), ("vignette", 0.18), ("vignette_radius", 0.66)]),
        ]
    }

    pub fn to_effects(&self) -> Vec<Effect> {
        self.to_effects_with_intensity(1.0, true).expect("valid full-strength recipe")
    }

    /// Look membership and recipe metadata survive project serialization in the
    /// existing effect ID/parameter contract, including older .epp readers.
    pub fn to_effects_with_intensity(&self, intensity: f32, enabled: bool) -> Result<Vec<Effect>, String> {
        if !intensity.is_finite() || !(0.0..=1.0).contains(&intensity) {
            return Err("Look intensity must be a finite number from 0 to 1".into());
        }
        self.filters.iter().enumerate().map(|(i, filter_type)| {
            let mut effect = filter_type.to_effect();
            effect.id = format!("look:{}:{}", self.id, effect.id);
            effect.enabled = enabled;
            effect.order = i as u32;
            for (name, target) in &self.parameter_overrides {
                if let Some(parameter) = effect.parameters.iter_mut().find(|p| p.name == *name) {
                    let neutral = match name.as_str() {
                        "saturation" => 1.0,
                        "vignette_radius" => *target,
                        _ => 0.0,
                    };
                    parameter.set_value(neutral + (*target - neutral) * intensity);
                }
            }
            effect.parameters.push(EffectParameter::new("__look_intensity", "Look intensity", intensity, 0.0, 1.0, 0.01));
            effect.parameters.push(EffectParameter::new("__look_version", "Recipe version", 1.0, 1.0, 1.0, 1.0));
            Ok(effect)
        }).collect()
    }
}

/// Group membership is explicit and never inferred from a filter's display name.
pub fn is_look_effect(effect: &Effect) -> bool {
    effect.id.starts_with("look:")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_white_frame(w: u32, h: u32) -> Vec<u8> {
        vec![255u8; (w * h * 4) as usize]
    }

    fn make_test_frame(w: u32, h: u32) -> Vec<u8> {
        let mut data = Vec::with_capacity((w * h * 4) as usize);
        for y in 0..h {
            for x in 0..w {
                data.push((x * 255 / w) as u8); // R
                data.push((y * 255 / h) as u8); // G
                data.push(128); // B
                data.push(255); // A
            }
        }
        data
    }

    #[test]
    fn test_brightness_positive_on_white_stays_white() {
        let mut data = make_white_frame(100, 100);
        apply_brightness(&mut data, 1.0);
        for chunk in data.chunks_exact(4) {
            assert_eq!(chunk[0], 255);
            assert_eq!(chunk[1], 255);
            assert_eq!(chunk[2], 255);
        }
    }

    #[test]
    fn test_brightness_negative_on_white() {
        let mut data = make_white_frame(100, 100);
        apply_brightness(&mut data, -0.5);
        for chunk in data.chunks_exact(4) {
            assert!(chunk[0] < 255);
            assert!(chunk[1] < 255);
            assert!(chunk[2] < 255);
        }
    }

    #[test]
    fn test_contrast_zero_no_change() {
        let mut data = make_test_frame(100, 100);
        let original = data.clone();
        apply_contrast(&mut data, 0.0);
        // With zero contrast change, factor is 1.0 — values stay the same
        for (a, b) in data.iter().zip(original.iter()) {
            assert_eq!(*a, *b);
        }
    }

    #[test]
    fn test_saturation_zero_produces_grayscale() {
        let mut data = make_test_frame(100, 100);
        apply_saturation(&mut data, 0.0);
        for chunk in data.chunks_exact(4) {
            // Grayscale: R ≈ G ≈ B (luminance-weighted)
            let diff_rg = (chunk[0] as i16 - chunk[1] as i16).abs();
            let diff_gb = (chunk[1] as i16 - chunk[2] as i16).abs();
            assert!(diff_rg <= 2, "R={} G={} diff={}", chunk[0], chunk[1], diff_rg);
            assert!(diff_gb <= 2, "G={} B={} diff={}", chunk[1], chunk[2], diff_gb);
        }
    }

    #[test]
    fn test_invert_on_white() {
        let mut data = make_white_frame(10, 10);
        apply_invert(&mut data);
        for chunk in data.chunks_exact(4) {
            assert_eq!(chunk[0], 0);
            assert_eq!(chunk[1], 0);
            assert_eq!(chunk[2], 0);
        }
    }

    #[test]
    fn test_hue_shift_changes_colors() {
        let mut data = make_test_frame(100, 100);
        let original = data.clone();
        apply_hue(&mut data, 90.0);
        // After a 90-degree hue shift, at least some pixels should change
        let changed = data.iter().zip(original.iter())
            .filter(|(a, b)| a != b)
            .count();
        assert!(changed > 0, "Hue shift should change some pixels");
    }

    #[test]
    fn test_temperature_warm_shifts_red() {
        let mut data = make_test_frame(100, 100);
        let original = data.clone();
        apply_temperature(&mut data, 1.0);
        // Red channel should increase, blue should decrease
        for (new, old) in data.iter().zip(original.iter()).step_by(4) {
            // R channel: new >= old (or clamped at 255)
            assert!(*new >= *old || *old == 255, "Warm temp should increase R");
        }
    }

    #[test]
    fn test_grayscale_full_intensity() {
        let mut data = make_test_frame(100, 100);
        apply_grayscale(&mut data, 1.0);
        for chunk in data.chunks_exact(4) {
            assert_eq!(chunk[0], chunk[1]);
            assert_eq!(chunk[1], chunk[2]);
        }
    }

    #[test]
    fn test_sepia_reduces_blue() {
        let mut data = make_white_frame(100, 100);
        apply_sepia(&mut data, 1.0);
        for chunk in data.chunks_exact(4) {
            // Sepia should reduce blue channel compared to red
            assert!(chunk[2] < chunk[0], "Sepia: B={} should be < R={}", chunk[2], chunk[0]);
        }
    }

    #[test]
    fn test_vignette_darkens_edges() {
        let mut data = make_white_frame(100, 100);
        apply_vignette(&mut data, 100, 100, 1.0, 0.5);
        // Center pixel should remain bright
        let center_idx = (50 * 100 + 50) * 4;
        assert!(data[center_idx] > 200, "Center should remain bright");
        // Corner pixel should be darker
        let corner_idx = 0;
        assert!(data[corner_idx] < 200, "Corner should be darker");
    }

    #[test]
    fn test_filter_type_all_filters_count() {
        assert_eq!(FilterType::all_filters().len(), 35);
    }

    #[test]
    fn test_new_effects_change_pixels_deterministically() {
        let w = 32u32;
        let h = 24u32;
        for filter in [
            FilterType::FilmGrain,
            FilterType::Halation,
            FilterType::ChromaticAberration,
            FilterType::Vhs,
            FilterType::LightLeak,
            FilterType::Duotone,
            FilterType::BleachBypass,
            FilterType::TiltShift,
            FilterType::Glitch,
            FilterType::Posterize,
            FilterType::Solarize,
            FilterType::Pixelate,
        ] {
            let mut frame = make_test_frame(w, h);
            let before = frame.clone();
            let params = filter.default_parameters();
            filter.apply_to_frame(&mut frame, w, h, &params);
            assert_ne!(frame, before, "{} should change pixels", filter.display_name());
            // Alpha must survive every color effect.
            for pixel in frame.chunks_exact(4) {
                assert_eq!(pixel[3], 255, "{} altered alpha", filter.display_name());
            }
            // Deterministic: the same input and parameters produce the same output.
            let mut again = before.clone();
            filter.apply_to_frame(&mut again, w, h, &params);
            assert_eq!(frame, again, "{} must be deterministic", filter.display_name());
        }
    }

    #[test]
    fn test_posterize_quantizes_levels() {
        let mut data = vec![0u8, 100, 200, 255];
        apply_posterize(&mut data, 2.0);
        assert_eq!(data, vec![0u8, 0, 255, 255]);
    }

    #[test]
    fn test_solarize_inverts_only_bright_pixels() {
        let mut data = vec![200u8, 200, 200, 255, 10, 10, 10, 255];
        apply_solarize(&mut data, 0.5);
        assert_eq!(data, vec![55u8, 55, 55, 255, 10, 10, 10, 255]);
    }

    #[test]
    fn test_pixelate_samples_block_origins_and_keeps_alpha() {
        let (w, h) = (4u32, 4u32);
        let mut data = Vec::new();
        for y in 0..h {
            for x in 0..w {
                data.extend_from_slice(&[(x * 60) as u8, (y * 60) as u8, 7, 255]);
            }
        }
        apply_pixelate(&mut data, w, h, 2.0);
        let pixel = |x: usize, y: usize| &data[(y * 4 + x) * 4..(y * 4 + x) * 4 + 4];
        assert_eq!(pixel(1, 1), &[0, 0, 7, 255]);
        assert_eq!(pixel(2, 1), &[120, 0, 7, 255]);
        assert_eq!(pixel(3, 3), &[120, 120, 7, 255]);
    }

    #[test]
    fn every_builtin_preset_override_is_real_in_range_and_applies() {
        let presets = FilterPreset::built_in_presets();
        assert_eq!(presets.len(), 48);
        let mut ids = std::collections::HashSet::new();
        for preset in &presets {
            assert!(ids.insert(preset.id.as_str()), "duplicate preset id {}", preset.id);
            // Every override key must name a real parameter of one of the
            // preset's own filters and lie inside that parameter's range;
            // to_effects_with_intensity silently skips unknown keys.
            for (name, target) in &preset.parameter_overrides {
                let matched = preset.filters.iter()
                    .flat_map(|filter| filter.default_parameters())
                    .find(|parameter| parameter.name == *name)
                    .unwrap_or_else(|| panic!(
                        "preset {} override '{name}' matches no parameter of its filters {:?}",
                        preset.id, preset.filters));
                assert!(*target >= matched.min_value && *target <= matched.max_value,
                    "preset {} override {name}={target} outside {}..={}",
                    preset.id, matched.min_value, matched.max_value);
            }
            // Converts at every intensity, and at full strength each
            // override landed exactly on its effect parameter.
            for intensity in [0.0, 0.5, 1.0] {
                let effects = preset.to_effects_with_intensity(intensity, true).unwrap();
                assert_eq!(effects.len(), preset.filters.len(), "preset {}", preset.id);
                if intensity == 1.0 {
                    for (name, target) in &preset.parameter_overrides {
                        let landed = effects.iter()
                            .flat_map(|effect| effect.parameters.iter())
                            .find(|parameter| parameter.name == *name)
                            .map(|parameter| parameter.value);
                        assert_eq!(landed, Some(*target),
                            "preset {} override {name} did not land at full strength", preset.id);
                    }
                }
            }
            // The full chain applies without disturbing alpha.
            let mut frame = make_test_frame(16, 12);
            let effects = preset.to_effects();
            for (filter, effect) in preset.filters.iter().zip(&effects) {
                filter.apply_to_frame(&mut frame, 16, 12, &effect.parameters);
            }
            for pixel in frame.chunks_exact(4) {
                assert_eq!(pixel[3], 255, "preset {} altered alpha", preset.id);
            }
        }
    }

    #[test]
    fn test_preset_to_effects() {
        let preset = FilterPreset::built_in_presets().into_iter()
            .find(|p| p.id == "cinematic").unwrap();
        let effects = preset.to_effects();
        assert_eq!(effects.len(), 3);
        assert_eq!(effects[0].order, 0);
        assert_eq!(effects[1].order, 1);
    }
}
