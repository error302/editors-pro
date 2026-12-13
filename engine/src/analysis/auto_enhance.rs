//! Offline one-tap auto-enhancements derived from real frame statistics.
//!
//! Everything here is pure math over a composed RGBA8 frame plus the
//! existing filter implementations (`effects::filters`), so a derived
//! parameter set measurably moves the rendered pixels when applied as
//! ordinary clip effects, and persists with the clip like any manual
//! adjustment. No fabricated analysis: when a frame cannot be measured
//! the caller gets `None` / an error instead of neutral-looking numbers.
//!
//! ## Filter units (read from `effects/filters.rs`, not assumed)
//!
//! - Brightness (`brightness`, -1..1): additive, `adj = value * 255` codes
//!   added to every channel (truncated to `i16`).
//! - Contrast (`contrast`, -1..1): multiplicative about 128,
//!   `factor = 1 + value`, so `value = factor - 1`.
//! - Saturation (`saturation`, 0..3, neutral 1): `out = gray + (in - gray) * value`
//!   with `gray = 0.299R + 0.587G + 0.114B`.
//! - Temperature (`temperature`, -1..1): `R += value * 30`, `B -= value * 30`,
//!   G unchanged, so the R-B balance moves by `60 * value` codes at most.
//!
//! ## Color-match derivation (application order matters)
//!
//! Dart applies the four derived effects in the order Temperature →
//! Saturation → Contrast → Brightness (new effect instances appended to
//! the clip, so pre-existing grades are preserved and the stats below —
//! measured on the composed frame including those grades — remain the
//! correct starting point). The derivation predicts that exact order:
//!
//! 1. Contrast factor `k = clamp(ref_luma_std / tgt_luma_std, 0.7, 1.4)`
//!    (1.0 when either stddev is ~0, e.g. solid frames); param `k - 1`.
//! 2. Exposure stops `clamp(log2(ref_luma / tgt_luma), -1, 1)`; the
//!    desired mean luma after matching is `tgt_luma * 2^stops`.
//! 3. Temperature/saturation are solved jointly (3 damped iterations)
//!    against the predicted mean vector: temperature hits the reference
//!    R-B balance after the saturation and contrast scaling
//!    (`final_R-B = k * s * ((Rt-Bt) + 60t)`), saturation hits the
//!    reference mean chroma magnitude after the temperature shift
//!    (first-order estimate using the frame's mean chroma unit vector,
//!    because mean magnitude is nonlinear under a constant chroma
//!    offset), each clamped to its filter range (saturation 0.7–1.3).
//! 4. Brightness codes close the remaining luma gap after steps 1–3:
//!    `param = clamp((desired_luma - predicted_luma) / 255, -1, 1)`.
//!
//! Clipping at 0/255 and the mean-magnitude approximation mean a match
//! whose required temperature exceeds ±1 (a >60-code R-B swing after
//! scaling) or whose exposure exceeds ±1 stop lands as close as the
//! filter ranges allow rather than exactly on the reference — the
//! direction is always honest, the endpoint is bounded.
//!
//! ## Auto-balance derivation
//!
//! Median luma (robust to clipped highlights/shadows) is driven toward
//! 118/255: `stops = clamp(log2(118 / max(median, 16)), -1, 1)` with a
//! ±0.04-stop deadband so an already-balanced frame derives ~0. The
//! same multiplicative-to-additive mapping as above converts stops to
//! Brightness codes (at the floored median, so an all-black frame still
//! lifts measurably instead of dividing by zero). When more than 5% of
//! pixels sit at luma ≤15 (the scopes legal-range floor), a shadows
//! lift is suggested: Contrast −0.10 (factor 0.9 raises everything
//! below 128) applied *before* Brightness, with the brightness code
//! count computed after that predicted contrast move so the median
//! still lands on target.

use serde::{Deserialize, Serialize};

/// Full-range BT.709 luma (float form of the integer transform in
/// `analysis/scopes.rs`: 0.2126/0.7152/0.0722).
fn luma709(r: f64, g: f64, b: f64) -> f64 {
    0.2126 * r + 0.7152 * g + 0.0722 * b
}

/// Statistics of one composed frame used by both derivations.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FrameStats {
    pub mean_r: f64,
    pub mean_g: f64,
    pub mean_b: f64,
    /// Mean BT.709 luma, 0–255.
    pub luma_mean: f64,
    /// Population stddev of BT.709 luma.
    pub luma_std: f64,
    /// Median BT.709 luma (from the rounded-code histogram), 0–255.
    pub median_luma: f64,
    /// Fraction of pixels with rounded luma ≤ 15 (below the 16–235
    /// legal band the scopes use).
    pub clipped_black_fraction: f64,
    /// Mean per-pixel chroma magnitude `|(Cb, Cr)|` (BT.709 offsets).
    pub chroma_mag_mean: f64,
    /// Mean per-pixel chroma unit vector (direction of the average
    /// chroma). Zero when the frame is achromatic. Used only to
    /// predict how a constant temperature shift moves the mean
    /// magnitude (first order).
    pub chroma_unit_cb: f64,
    pub chroma_unit_cr: f64,
}

/// Measure a packed RGBA8 frame. Returns `None` for an empty or
/// incomplete frame so callers surface an error instead of grading
/// against zeros.
pub fn compute_frame_stats(pixels: &[u8], width: usize, height: usize) -> Option<FrameStats> {
    let count = width.checked_mul(height)?;
    if count == 0 || pixels.len() < count.saturating_mul(4) {
        return None;
    }
    let mut sum_r = 0.0f64;
    let mut sum_g = 0.0f64;
    let mut sum_b = 0.0f64;
    let mut sum_luma = 0.0f64;
    let mut sum_luma_sq = 0.0f64;
    let mut sum_chroma_mag = 0.0f64;
    let mut sum_unit_cb = 0.0f64;
    let mut sum_unit_cr = 0.0f64;
    let mut unit_count = 0u64;
    let mut bins = [0u64; 256];

    for pixel in pixels[..count * 4].chunks_exact(4) {
        let r = f64::from(pixel[0]);
        let g = f64::from(pixel[1]);
        let b = f64::from(pixel[2]);
        sum_r += r;
        sum_g += g;
        sum_b += b;
        let luma = luma709(r, g, b);
        sum_luma += luma;
        sum_luma_sq += luma * luma;
        let bin = luma.round().clamp(0.0, 255.0) as usize;
        bins[bin] += 1;

        // BT.709 chroma offsets (float form of scopes.rs coefficients).
        let cb = -0.1146 * r - 0.3854 * g + 0.5 * b;
        let cr = 0.5 * r - 0.4542 * g - 0.0458 * b;
        let mag = cb.hypot(cr);
        sum_chroma_mag += mag;
        if mag > 1e-6 {
            sum_unit_cb += cb / mag;
            sum_unit_cr += cr / mag;
            unit_count += 1;
        }
    }

    let n = count as f64;
    let luma_mean = sum_luma / n;
    let luma_var = (sum_luma_sq / n - luma_mean * luma_mean).max(0.0);
    let clipped_black: u64 = bins[..16].iter().sum();
    // Median position (1-indexed, upper median for even counts).
    let median_target = (count as u64 + 1) / 2;
    let mut cumulative = 0u64;
    let mut median_luma = 255.0;
    for (bin, &c) in bins.iter().enumerate() {
        cumulative += c;
        if cumulative >= median_target {
            median_luma = bin as f64;
            break;
        }
    }
    let (unit_cb, unit_cr) = if unit_count > 0 {
        (
            sum_unit_cb / unit_count as f64,
            sum_unit_cr / unit_count as f64,
        )
    } else {
        (0.0, 0.0)
    };

    Some(FrameStats {
        mean_r: sum_r / n,
        mean_g: sum_g / n,
        mean_b: sum_b / n,
        luma_mean,
        luma_std: luma_var.sqrt(),
        median_luma,
        clipped_black_fraction: clipped_black as f64 / n,
        chroma_mag_mean: sum_chroma_mag / n,
        chroma_unit_cb: unit_cb,
        chroma_unit_cr: unit_cr,
    })
}

/// Parameters for the Temperature/Saturation/Contrast/Brightness filter
/// stack, in each filter's own units (see module docs).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ColorMatchParams {
    /// Exposure correction in stops (log2 luma ratio, clamped ±1).
    pub exposure_stops: f32,
    /// Brightness filter param (-1..1, additive codes = value × 255).
    pub brightness: f32,
    /// Contrast filter param (-1..1; factor = 1 + value).
    pub contrast: f32,
    /// Temperature filter param (-1..1; R += 30·value, B -= 30·value).
    pub temperature: f32,
    /// Saturation filter param (0..3, neutral 1; derived within 0.7–1.3).
    pub saturation: f32,
}

fn clamp_f64(v: f64, lo: f64, hi: f64) -> f64 {
    v.clamp(lo, hi)
}

/// Derive clip-to-clip color-match parameters from measured stats.
pub fn derive_color_match(reference: &FrameStats, target: &FrameStats) -> ColorMatchParams {
    // 1. Contrast factor from luma stddev ratio.
    let k = if target.luma_std > 1e-3 && reference.luma_std > 1e-3 {
        clamp_f64(reference.luma_std / target.luma_std, 0.7, 1.4)
    } else {
        1.0
    };

    // 2. Exposure stops and the luma the mean should land on.
    let tgt_eff = target.luma_mean.max(1.0);
    let ref_eff = reference.luma_mean.max(1.0);
    let stops = clamp_f64((ref_eff / tgt_eff).log2(), -1.0, 1.0);
    let desired_luma = tgt_eff * 2.0f64.powf(stops);

    // 3. Temperature + saturation joint solve against the mean vector.
    let mut saturation = if target.chroma_mag_mean > 1e-3 {
        clamp_f64((reference.chroma_mag_mean / target.chroma_mag_mean) / k, 0.7, 1.3)
    } else {
        1.0
    };
    let mut temperature = 0.0f64;
    let target_rb = target.mean_r - target.mean_b;
    let reference_rb = reference.mean_r - reference.mean_b;
    for _ in 0..3 {
        let denom = k * saturation;
        temperature = if denom.abs() > 1e-6 {
            clamp_f64((reference_rb / denom - target_rb) / 60.0, -1.0, 1.0)
        } else {
            0.0
        };
        // Temperature's constant chroma offset, BT.709 coefficients:
        // dCb = (-0.1146 - 0.5) * 30t, dCr = (0.5 + 0.0458) * 30t.
        let dcb = -18.438 * temperature;
        let dcr = 16.374 * temperature;
        let mag_after_temp = if target.chroma_mag_mean > 1e-3 {
            (target.chroma_mag_mean + dcb * target.chroma_unit_cb + dcr * target.chroma_unit_cr)
                .max(0.0)
        } else {
            // Achromatic target: the temperature shift itself is the
            // only chroma source; approximate its magnitude directly.
            dcb.hypot(dcr)
        };
        if mag_after_temp > 1e-3 && reference.chroma_mag_mean > 0.0 {
            saturation = clamp_f64(reference.chroma_mag_mean / (k * mag_after_temp), 0.7, 1.3);
        } else if target.chroma_mag_mean <= 1e-3 {
            saturation = 1.0;
        }
    }

    // 4. Brightness closes the luma gap left after steps 1–3, predicted
    // on the mean vector (every filter step above is linear, so the
    // mean transforms exactly until 0/255 clipping).
    let mut m = [
        target.mean_r + 30.0 * temperature,
        target.mean_g,
        target.mean_b - 30.0 * temperature,
    ];
    let gray = 0.299 * m[0] + 0.587 * m[1] + 0.114 * m[2];
    m = [
        gray + (m[0] - gray) * saturation,
        gray + (m[1] - gray) * saturation,
        gray + (m[2] - gray) * saturation,
    ];
    m = [
        128.0 + (m[0] - 128.0) * k,
        128.0 + (m[1] - 128.0) * k,
        128.0 + (m[2] - 128.0) * k,
    ];
    let predicted_luma = luma709(m[0], m[1], m[2]);
    let brightness = clamp_f64((desired_luma - predicted_luma) / 255.0, -1.0, 1.0);

    ColorMatchParams {
        exposure_stops: stops as f32,
        brightness: brightness as f32,
        contrast: (k - 1.0) as f32,
        temperature: temperature as f32,
        saturation: saturation as f32,
    }
}

/// Parameters for one-tap auto-balance of a single clip.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct AutoBalanceParams {
    /// Exposure correction in stops (clamped ±1, deadbanded near 0).
    pub exposure_stops: f32,
    /// Brightness filter param (-1..1, additive codes = value × 255).
    pub brightness: f32,
    /// Contrast filter param; −0.10 when a shadows lift is suggested,
    /// else 0. Applied before Brightness.
    pub contrast: f32,
    /// Median luma measured on the frame (0–255).
    pub median_luma: f32,
    /// Fraction of pixels at rounded luma ≤ 15.
    pub clipped_black_fraction: f32,
    /// True when clipped-black exceeds 5% and the contrast lift applies.
    pub shadows_lift: bool,
}

/// Median luma an auto-balanced frame is driven toward (of 255).
pub const AUTO_BALANCE_TARGET_MEDIAN: f64 = 118.0;
/// Clipped-black fraction above which the shadows lift is suggested.
pub const AUTO_BALANCE_CLIP_THRESHOLD: f64 = 0.05;
/// Contrast param used for the shadows lift (factor 0.9 about 128).
pub const AUTO_BALANCE_SHADOW_LIFT_CONTRAST: f64 = -0.10;

/// Derive auto-balance parameters from measured stats.
pub fn derive_auto_balance(stats: &FrameStats) -> AutoBalanceParams {
    // Floor the median at the legal-range black (16) so a black frame
    // derives a finite, maximal lift instead of log2(inf).
    let median_eff = stats.median_luma.max(16.0);
    let mut stops = clamp_f64(
        (AUTO_BALANCE_TARGET_MEDIAN / median_eff).log2(),
        -1.0,
        1.0,
    );
    if stops.abs() < 0.04 {
        stops = 0.0;
    }
    let desired_median = median_eff * 2.0f64.powf(stops);

    let shadows_lift = stats.clipped_black_fraction > AUTO_BALANCE_CLIP_THRESHOLD;
    let contrast = if shadows_lift {
        AUTO_BALANCE_SHADOW_LIFT_CONTRAST
    } else {
        0.0
    };
    let factor = 1.0 + contrast;
    // Contrast is applied first, about 128 — predicted on the *actual*
    // median so an all-black frame still lands on `desired_median`.
    let predicted_median = 128.0 + (stats.median_luma - 128.0) * factor;
    let brightness = clamp_f64((desired_median - predicted_median) / 255.0, -1.0, 1.0);

    AutoBalanceParams {
        exposure_stops: stops as f32,
        brightness: brightness as f32,
        contrast: contrast as f32,
        median_luma: stats.median_luma as f32,
        clipped_black_fraction: stats.clipped_black_fraction as f32,
        shadows_lift,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::effects::filters::FilterType;
    use crate::effects::EffectParameter;

    /// 16×16 frame: base color plus a deterministic per-pixel luminance
    /// ripple (same offset on all channels) so luma has real stddev.
    fn frame(base: [u8; 3], amp: i32) -> (Vec<u8>, u32, u32) {
        let (w, h) = (16u32, 16u32);
        let mut px = Vec::with_capacity((w * h * 4) as usize);
        for i in 0..(w * h) as i32 {
            let offset = ((i % 17) - 8) * amp / 8;
            for c in 0..3 {
                let v = base[c] as i32 + offset;
                px.push(v.clamp(0, 255) as u8);
            }
            px.push(255);
        }
        (px, w, h)
    }

    fn stats_of(px: &[u8], w: u32, h: u32) -> FrameStats {
        compute_frame_stats(px, w as usize, h as usize).expect("frame must measure")
    }

    fn apply_filter(px: &mut [u8], w: u32, h: u32, filter: FilterType, param: &str, value: f32) {
        let params = vec![EffectParameter::new(param, param, value, -3.0, 3.0, 0.01)];
        filter.apply_to_frame(px, w, h, &params);
    }

    /// Apply exactly the stack Dart applies, in order.
    fn apply_match(px: &mut [u8], w: u32, h: u32, p: &ColorMatchParams) {
        apply_filter(px, w, h, FilterType::Temperature, "temperature", p.temperature);
        apply_filter(px, w, h, FilterType::Saturation, "saturation", p.saturation);
        apply_filter(px, w, h, FilterType::Contrast, "contrast", p.contrast);
        apply_filter(px, w, h, FilterType::Brightness, "brightness", p.brightness);
    }

    /// Apply exactly the stack Dart applies for auto-balance.
    fn apply_auto(px: &mut [u8], w: u32, h: u32, p: &AutoBalanceParams) {
        apply_filter(px, w, h, FilterType::Contrast, "contrast", p.contrast);
        apply_filter(px, w, h, FilterType::Brightness, "brightness", p.brightness);
    }

    fn mean_err(a: &FrameStats, b: &FrameStats) -> f64 {
        (a.mean_r - b.mean_r).abs() + (a.mean_g - b.mean_g).abs() + (a.mean_b - b.mean_b).abs()
    }

    #[test]
    fn empty_or_incomplete_frame_measures_none() {
        assert!(compute_frame_stats(&[], 0, 0).is_none());
        assert!(compute_frame_stats(&[0u8; 8], 4, 4).is_none());
    }

    #[test]
    fn color_match_warm_dark_ref_moves_cool_bright_target() {
        let (ref_px, w, h) = frame([108, 88, 66], 16);
        let (tgt_px, _, _) = frame([152, 162, 182], 16);
        let ref_stats = stats_of(&ref_px, w, h);
        let tgt_stats = stats_of(&tgt_px, w, h);

        let p = derive_color_match(&ref_stats, &tgt_stats);
        // Direction + bounds.
        assert!(p.temperature > 0.3, "warm-up expected, got {}", p.temperature);
        assert!(p.exposure_stops < -0.5, "darken expected, got {}", p.exposure_stops);
        assert!(p.brightness < 0.0, "brightness param {}", p.brightness);
        assert!(p.exposure_stops.abs() <= 1.0);
        assert!((-1.0..=1.0).contains(&p.temperature));
        assert!((-1.0..=1.0).contains(&p.brightness));
        assert!((-1.0..=1.0).contains(&p.contrast));
        assert!((0.7..=1.3).contains(&p.saturation), "saturation {}", p.saturation);

        let mut out = tgt_px.clone();
        apply_match(&mut out, w, h, &p);
        let out_stats = stats_of(&out, w, h);
        eprintln!(
            "color_match: ref mean [{:.1},{:.1},{:.1}] luma {:.1} | tgt [{:.1},{:.1},{:.1}] \
             luma {:.1} | params {:?} | out [{:.1},{:.1},{:.1}] luma {:.1}",
            ref_stats.mean_r, ref_stats.mean_g, ref_stats.mean_b, ref_stats.luma_mean,
            tgt_stats.mean_r, tgt_stats.mean_g, tgt_stats.mean_b, tgt_stats.luma_mean,
            p,
            out_stats.mean_r, out_stats.mean_g, out_stats.mean_b, out_stats.luma_mean
        );
        let before = mean_err(&tgt_stats, &ref_stats);
        let after = mean_err(&out_stats, &ref_stats);
        assert!(
            after < before * 0.4,
            "channel-mean error must shrink most of the way: before {before:.1}, after {after:.1} \
             (ref [{:.1},{:.1},{:.1}] tgt [{:.1},{:.1},{:.1}] out [{:.1},{:.1},{:.1}], params {:?})",
            ref_stats.mean_r, ref_stats.mean_g, ref_stats.mean_b,
            tgt_stats.mean_r, tgt_stats.mean_g, tgt_stats.mean_b,
            out_stats.mean_r, out_stats.mean_g, out_stats.mean_b, p
        );
        for (name, got, want) in [
            ("r", out_stats.mean_r, ref_stats.mean_r),
            ("g", out_stats.mean_g, ref_stats.mean_g),
            ("b", out_stats.mean_b, ref_stats.mean_b),
        ] {
            assert!(
                (got - want).abs() <= 14.0,
                "channel {name} mean {got:.1} must land within 14 codes of reference {want:.1}"
            );
        }
        assert!(
            (out_stats.luma_mean - ref_stats.luma_mean).abs() <= 10.0,
            "luma {} vs reference {}",
            out_stats.luma_mean, ref_stats.luma_mean
        );
    }

    #[test]
    fn color_match_identical_frames_is_near_neutral() {
        let (px, w, h) = frame([120, 110, 100], 16);
        let s = stats_of(&px, w, h);
        let p = derive_color_match(&s, &s);
        assert!(p.temperature.abs() < 0.05, "temperature {}", p.temperature);
        assert!(p.brightness.abs() < 0.02, "brightness {}", p.brightness);
        assert!(p.contrast.abs() < 0.05, "contrast {}", p.contrast);
        assert!((p.saturation - 1.0).abs() < 0.05, "saturation {}", p.saturation);
        assert!(p.exposure_stops.abs() < 0.05, "stops {}", p.exposure_stops);
    }

    #[test]
    fn auto_balance_dark_frame_gets_positive_exposure_and_lifts() {
        let (px, w, h) = frame([45, 45, 45], 8);
        let s = stats_of(&px, w, h);
        let p = derive_auto_balance(&s);
        assert!(p.exposure_stops > 0.9, "stops {}", p.exposure_stops);
        assert!(p.brightness > 0.0, "brightness {}", p.brightness);

        let mut out = px.clone();
        apply_auto(&mut out, w, h, &p);
        let after = stats_of(&out, w, h);
        assert!(after.median_luma > s.median_luma, "median must rise: {} -> {}", s.median_luma, after.median_luma);
        assert!(
            (after.median_luma - AUTO_BALANCE_TARGET_MEDIAN).abs()
                < (s.median_luma - AUTO_BALANCE_TARGET_MEDIAN).abs(),
            "median {} must move toward {} from {}",
            after.median_luma, AUTO_BALANCE_TARGET_MEDIAN, s.median_luma
        );
    }

    #[test]
    fn auto_balance_bright_frame_gets_negative_exposure() {
        let (px, w, h) = frame([212, 212, 212], 8);
        let s = stats_of(&px, w, h);
        let p = derive_auto_balance(&s);
        assert!(p.exposure_stops < -0.5, "stops {}", p.exposure_stops);
        assert!(p.brightness < 0.0, "brightness {}", p.brightness);

        let mut out = px.clone();
        apply_auto(&mut out, w, h, &p);
        let after = stats_of(&out, w, h);
        assert!(
            (after.median_luma - AUTO_BALANCE_TARGET_MEDIAN).abs() <= 16.0,
            "median {} must land near target from {}",
            after.median_luma, s.median_luma
        );
    }

    #[test]
    fn auto_balance_already_balanced_is_zero() {
        let (px, w, h) = frame([118, 118, 118], 8);
        let s = stats_of(&px, w, h);
        let p = derive_auto_balance(&s);
        assert!(p.exposure_stops.abs() < 0.04, "stops {}", p.exposure_stops);
        assert!(p.brightness.abs() < 0.02, "brightness {}", p.brightness);
    }

    #[test]
    fn auto_balance_clipped_blacks_trigger_shadow_lift() {
        // 20% near-black pixels, rest mid gray 90.
        let (w, h) = (16u32, 16u32);
        let mut px = Vec::new();
        for i in 0..(w * h) {
            let v = if i % 5 == 0 { 4u8 } else { 90u8 };
            px.extend_from_slice(&[v, v, v, 255]);
        }
        let s = stats_of(&px, w, h);
        assert!(s.clipped_black_fraction > 0.05, "clipped {}", s.clipped_black_fraction);
        let p = derive_auto_balance(&s);
        assert!(p.shadows_lift, "shadow lift expected: {:?}", p);
        assert!((p.contrast - AUTO_BALANCE_SHADOW_LIFT_CONTRAST as f32).abs() < 1e-6);

        // Same median neighborhood without clipped blacks: no lift.
        let (px2, _, _) = frame([90, 90, 90], 0);
        let s2 = stats_of(&px2, w, h);
        let p2 = derive_auto_balance(&s2);
        assert!(!p2.shadows_lift);
        assert_eq!(p2.contrast, 0.0);
    }
}
