//! Multicam audio sync by cross-correlation.
//!
//! The standard videographer workflow for angles recorded on separate
//! devices: decode each angle's own audio, find the lag at which the
//! two waveforms line up, and shift the target track's clips by that
//! lag. This module is analysis only — it never mutates a timeline.
//! The caller (`EditorsProEngine::estimate_multicam_audio_sync`)
//! turns the estimate into a clip shift, and refuses to guess when
//! the correlation peak is weak.
//!
//! ## Sign convention (load-bearing, tested)
//!
//! `estimate_audio_offset` returns `offset_ms` =
//! (source timestamp in the target signal of the matched moment)
//! minus (source timestamp in the reference signal of the same
//! moment). Positive therefore means the same moment carries the
//! *later* timestamp in the target file than in the reference file
//! (e.g. the target recorder started earlier and has pre-roll).
//! To align the target clips to the reference on the timeline, shift
//! them by `-offset_ms` at speed 1.0 (moving a clip later makes its
//! source content land later): the engine divides by the target
//! clip's speed when it converts the offset into a timeline shift.
//!
//! ## Method and cost
//!
//! Both signals are downmixed to mono and block-average resampled to
//! ~8 kHz (speech/music correlation does not need full rate; the
//! block average is a crude anti-alias lowpass). The offset is found
//! with an FFT-based normalised cross-correlation (iterative radix-2
//! Cooley–Tukey), so a 30 s reference against a 50 s search window at
//! 8 kHz is a ~1M-point FFT pair — sub-second work — instead of the
//! ~19 billion multiply-adds of a naive lag search. The peak lag is
//! refined to sub-sample precision by parabolic interpolation.
//! `confidence` is the normalised correlation peak in [0, 1]:
//! 1.0 for an exact match, near 0 for unrelated audio. Silence on
//! either side yields `None` — there is nothing honest to report.

/// Resampling target for correlation: 8 kHz keeps a 30 s window at
/// 240k samples while retaining the frequencies that carry sync.
pub const SYNC_SAMPLE_RATE: u32 = 8000;

/// Minimum normalised-correlation peak the engine will act on.
/// Below this the audio is treated as unrelated and sync is refused
/// rather than guessed.
pub const MIN_SYNC_CONFIDENCE: f64 = 0.3;

/// A measured audio offset and its confidence.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct AudioOffsetEstimate {
    /// See the module docs for the sign convention.
    pub offset_ms: f64,
    /// Normalised correlation peak, 0.0 (unrelated) to 1.0 (exact).
    pub confidence: f64,
}

/// Downmix interleaved samples to mono and resample to `target_rate`.
///
/// Downsampling uses a block average over each output sample's source
/// span (a crude but effective anti-alias lowpass); upsampling uses
/// linear interpolation. Non-finite input samples count as silence.
/// Returns an empty vector for degenerate (0 rate / 0 channels) input.
pub fn downmix_mono_resampled(
    samples: &[f32],
    sample_rate: u32,
    channels: u32,
    target_rate: u32,
) -> Vec<f32> {
    if sample_rate == 0 || channels == 0 || target_rate == 0 || samples.is_empty() {
        return Vec::new();
    }
    let channels = channels as usize;
    let frames = samples.len() / channels;
    if frames == 0 {
        return Vec::new();
    }
    let mut mono = Vec::with_capacity(frames);
    for frame in samples[..frames * channels].chunks_exact(channels) {
        let sum: f32 = frame
            .iter()
            .map(|s| if s.is_finite() { *s } else { 0.0 })
            .sum();
        mono.push(sum / channels as f32);
    }
    if sample_rate == target_rate {
        return mono;
    }
    let ratio = sample_rate as f64 / target_rate as f64;
    let out_len = ((frames as f64 / ratio).floor() as usize).max(1);
    let mut out = Vec::with_capacity(out_len);
    if ratio > 1.0 {
        // Block average: output i covers source [i*ratio, (i+1)*ratio).
        for i in 0..out_len {
            let start = (i as f64 * ratio).floor() as usize;
            let end = (((i + 1) as f64 * ratio).floor() as usize).max(start + 1);
            let end = end.min(frames);
            if start >= frames {
                break;
            }
            let slice = &mono[start..end.max(start + 1).min(frames)];
            out.push(slice.iter().sum::<f32>() / slice.len() as f32);
        }
    } else {
        for i in 0..out_len {
            let pos = i as f64 * ratio;
            let lo = pos.floor() as usize;
            let hi = (lo + 1).min(frames - 1);
            let frac = (pos - lo as f64) as f32;
            out.push(mono[lo] * (1.0 - frac) + mono[hi] * frac);
        }
    }
    out
}

/// Estimate `offset_ms` (see module docs) between two mono signals
/// that are already at `sample_rate`, where `reference` starts at
/// source time `reference_start_ms` and `target` at
/// `target_start_ms` (both in their own files' source clocks).
///
/// Returns `None` when either signal is silent/short — an honest
/// "cannot tell", never a guessed lag.
pub fn estimate_audio_offset(
    reference: &[f32],
    target: &[f32],
    sample_rate: u32,
    reference_start_ms: f64,
    target_start_ms: f64,
) -> Option<AudioOffsetEstimate> {
    if sample_rate == 0 || reference.len() < 4 || target.len() < 4 {
        return None;
    }
    if !reference_start_ms.is_finite() || !target_start_ms.is_finite() {
        return None;
    }
    let ref_energy: f64 = reference.iter().map(|s| (*s as f64).powi(2)).sum();
    let tgt_energy: f64 = target.iter().map(|s| (*s as f64).powi(2)).sum();
    let rms = |e: f64, n: usize| (e / n as f64).sqrt();
    // ~-80 dBFS: below this there is no waveform to correlate.
    if rms(ref_energy, reference.len()) < 1e-4 || rms(tgt_energy, target.len()) < 1e-4 {
        return None;
    }

    let conv = fft_correlation(reference, target);
    let n = reference.len() as i64;
    let m = target.len() as i64;

    // Per-segment normalised correlation. The FFT convolution runs
    // on globally mean-removed signals; each lag is then re-centred
    // on its overlapping segments (subtracting segment means via
    // prefix sums) so a DC difference between the two recordings
    // cannot depress the peak — confidence is 1.0 for an exact
    // match of the overlapping audio however the windows align.
    let ref_mean = reference.iter().sum::<f32>() as f64 / reference.len() as f64;
    let tgt_mean = target.iter().sum::<f32>() as f64 / target.len() as f64;
    let mut ref_sum = vec![0.0f64; reference.len() + 1];
    let mut ref_sq = vec![0.0f64; reference.len() + 1];
    for (i, s) in reference.iter().enumerate() {
        let centred = *s as f64 - ref_mean;
        ref_sum[i + 1] = ref_sum[i] + centred;
        ref_sq[i + 1] = ref_sq[i] + centred * centred;
    }
    let mut tgt_sum = vec![0.0f64; target.len() + 1];
    let mut tgt_sq = vec![0.0f64; target.len() + 1];
    for (i, s) in target.iter().enumerate() {
        let centred = *s as f64 - tgt_mean;
        tgt_sum[i + 1] = tgt_sum[i] + centred;
        tgt_sq[i + 1] = tgt_sq[i] + centred * centred;
    }

    // Require a meaningful overlap so a 2-sample coincidence at the
    // window edge cannot win: at least a quarter of the reference.
    let min_overlap = ((reference.len() / 4).max(1) as i64).min(n).min(m);

    let norm_at = |lag: i64| -> Option<f64> {
        if lag < -(n - 1) || lag > m - 1 {
            return None;
        }
        // Overlap: ref[i] with tgt[i+lag], both in range.
        let lo = 0.max(-lag) as usize;
        let hi = (n.min(m - lag)) as usize; // exclusive, in ref indices
        let k = hi.checked_sub(lo)?;
        if k == 0 || (k as i64) < min_overlap {
            return None;
        }
        let t_lo = (lo as i64 + lag) as usize;
        let kf = k as f64;
        let r_mean = (ref_sum[hi] - ref_sum[lo]) / kf;
        let t_mean = (tgt_sum[t_lo + k] - tgt_sum[t_lo]) / kf;
        let centred = conv[(lag + n - 1) as usize] - kf * r_mean * t_mean;
        let e_ref = (ref_sq[hi] - ref_sq[lo]) - kf * r_mean * r_mean;
        let e_tgt = (tgt_sq[t_lo + k] - tgt_sq[t_lo]) - kf * t_mean * t_mean;
        let denom = (e_ref.max(0.0) * e_tgt.max(0.0)).sqrt();
        Some(if denom > 0.0 { centred / denom } else { 0.0 })
    };

    let mut best: Option<(i64, f64)> = None; // (lag, normalised corr)
    for lag in -(n - 1)..=(m - 1) {
        if let Some(norm) = norm_at(lag) {
            if best.is_none_or(|(_, b)| norm > b) {
                best = Some((lag, norm));
            }
        }
    }
    let (peak_lag, peak_norm) = best?;
    if peak_norm <= 0.0 {
        return Some(AudioOffsetEstimate { offset_ms: 0.0, confidence: 0.0 });
    }

    // Parabolic sub-sample refinement around the peak.
    let norm_at_or_zero = |l: i64| norm_at(l).unwrap_or(0.0);
    let (y0, ym, yp) = (
        peak_norm,
        norm_at_or_zero(peak_lag - 1),
        norm_at_or_zero(peak_lag + 1),
    );
    let denom = ym - 2.0 * y0 + yp;
    let delta = if denom < 0.0 {
        (0.5 * (ym - yp) / denom).clamp(-1.0, 1.0)
    } else {
        0.0
    };

    let lag_ms = (peak_lag as f64 + delta) * 1000.0 / sample_rate as f64;
    Some(AudioOffsetEstimate {
        offset_ms: (target_start_ms - reference_start_ms) + lag_ms,
        confidence: peak_norm.clamp(0.0, 1.0),
    })
}

/// Cross-correlation via FFT convolution of `reverse(reference)`
/// with `target`, mean-removed. `conv[lag + n - 1]` equals
/// `sum_i reference[i] * target[i + lag]` over the overlap.
fn fft_correlation(reference: &[f32], target: &[f32]) -> Vec<f64> {
    let n = reference.len();
    let m = target.len();
    let ref_mean = reference.iter().sum::<f32>() as f64 / n as f64;
    let tgt_mean = target.iter().sum::<f32>() as f64 / m as f64;
    let size = (n + m).next_power_of_two().max(2);
    let mut fa = vec![Complex::default(); size];
    let mut fb = vec![Complex::default(); size];
    for (i, s) in reference.iter().enumerate() {
        fa[i] = Complex::new(*s as f64 - ref_mean, 0.0);
    }
    fa[..n].reverse();
    for (i, s) in target.iter().enumerate() {
        fb[i] = Complex::new(*s as f64 - tgt_mean, 0.0);
    }
    fft(&mut fa, false);
    fft(&mut fb, false);
    for i in 0..size {
        fa[i] = fa[i] * fb[i];
    }
    fft(&mut fa, true);
    fa[..n + m - 1].iter().map(|c| c.re).collect()
}

#[derive(Debug, Clone, Copy, Default)]
struct Complex {
    re: f64,
    im: f64,
}

impl Complex {
    fn new(re: f64, im: f64) -> Self {
        Self { re, im }
    }
}

impl std::ops::Mul for Complex {
    type Output = Complex;
    fn mul(self, rhs: Complex) -> Complex {
        Complex::new(
            self.re * rhs.re - self.im * rhs.im,
            self.re * rhs.im + self.im * rhs.re,
        )
    }
}

/// Iterative radix-2 Cooley–Tukey FFT. `input.len()` must be a
/// power of two (callers pad). `invert` conjugates the twiddles and
/// applies 1/n scaling, giving the inverse transform.
fn fft(input: &mut [Complex], invert: bool) {
    let n = input.len();
    if n <= 1 {
        return;
    }
    // Bit-reversal permutation.
    let mut j = 0usize;
    for i in 1..n {
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
        if i < j {
            input.swap(i, j);
        }
    }
    let mut len = 2usize;
    while len <= n {
        let ang = 2.0 * std::f64::consts::PI / len as f64 * if invert { 1.0 } else { -1.0 };
        let w_len = Complex::new(ang.cos(), ang.sin());
        for chunk in input.chunks_mut(len) {
            let mut w = Complex::new(1.0, 0.0);
            for k in 0..len / 2 {
                let u = chunk[k];
                let v = chunk[k + len / 2] * w;
                chunk[k] = Complex::new(u.re + v.re, u.im + v.im);
                chunk[k + len / 2] = Complex::new(u.re - v.re, u.im - v.im);
                w = w * w_len;
            }
        }
        len *= 2;
    }
    if invert {
        for c in input.iter_mut() {
            c.re /= n as f64;
            c.im /= n as f64;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Deterministic broadband noise in [-1, 1) (64-bit LCG).
    fn noise(len: usize, mut state: u64) -> Vec<f32> {
        (0..len)
            .map(|_| {
                state = state
                    .wrapping_mul(6364136223846793005)
                    .wrapping_add(1442695040888963407);
                (((state >> 33) as f32) / (1u64 << 31) as f32) - 1.0
            })
            .collect()
    }

    /// `signal` delayed by `delay` samples (zero pre-roll).
    fn delayed(signal: &[f32], delay: usize) -> Vec<f32> {
        let mut out = vec![0.0f32; delay + signal.len()];
        out[delay..].copy_from_slice(signal);
        out
    }

    fn naive_correlation(reference: &[f32], target: &[f32]) -> Vec<f64> {
        let n = reference.len() as i64;
        let m = target.len() as i64;
        let rm = reference.iter().sum::<f32>() as f64 / reference.len() as f64;
        let tm = target.iter().sum::<f32>() as f64 / target.len() as f64;
        (-(n - 1)..=(m - 1))
            .map(|lag| {
                (0..n)
                    .filter_map(|i| {
                        let j = i + lag;
                        (j >= 0 && j < m)
                            .then(|| (reference[i as usize] as f64 - rm) * (target[j as usize] as f64 - tm))
                    })
                    .sum()
            })
            .collect()
    }

    #[test]
    fn fft_correlation_matches_naive_on_small_signals() {
        let reference = noise(13, 42);
        let target = noise(17, 7);
        // fft_correlation mean-removes internally; feed the same
        // centred signals through the naive path by comparing shapes:
        // centre manually and reuse the public fn on already-centred
        // input (its internal centring is then a no-op in exact
        // arithmetic up to float noise).
        let centred = |v: &[f32]| {
            let mean = v.iter().sum::<f32>() / v.len() as f32;
            v.iter().map(|s| s - mean).collect::<Vec<f32>>()
        };
        let reference = centred(&reference);
        let target = centred(&target);
        let expected = naive_correlation(&reference, &target);
        let actual = fft_correlation(&reference, &target);
        assert_eq!(actual.len(), expected.len());
        for (a, e) in actual.iter().zip(&expected) {
            assert!((a - e).abs() < 1e-4, "fft {a} vs naive {e}");
        }
    }

    #[test]
    fn known_positive_offset_is_found() {
        // Target content sits 2.5 s later in its file than in the
        // reference file -> offset_ms = +2500 (module convention).
        let sr = 8000u32;
        let base = noise((6 * sr) as usize, 99);
        let reference = &base[..(4 * sr) as usize];
        let target = delayed(reference, (sr as usize * 5) / 2);
        let est = estimate_audio_offset(reference, &target, sr, 0.0, 0.0).unwrap();
        println!("+2.5s case: offset={:.3}ms confidence={:.4}", est.offset_ms, est.confidence);
        assert!((est.offset_ms - 2500.0).abs() < 1.0, "offset {}", est.offset_ms);
        assert!(est.confidence > 0.9, "confidence {}", est.confidence);
    }

    #[test]
    fn known_negative_offset_is_found() {
        // Target content sits 2.5 s earlier in its file (target
        // recorder started 2.5 s after the reference recorder):
        // target[src] = base[src + 20000], reference[src] = base[src].
        let sr = 8000u32;
        let base = noise((8 * sr) as usize, 7);
        let reference = &base[..(4 * sr) as usize];
        let target = &base[(sr as usize * 5) / 2..(sr as usize * 5) / 2 + (4 * sr) as usize];
        let est = estimate_audio_offset(reference, target, sr, 0.0, 0.0).unwrap();
        println!("-2.5s case: offset={:.3}ms confidence={:.4}", est.offset_ms, est.confidence);
        assert!((est.offset_ms + 2500.0).abs() < 2.0, "offset {}", est.offset_ms);
        assert!(est.confidence > 0.9);
    }

    #[test]
    fn window_start_times_enter_the_offset() {
        // Same lag, but the target window starts 1000 ms into its
        // file while the reference window starts at 500 ms: the
        // matched moment is 500 ms later in target timestamps.
        let sr = 1000u32;
        let base = noise(6000, 5);
        let reference = &base[..4000];
        let target = delayed(reference, 250);
        let est = estimate_audio_offset(reference, &target, sr, 500.0, 1000.0).unwrap();
        assert!((est.offset_ms - 750.0).abs() < 2.0, "offset {}", est.offset_ms);
    }

    #[test]
    fn fractional_sample_offset_is_refined() {
        // Delay by 250.4 samples at 1 kHz -> offset 250.4 ms.
        let sr = 1000u32;
        let base = noise(8000, 1234);
        let reference = base[1000..5000].to_vec();
        let delay = 250.4f64;
        let target: Vec<f32> = (0..6000)
            .map(|i| {
                let pos = i as f64 - delay;
                if pos < 0.0 || pos + 1.0 >= reference.len() as f64 {
                    0.0
                } else {
                    let lo = pos.floor() as usize;
                    let frac = (pos - lo as f64) as f32;
                    reference[lo] * (1.0 - frac) + reference[lo + 1] * frac
                }
            })
            .collect();
        let est = estimate_audio_offset(&reference, &target, sr, 0.0, 0.0).unwrap();
        println!("fractional case: offset={:.3}ms confidence={:.4}", est.offset_ms, est.confidence);
        assert!((est.offset_ms - 250.4).abs() < 0.6, "offset {}", est.offset_ms);
        assert!(est.confidence > MIN_SYNC_CONFIDENCE);
    }

    #[test]
    fn silence_is_honest_none() {
        let sr = 8000u32;
        let tone = noise(8000, 3);
        assert!(estimate_audio_offset(&vec![0.0; 8000], &tone, sr, 0.0, 0.0).is_none());
        assert!(estimate_audio_offset(&tone, &vec![0.0; 8000], sr, 0.0, 0.0).is_none());
        assert!(estimate_audio_offset(&[], &tone, sr, 0.0, 0.0).is_none());
    }

    #[test]
    fn clipped_signals_still_sync() {
        let sr = 8000u32;
        let base = noise(48000, 21);
        let clip = |v: &[f32]| v.iter().map(|s| s.clamp(-0.4, 0.4)).collect::<Vec<f32>>();
        let reference = clip(&base[..32000]);
        let target = clip(&delayed(&base[..32000], 8000));
        let est = estimate_audio_offset(&reference, &target, sr, 0.0, 0.0).unwrap();
        println!("clipped case: offset={:.3}ms confidence={:.4}", est.offset_ms, est.confidence);
        assert!((est.offset_ms - 1000.0).abs() < 2.0, "offset {}", est.offset_ms);
        assert!(est.confidence > MIN_SYNC_CONFIDENCE);
    }

    #[test]
    fn unrelated_audio_has_low_confidence() {
        let sr = 8000u32;
        let reference = noise(32000, 1);
        let target = noise(32000, 2);
        let est = estimate_audio_offset(&reference, &target, sr, 0.0, 0.0).unwrap();
        println!("unrelated case: confidence={:.4}", est.confidence);
        assert!(est.confidence < MIN_SYNC_CONFIDENCE, "confidence {}", est.confidence);
    }

    #[test]
    fn downmix_resamples_stereo_to_mono_8k() {
        // 44.1 kHz stereo constant 0.2/0.4 -> mono mean 0.3 at 8 kHz.
        let samples = [0.2f32, 0.4].repeat(44100);
        let mono = downmix_mono_resampled(&samples, 44100, 2, 8000);
        assert_eq!(mono.len(), 8000);
        assert!(mono.iter().all(|s| (s - 0.3).abs() < 1e-6));
        assert!(downmix_mono_resampled(&samples, 0, 2, 8000).is_empty());
        assert!(downmix_mono_resampled(&samples, 44100, 0, 8000).is_empty());
    }
}
