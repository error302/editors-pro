use serde::{Deserialize, Serialize};

/// Loudness analysis utilities (EBU R128 style).

/// Compute RMS (root mean square) level of audio samples in dB.
pub fn compute_rms_db(samples: &[f32]) -> f64 {
    if samples.is_empty() {
        return -f64::INFINITY;
    }
    let sum_sq: f64 = samples.iter().map(|&s| (s as f64) * (s as f64)).sum();
    let rms = (sum_sq / samples.len() as f64).sqrt();
    if rms < f64::EPSILON {
        -f64::INFINITY
    } else {
        20.0 * rms.log10()
    }
}

/// Compute peak level of audio samples in dB.
pub fn compute_peak_db(samples: &[f32]) -> f64 {
    if samples.is_empty() {
        return -f64::INFINITY;
    }
    let peak = samples.iter().fold(0.0f32, |a, &b| a.max(b.abs()));
    if peak < f32::EPSILON {
        -f64::INFINITY
    } else {
        20.0 * (peak as f64).log10()
    }
}

/// Compute LUFS (Loudness Units Full Scale) - simplified K-weighted.
/// This is a simplified approximation; a full EBU R128 implementation
/// requires K-weighting filters.
pub fn compute_lufs(samples: &[f32], sample_rate: u32) -> f64 {
    // Simplified: just compute RMS and add offset
    let rms = compute_rms_db(samples);
    // Approximate LUFS offset for K-weighting
    rms - 0.691
}

/// Phase F.5: Compute short-term LUFS (3-second window, per EBU R128).
pub fn compute_short_term_lufs(samples: &[f32], sample_rate: u32) -> f64 {
    let window_samples = (sample_rate as usize) * 3;
    if samples.len() < window_samples {
        return compute_lufs(samples, sample_rate);
    }
    let window = &samples[samples.len() - window_samples..];
    compute_lufs(window, sample_rate)
}

/// Phase F.5: Compute momentary LUFS (400ms window, per EBU R128).
pub fn compute_momentary_lufs(samples: &[f32], sample_rate: u32) -> f64 {
    let window_samples = (sample_rate as usize * 400) / 1000;
    if samples.len() < window_samples || window_samples == 0 {
        return compute_lufs(samples, sample_rate);
    }
    let window = &samples[samples.len() - window_samples..];
    compute_lufs(window, sample_rate)
}

/// Audio loudness stats.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LoudnessStats {
    pub rms_db: f64,
    pub peak_db: f64,
    pub lufs: f64,
    pub true_peak: f32,
}

/// Streaming loudness accumulator: the same mono-downmix RMS and peak
/// definitions as [`compute_lufs`]/[`compute_peak_db`] (mono frame =
/// average of the interleaved channels, LUFS = RMS dB − 0.691), but
/// accumulated chunk by chunk so a whole-timeline measurement never
/// materializes the full mix in memory. The peak is taken over the
/// original interleaved samples (not the mono downmix), which is the
/// safer quantity for the true-peak gain cap in
/// [`normalization_gain_db`].
#[derive(Debug, Clone, Default)]
pub struct LoudnessAccumulator {
    sum_sq_mono: f64,
    mono_frames: u64,
    peak: f32,
}

impl LoudnessAccumulator {
    pub fn new() -> Self {
        Self::default()
    }

    /// Fold one interleaved chunk in. A trailing partial frame
    /// (fewer samples than `channels`) is ignored.
    pub fn add_samples(&mut self, samples: &[f32], channels: u32) {
        let ch = (channels.max(1)) as usize;
        for frame in samples.chunks_exact(ch) {
            let mono: f64 = frame.iter().map(|&s| f64::from(s)).sum::<f64>() / ch as f64;
            self.sum_sq_mono += mono * mono;
            self.mono_frames += 1;
            for &s in frame {
                self.peak = self.peak.max(s.abs());
            }
        }
    }

    /// Total mono frames folded in so far.
    pub fn frames(&self) -> u64 {
        self.mono_frames
    }

    pub fn finish(&self) -> LoudnessStats {
        let (rms_db, lufs) = if self.mono_frames == 0 {
            (f64::NEG_INFINITY, f64::NEG_INFINITY)
        } else {
            let mean_sq = self.sum_sq_mono / self.mono_frames as f64;
            let rms = mean_sq.sqrt();
            if rms < f64::EPSILON {
                (f64::NEG_INFINITY, f64::NEG_INFINITY)
            } else {
                let db = 20.0 * rms.log10();
                (db, db - 0.691)
            }
        };
        LoudnessStats {
            rms_db,
            peak_db: if self.peak < f32::EPSILON {
                f64::NEG_INFINITY
            } else {
                20.0 * f64::from(self.peak).log10()
            },
            lufs,
            true_peak: self.peak,
        }
    }
}

/// Gain (dB) that moves a measured program to `target_lufs`.
///
/// - Desired gain is `target − measured`, clamped to ±12 dB.
/// - True-peak safety: the gain is additionally capped so the
///   measured sample peak lands at or below −1.5 dBFS
///   (`gain ≤ −1.5 − peak_db`). A program already peaking above
///   −1.5 dBFS is therefore turned *down* to the ceiling even when
///   the loudness target alone would raise it.
/// - Silence / non-finite measurements gain 0 dB (nothing to gain up,
///   and no finite correction exists).
pub fn normalization_gain_db(measured_lufs: f64, peak_db: f64, target_lufs: f64) -> f64 {
    if !measured_lufs.is_finite() || !target_lufs.is_finite() {
        return 0.0;
    }
    let desired = (target_lufs - measured_lufs).clamp(-12.0, 12.0);
    let capped = if peak_db.is_finite() {
        desired.min(-1.5 - peak_db)
    } else {
        desired
    };
    capped.clamp(-12.0, 12.0)
}

/// Analyze audio loudness.
pub fn analyze_loudness(samples: &[f32], sample_rate: u32) -> LoudnessStats {
    LoudnessStats {
        rms_db: compute_rms_db(samples),
        peak_db: compute_peak_db(samples),
        lufs: compute_lufs(samples, sample_rate),
        true_peak: samples.iter().fold(0.0f32, |a, &b| a.max(b.abs())),
    }
}

/// Phase F.5: Extended loudness stats with windowed measurements.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ExtendedLoudnessStats {
    pub rms_db: f64,
    pub peak_db: f64,
    pub integrated_lufs: f64,
    pub short_term_lufs: f64,
    pub momentary_lufs: f64,
    pub true_peak: f32,
}

/// Phase F.5: Analyze audio loudness with windowed short-term + momentary.
pub fn analyze_loudness_extended(samples: &[f32], sample_rate: u32) -> ExtendedLoudnessStats {
    ExtendedLoudnessStats {
        rms_db: compute_rms_db(samples),
        peak_db: compute_peak_db(samples),
        integrated_lufs: compute_lufs(samples, sample_rate),
        short_term_lufs: compute_short_term_lufs(samples, sample_rate),
        momentary_lufs: compute_momentary_lufs(samples, sample_rate),
        true_peak: samples.iter().fold(0.0f32, |a, &b| a.max(b.abs())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_rms_silence() {
        let samples = vec![0.0f32; 1000];
        let rms = compute_rms_db(&samples);
        assert!(rms.is_infinite() && rms.is_sign_negative());
    }

    #[test]
    fn test_peak_silence() {
        let samples = vec![0.0f32; 1000];
        let peak = compute_peak_db(&samples);
        assert!(peak.is_infinite() && peak.is_sign_negative());
    }

    #[test]
    fn test_rms_full_scale() {
        let samples = vec![1.0f32; 100];
        let rms = compute_rms_db(&samples);
        assert!((rms - 0.0).abs() < 0.1);
    }

    #[test]
    fn accumulator_matches_one_shot_measurements() {
        // Deterministic stereo pattern, folded in two uneven chunks.
        let mut samples = Vec::new();
        for i in 0..4800 {
            let v = ((i % 97) as f32 - 48.0) / 64.0 * 0.7;
            samples.push(v);
            samples.push(v * 0.5);
        }
        let mut acc = LoudnessAccumulator::new();
        acc.add_samples(&samples[..5000], 2);
        acc.add_samples(&samples[5000..], 2);
        let streamed = acc.finish();
        // One-shot reference: mono downmix exactly as analyze does.
        let mono: Vec<f32> = samples
            .chunks_exact(2)
            .map(|f| (f[0] + f[1]) / 2.0)
            .collect();
        let reference = analyze_loudness(&mono, 48000);
        assert!(
            (streamed.lufs - reference.lufs).abs() < 1e-6,
            "LUFS streamed {} vs one-shot {}",
            streamed.lufs,
            reference.lufs
        );
        assert!((streamed.lufs - compute_lufs(&mono, 48000)).abs() < 1e-6);
        assert!((streamed.rms_db - reference.rms_db).abs() < 1e-6);
        // Peak is over the interleaved originals, so it tracks the
        // loudest single sample (left channel here).
        let peak = samples.iter().fold(0.0f32, |a, &b| a.max(b.abs()));
        assert!((streamed.true_peak - peak).abs() < 1e-9);
        assert_eq!(acc.frames(), 4800);
    }

    #[test]
    fn normalization_gain_clamps_to_12db_and_hits_target() {
        // Quiet program: desired +12.7 dB clamps to +12.
        let gain = normalization_gain_db(-26.7, -26.0, -14.0);
        assert!((gain - 12.0).abs() < 1e-9, "gain {gain}");
        // Exact in-range correction.
        let gain = normalization_gain_db(-20.0, -20.0, -14.0);
        assert!((gain - 6.0).abs() < 1e-9, "gain {gain}");
        // Loud program toward broadcast: desired −18 clamps to −12.
        let gain = normalization_gain_db(-5.0, -5.0, -23.0);
        assert!((gain + 12.0).abs() < 1e-9, "gain {gain}");
    }

    #[test]
    fn normalization_gain_respects_peak_ceiling() {
        // Quiet-ish RMS but a near-full-scale peak: loudness alone
        // wants +7.2 dB, the −1.5 dBFS ceiling allows only +0.44 dB.
        let peak_db = 20.0 * 0.8f64.log10();
        let gain = normalization_gain_db(-21.2, peak_db, -14.0);
        assert!((gain - (-1.5 - peak_db)).abs() < 1e-9, "gain {gain}");
        let landed_peak_db = peak_db + gain;
        assert!(landed_peak_db <= -1.5 + 1e-9, "peak {landed_peak_db}");
    }

    #[test]
    fn normalization_gain_silence_is_zero() {
        assert_eq!(normalization_gain_db(f64::NEG_INFINITY, f64::NEG_INFINITY, -14.0), 0.0);
        assert_eq!(normalization_gain_db(f64::NAN, -20.0, -14.0), 0.0);
    }

    #[test]
    fn test_analyze_loudness() {
        let samples = vec![0.5f32; 1000];
        let stats = analyze_loudness(&samples, 48000);
        assert!(!stats.rms_db.is_nan());
        assert!(!stats.peak_db.is_nan());
        assert!(!stats.lufs.is_nan());
    }
}
