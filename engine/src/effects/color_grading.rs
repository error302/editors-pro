//! Lift / Gamma / Gain color grading — ASC CDL slope/offset/power per channel.
//!
//! The stored parameters (`lift_r`, `gamma_r`, `gain_r`, …) use the same
//! delta-from-neutral semantics as the built-in color-grade presets in
//! `preset.rs` (e.g. `lift_r = 0.03`, `gamma_r = 0.04`, `gain_r = -0.04`):
//!
//! - `lift_*`  — additive offset in linear light, default 0, range [-0.5, 0.5]
//! - `gamma_*` — delta added to 1.0 to give the effective gamma, default 0,
//!   range [-0.9, 1.5] (effective gamma in [0.1, 2.5])
//! - `gain_*`  — delta added to 1.0 to give the CDL slope, default 0,
//!   range [-0.9, 3.0] (slope in [0.1, 4.0])
//!
//! Per channel, in linear sRGB space (decoded/encoded with the existing
//! `color_space::TransferFunction::SRGB` helpers, the same conversion the
//! rest of the pipeline uses for RGBA8 canvas frames):
//!
//! ```text
//! out_linear = clamp((in_linear * slope + offset) ^ power, 0, 1)
//! slope  = 1 + gain_delta      (CDL "gain" — scales highlights most)
//! offset = lift_delta          (CDL "offset" — moves shadows most)
//! power  = 1 / (1 + gamma_delta)  (CDL "power" — bends midtones)
//! ```
//!
//! Neutral (all deltas 0 → slope 1, offset 0, power 1) is an exact identity:
//! the apply path short-circuits before touching any pixel, so there is no
//! sRGB→linear→sRGB rounding drift at neutral.

use serde::{Deserialize, Serialize};

use super::color_space::TransferFunction;

/// Per-channel lift/gamma/gain deltas (see module docs for semantics).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ColorGradingParams {
    pub lift: [f32; 3],
    pub gamma: [f32; 3],
    pub gain: [f32; 3],
}

impl Default for ColorGradingParams {
    fn default() -> Self {
        Self {
            lift: [0.0; 3],
            gamma: [0.0; 3],
            gain: [0.0; 3],
        }
    }
}

impl ColorGradingParams {
    /// True when every delta is neutral (the apply path is then identity).
    pub fn is_neutral(&self) -> bool {
        self.lift.iter().chain(self.gamma.iter()).chain(self.gain.iter()).all(|v| *v == 0.0)
    }

    /// Construct params from effect parameters (used by EffectsPipeline),
    /// mirroring `LensCorrectionConfig::from_parameters`. Missing parameters
    /// fall back to neutral, so a freshly added effect is identity.
    pub fn from_parameters(params: &[super::EffectParameter]) -> Self {
        fn channel(params: &[super::EffectParameter], prefix: &str, index: usize, fallback: f32) -> f32 {
            let name = match index {
                0 => format!("{prefix}_r"),
                1 => format!("{prefix}_g"),
                _ => format!("{prefix}_b"),
            };
            params.iter().find(|p| p.name == name).map(|p| p.value).unwrap_or(fallback)
        }
        Self {
            lift: [
                channel(params, "lift", 0, 0.0),
                channel(params, "lift", 1, 0.0),
                channel(params, "lift", 2, 0.0),
            ],
            gamma: [
                channel(params, "gamma", 0, 0.0),
                channel(params, "gamma", 1, 0.0),
                channel(params, "gamma", 2, 0.0),
            ],
            gain: [
                channel(params, "gain", 0, 0.0),
                channel(params, "gain", 1, 0.0),
                channel(params, "gain", 2, 0.0),
            ],
        }
    }
}

/// Create a `ColorGrading` effect from params, mirroring
/// `create_lens_correction_effect`. Ranges match the inspector panel.
pub fn create_color_grading_effect(params: &ColorGradingParams) -> super::Effect {
    super::Effect::new(
        "Color Grading",
        super::EffectType::ColorGrading,
        vec![
            super::EffectParameter::new("lift_r", "Lift R", params.lift[0], -0.5, 0.5, 0.01),
            super::EffectParameter::new("lift_g", "Lift G", params.lift[1], -0.5, 0.5, 0.01),
            super::EffectParameter::new("lift_b", "Lift B", params.lift[2], -0.5, 0.5, 0.01),
            super::EffectParameter::new("gamma_r", "Gamma R", params.gamma[0], -0.9, 1.5, 0.01),
            super::EffectParameter::new("gamma_g", "Gamma G", params.gamma[1], -0.9, 1.5, 0.01),
            super::EffectParameter::new("gamma_b", "Gamma B", params.gamma[2], -0.9, 1.5, 0.01),
            super::EffectParameter::new("gain_r", "Gain R", params.gain[0], -0.9, 3.0, 0.01),
            super::EffectParameter::new("gain_g", "Gain G", params.gain[1], -0.9, 3.0, 0.01),
            super::EffectParameter::new("gain_b", "Gain B", params.gain[2], -0.9, 3.0, 0.01),
        ],
    )
}

fn srgb_to_linear(v: u8) -> f32 {
    TransferFunction::SRGB.decode(v as f32 / 255.0)
}

fn linear_to_srgb_u8(linear: f32) -> u8 {
    (TransferFunction::SRGB.encode(linear.clamp(0.0, 1.0)) * 255.0).round().clamp(0.0, 255.0) as u8
}

/// One channel's ASC CDL curve evaluated at a linear-light input.
fn cdl_channel(linear: f32, lift: f32, gamma_delta: f32, gain_delta: f32) -> f32 {
    let slope = (1.0 + gain_delta).max(0.0);
    let offset = lift;
    let effective_gamma = (1.0 + gamma_delta).clamp(0.05, 64.0);
    let power = 1.0 / effective_gamma;
    ((linear * slope + offset).max(0.0)).powf(power)
}

/// Apply lift/gamma/gain to a packed RGBA8 frame (alpha is untouched).
///
/// A 256-entry LUT per channel is built once (768 curve evaluations) and
/// then applied with rayon, so the per-pixel cost matches the other
/// pipeline effects. Neutral params return without touching the frame.
pub fn apply_color_grading(frame: &mut [u8], _width: u32, _height: u32, params: &ColorGradingParams) {
    if params.is_neutral() {
        return;
    }
    use rayon::prelude::*;

    let mut luts = [[0u8; 256]; 3];
    for (channel, lut) in luts.iter_mut().enumerate() {
        for (value, out) in lut.iter_mut().enumerate() {
            let linear = srgb_to_linear(value as u8);
            let graded = cdl_channel(linear, params.lift[channel], params.gamma[channel], params.gain[channel]);
            *out = linear_to_srgb_u8(graded);
        }
    }

    frame.par_chunks_exact_mut(4).for_each(|pixel| {
        pixel[0] = luts[0][pixel[0] as usize];
        pixel[1] = luts[1][pixel[1] as usize];
        pixel[2] = luts[2][pixel[2] as usize];
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn graded_pixel(params: &ColorGradingParams, pixel: [u8; 4]) -> [u8; 4] {
        let mut frame = pixel.to_vec();
        apply_color_grading(&mut frame, 1, 1, params);
        [frame[0], frame[1], frame[2], frame[3]]
    }

    #[test]
    fn neutral_is_exact_identity() {
        let mut frame = vec![0u8, 17, 128, 255, 64, 200, 255, 128];
        let original = frame.clone();
        apply_color_grading(&mut frame, 2, 1, &ColorGradingParams::default());
        assert_eq!(frame, original, "neutral LGG must be bit-exact identity");
    }

    #[test]
    fn lift_raises_black_to_the_lift_value_and_keeps_white() {
        let params = ColorGradingParams { lift: [0.1, 0.1, 0.1], ..Default::default() };
        let black = graded_pixel(&params, [0, 0, 0, 255]);
        // Black (linear 0) -> offset 0.1 linear -> sRGB encode.
        let expected = linear_to_srgb_u8(0.1);
        assert_eq!(black, [expected, expected, expected, 255]);
        assert!(expected > 10, "lift must visibly raise black, got {expected}");
        // White (linear 1) -> 1 + 0.1 clamps back to 1.
        assert_eq!(graded_pixel(&params, [255, 255, 255, 255]), [255, 255, 255, 255]);
    }

    #[test]
    fn gain_scales_nonblack_and_keeps_black_black() {
        let params = ColorGradingParams { gain: [1.0, 1.0, 1.0], ..Default::default() };
        assert_eq!(graded_pixel(&params, [0, 0, 0, 255]), [0, 0, 0, 255]);
        let mid = graded_pixel(&params, [128, 128, 128, 255]);
        assert!(mid[0] > 128, "slope 2 must raise midtones, got {}", mid[0]);
    }

    #[test]
    fn gamma_delta_shifts_midtones_monotonically() {
        let brighten = ColorGradingParams { gamma: [0.5, 0.5, 0.5], ..Default::default() };
        let darken = ColorGradingParams { gamma: [-0.5, -0.5, -0.5], ..Default::default() };
        let source = [64, 96, 128, 192];
        let up = graded_pixel(&brighten, [128, 128, 128, 255]);
        let down = graded_pixel(&darken, [128, 128, 128, 255]);
        assert!(up[0] > 128 && 128 > down[0], "gamma must bracket the midtone: {} / {}", up[0], down[0]);
        // Monotonic across the range at fixed params.
        let mut previous = 0u8;
        for v in source {
            let out = graded_pixel(&brighten, [v, v, v, 200])[0];
            assert!(out >= previous, "gamma curve must be monotonic non-decreasing");
            previous = out;
        }
        // Alpha never changes.
        assert_eq!(graded_pixel(&brighten, [128, 128, 128, 200])[3], 200);
    }

    #[test]
    fn per_channel_params_apply_independently() {
        let params = ColorGradingParams { lift: [0.1, 0.0, 0.0], ..Default::default() };
        let out = graded_pixel(&params, [0, 0, 0, 255]);
        assert!(out[0] > 0 && out[1] == 0 && out[2] == 0, "lift_r only: {out:?}");
    }

    #[test]
    fn params_from_parameters_reads_preset_names_and_defaults_neutral() {
        assert!(ColorGradingParams::from_parameters(&[]).is_neutral());
        let effect = create_color_grading_effect(&ColorGradingParams {
            lift: [0.03, 0.02, 0.01],
            gamma: [-0.01, 0.0, 0.02],
            gain: [0.0, 0.0, 0.0],
        });
        assert_eq!(effect.effect_type, crate::effects::EffectType::ColorGrading);
        let params = ColorGradingParams::from_parameters(&effect.parameters);
        assert_eq!(params.lift, [0.03, 0.02, 0.01]);
        assert_eq!(params.gamma, [-0.01, 0.0, 0.02]);
        assert_eq!(params.gain, [0.0, 0.0, 0.0]);
    }
}
