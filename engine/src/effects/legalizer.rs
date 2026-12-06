//! Luma and chroma limiting for packed RGBA8 frames.
//! Uses the Rec.709 matrix with full-range working values and applies
//! studio-range bounds before converting back to RGB.

use serde::{Deserialize, Serialize};

/// Legalizer parameters.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LegalizerParams {
    /// If true, soft-clip at the knee instead of hard clamping.
    /// Soft-clip preserves gradient detail near the limits.
    pub soft_clip: bool,
    /// Knee point (0.0–1.0). Below this, pass-through. Above, soft-clip.
    /// Default 0.9 = soft-clip starts at 90% of legal range.
    pub knee: f32,
}

impl Default for LegalizerParams {
    fn default() -> Self {
        Self {
            soft_clip: true,
            knee: 0.9,
        }
    }
}

const KR: f32 = 0.2126;
const KG: f32 = 0.7152;
const KB: f32 = 0.0722;
const CB_TO_B: f32 = 1.8556;
const CR_TO_R: f32 = 1.5748;

/// Limit a full-range Rec.709 RGBA8 frame and preserve alpha.
/// The result remains RGBA8. The encoder controls the output range and metadata.
pub fn legalize_rgba8(pixels: &mut [u8], params: &LegalizerParams) {
    for pixel in pixels.chunks_exact_mut(4) {
        let r = f32::from(pixel[0]);
        let g = f32::from(pixel[1]);
        let b = f32::from(pixel[2]);
        let y = KR * r + KG * g + KB * b;
        let cb = (b - y) / CB_TO_B + 128.0;
        let cr = (r - y) / CR_TO_R + 128.0;

        let y = legalize_channel(y, 16.0, 235.0, params);
        let cb = legalize_channel(cb, 16.0, 240.0, params) - 128.0;
        let cr = legalize_channel(cr, 16.0, 240.0, params) - 128.0;

        let dr = cr * CR_TO_R;
        let db = cb * CB_TO_B;
        let dg = -(KR * dr + KB * db) / KG;
        let offsets = [dr, dg, db];

        // Reduce chroma uniformly if RGB would go out of gamut. This keeps
        // the limited luma intact when reconstructing highly saturated colors.
        let mut chroma_scale = 1.0f32;
        for offset in offsets {
            if offset > 0.0 {
                chroma_scale = chroma_scale.min((255.0 - y) / offset);
            } else if offset < 0.0 {
                chroma_scale = chroma_scale.min(-y / offset);
            }
        }
        for (channel, offset) in pixel[..3].iter_mut().zip(offsets) {
            *channel = (y + chroma_scale * offset).round().clamp(0.0, 255.0) as u8;
        }
    }
}

/// Legalize a single channel value to `[lo, hi]`.
///
/// If `soft_clip` is true and `knee < 1.0`, values above `lo + knee * (hi - lo)`
/// (and below `lo + (1 - knee) * (hi - lo)`) are soft-clipped with a smooth curve
/// rather than hard-clamped.
fn legalize_channel(value: f32, lo: f32, hi: f32, params: &LegalizerParams) -> f32 {
    if !params.soft_clip || !params.knee.is_finite() {
        return value.clamp(lo, hi);
    }
    let range = hi - lo;
    let knee = params.knee.clamp(0.5, 1.0);
    let high_knee = lo + knee * range;
    let low_knee = lo + (1.0 - knee) * range;

    if knee == 1.0 {
        return value.clamp(lo, hi);
    }
    if value > high_knee {
        // Soft-clip the top
        let excess = value - high_knee;
        let headroom = hi - high_knee;
        let compressed = headroom * (1.0 - (-excess / headroom).exp());
        high_knee + compressed
    } else if value < low_knee {
        // Soft-clip the bottom
        let excess = low_knee - value;
        let headroom = low_knee - lo;
        let compressed = headroom * (1.0 - (-excess / headroom).exp());
        low_knee - compressed
    } else {
        value
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legalize_pure_black() {
        let mut pixels = vec![0u8, 0, 0, 255];
        legalize_rgba8(&mut pixels, &LegalizerParams::default());
        // Y of pure black is 0, which is below 16 — should be lifted to ~16
        let y = (54 * pixels[0] as i32 + 183 * pixels[1] as i32 + 19 * pixels[2] as i32) >> 8;
        assert!(y >= 14 && y <= 20, "expected legal black ~16, got y={}", y);
    }

    #[test]
    fn legalize_pure_white() {
        let mut pixels = vec![255u8, 255, 255, 255];
        legalize_rgba8(&mut pixels, &LegalizerParams::default());
        // Y of pure white is 255, which is above 235 — should be lowered
        let y = (54 * pixels[0] as i32 + 183 * pixels[1] as i32 + 19 * pixels[2] as i32) >> 8;
        assert!(y <= 238, "expected legal white ~235, got y={}", y);
    }

    #[test]
    fn legalize_mid_gray_unchanged() {
        let mut pixels = vec![128u8, 128, 128, 255];
        let orig_y = (54 * 128 + 183 * 128 + 19 * 128) >> 8;
        legalize_rgba8(&mut pixels, &LegalizerParams::default());
        let new_y = (54 * pixels[0] as i32 + 183 * pixels[1] as i32 + 19 * pixels[2] as i32) >> 8;
        // Mid-gray (Y ~128) is well inside legal range — should be unchanged
        assert!((new_y - orig_y).abs() <= 2, "expected ~unchanged, orig={} new={}", orig_y, new_y);
    }

    #[test]
    fn hard_clamp_mode() {
        let params = LegalizerParams { soft_clip: false, knee: 0.9 };
        let mut pixels = [0, 0, 0, 127, 255, 255, 255, 42, 100, 120, 130, 210];
        legalize_rgba8(&mut pixels, &params);
        assert_eq!(pixels, [16, 16, 16, 127, 235, 235, 235, 42, 100, 120, 130, 210]);
    }

    #[test]
    fn saturated_colors_stay_within_luma_and_chroma_limits() {
        let mut pixels = [255, 0, 0, 255, 0, 255, 255, 255, 0, 0, 255, 255];
        legalize_rgba8(&mut pixels, &LegalizerParams::default());
        for pixel in pixels.chunks_exact(4) {
            let [r, g, b] = [pixel[0], pixel[1], pixel[2]].map(f32::from);
            let y = KR * r + KG * g + KB * b;
            let cb = (b - y) / CB_TO_B + 128.0;
            let cr = (r - y) / CR_TO_R + 128.0;
            // Allow one code of error from quantizing the reconstructed RGB.
            assert!((15.0..=236.0).contains(&y));
            assert!((15.0..=241.0).contains(&cb));
            assert!((15.0..=241.0).contains(&cr));
        }
    }
}
