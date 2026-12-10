//! Audio effects processing.
//!
//! Phase F.3: extended with an 8-band parametric EQ + high-pass + low-pass
//! filter chain. Implements biquad filters (RBJ Audio EQ Cookbook formulas)
//! for each band, cascaded in series.
//!
//! ## video: debt markers
//!
//! - 8-band cascade only, upgrade to 32-band if surgical repair is needed
//! - Single-precision f32, upgrade to f64 if numerical noise appears at low frequencies
//! - No oversampling, upgrade to 2x oversampling if high-frequency bands show aliasing at high Q
//! - No spectrum visualization, upgrade to real-time FFT display if user wants to see the curve

use serde::{Deserialize, Serialize};

/// Apply a simple low-pass filter to audio samples.
pub fn low_pass_filter(samples: &[f32], cutoff_ratio: f32) -> Vec<f32> {
    if samples.is_empty() {
        return Vec::new();
    }
    let rc = 1.0 / (2.0 * std::f32::consts::PI * cutoff_ratio);
    let dt = 1.0;
    let alpha = dt / (rc + dt);

    let mut output = Vec::with_capacity(samples.len());
    let mut prev = 0.0f32;
    for &s in samples {
        prev = prev + alpha * (s - prev);
        output.push(prev);
    }
    output
}

/// Apply a simple high-pass filter to audio samples.
pub fn high_pass_filter(samples: &[f32], cutoff_ratio: f32) -> Vec<f32> {
    if samples.is_empty() {
        return Vec::new();
    }
    let rc = 1.0 / (2.0 * std::f32::consts::PI * cutoff_ratio);
    let dt = 1.0;
    let alpha = rc / (rc + dt);

    let mut output = Vec::with_capacity(samples.len());
    let mut prev_in = 0.0f32;
    let mut prev_out = 0.0f32;
    for &s in samples {
        let y = alpha * (prev_out + s - prev_in);
        prev_in = s;
        prev_out = y;
        output.push(y);
    }
    output
}

/// Normalize audio samples to a target peak level.
pub fn normalize(samples: &[f32], target_peak: f32) -> Vec<f32> {
    let peak = samples.iter().fold(0.0f32, |a, &b| a.max(b.abs()));
    if peak < f32::EPSILON {
        return samples.to_vec();
    }
    let gain = target_peak / peak;
    samples.iter().map(|&s| s * gain).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_low_pass_filter() {
        let samples = vec![1.0f32, 0.0, 0.0, 0.0, 0.0];
        let result = low_pass_filter(&samples, 0.1);
        assert!(!result.is_empty());
        // Should gradually decrease from 1.0
        assert!(result[0] > 0.0);
    }

    #[test]
    fn test_high_pass_filter() {
        let samples = vec![1.0f32, 1.0, 1.0, 1.0, 1.0];
        let result = high_pass_filter(&samples, 0.1);
        assert!(!result.is_empty());
        // Constant input should produce near-zero output after initial transient
    }

    #[test]
    fn test_normalize() {
        let samples = vec![0.5f32, -0.5, 0.25];
        let result = normalize(&samples, 1.0);
        assert!((result[0] - 1.0).abs() < 1e-5);
        assert!((result[1] - (-1.0)).abs() < 1e-5);
    }

    #[test]
    fn test_normalize_silence() {
        let samples = vec![0.0f32; 100];
        let result = normalize(&samples, 1.0);
        assert!(result.iter().all(|&s| s == 0.0));
    }

    #[test]
    fn test_biquad_passthrough() {
        // A peaking filter with 0 dB gain should be ~identity
        let coeffs = BiquadCoeffs::peaking(1000.0, 44100.0, 0.0, 1.0);
        let mut state = BiquadState::default();
        let samples = vec![0.5f32, -0.3, 0.7, -0.1, 0.4];
        let result: Vec<f32> = samples.iter().map(|&x| coeffs.process(&mut state, x)).collect();
        for (orig, filtered) in samples.iter().zip(result.iter()) {
            assert!((orig - filtered).abs() < 1e-3, "expected passthrough, got {} vs {}", orig, filtered);
        }
    }

    #[test]
    fn test_biquad_highpass_dc() {
        // High-pass at 80 Hz should heavily attenuate DC (0 Hz)
        let coeffs = BiquadCoeffs::high_pass(80.0, 44100.0, 0.707);
        let mut state = BiquadState::default();
        // 100 samples of constant 0.5 (DC)
        let samples = vec![0.5f32; 100];
        let result: Vec<f32> = samples.iter().map(|&x| coeffs.process(&mut state, x)).collect();
        // After 100 samples the high-pass should have attenuated most of the DC
        let final_val = result.last().unwrap();
        assert!(final_val.abs() < 0.1, "expected DC attenuation, got {}", final_val);
    }

    #[test]
    fn test_eq_chain_passthrough() {
        // The passband retains a 1 kHz tone after the filters settle.
        let settings = EqSettings {
            enabled: true,
            high_pass_hz: 20.0,
            low_pass_hz: 20000.0,
            bands: vec![
                EqBand { frequency: 60.0, gain_db: 0.0, q: 1.0, enabled: false },
                EqBand { frequency: 120.0, gain_db: 0.0, q: 1.0, enabled: false },
                EqBand { frequency: 250.0, gain_db: 0.0, q: 1.0, enabled: false },
                EqBand { frequency: 500.0, gain_db: 0.0, q: 1.0, enabled: false },
                EqBand { frequency: 1000.0, gain_db: 0.0, q: 1.0, enabled: false },
                EqBand { frequency: 2500.0, gain_db: 0.0, q: 1.0, enabled: false },
                EqBand { frequency: 5000.0, gain_db: 0.0, q: 1.0, enabled: false },
                EqBand { frequency: 10000.0, gain_db: 0.0, q: 1.0, enabled: false },
            ],
            compressor: CompressorSettings::default(),
        };
        let samples: Vec<f32> = (0..4410)
            .map(|i| 0.5 * (std::f32::consts::TAU * 1000.0 * i as f32 / 44100.0).sin())
            .collect();
        let result = apply_eq_chain(&samples, 44100, &settings);
        assert_eq!(result.len(), samples.len());
        let energy = |samples: &[f32]| samples[2205..].iter().map(|x| x * x).sum::<f32>();
        let gain = (energy(&result) / energy(&samples)).sqrt();
        assert!((gain - 1.0).abs() < 0.01, "unexpected passband gain: {gain}");
    }

    fn loud_tone(amplitude: f32, samples: usize) -> Vec<f32> {
        (0..samples)
            .map(|i| amplitude * (std::f32::consts::TAU * 440.0 * i as f32 / 44100.0).sin())
            .collect()
    }

    #[test]
    fn test_compressor_disabled_is_noop() {
        let mut samples = loud_tone(0.8, 4410);
        let before = samples.clone();
        let reduction =
            apply_compressor(&mut samples, 44100, &CompressorSettings::default());
        assert_eq!(reduction, 0.0);
        assert_eq!(samples, before);
    }

    #[test]
    fn test_compressor_reduces_loud_signal_above_threshold() {
        let settings = CompressorSettings {
            enabled: true,
            threshold_db: -20.0,
            ratio: 4.0,
            attack_ms: 1.0,
            release_ms: 50.0,
            makeup_gain_db: 0.0,
        };
        let mut samples = loud_tone(0.8, 44100); // ≈ -1.9 dBFS
        let peak = |s: &[f32]| {
            s[4410..].iter().fold(0.0f32, |a, b| a.max(b.abs()))
        };
        let peak_before = peak(&samples);
        let reduction = apply_compressor(&mut samples, 44100, &settings);
        let peak_after = peak(&samples);

        // ~18 dB over threshold at 4:1 → ~13.5 dB reduction.
        assert!(reduction > 10.0, "expected real reduction, got {reduction}");
        assert!(peak_after < peak_before * 0.5, "peak should drop: {peak_before} → {peak_after}");
        assert!(samples.iter().all(|s| s.abs() <= 1.0), "output must stay bounded");
    }

    #[test]
    fn test_compressor_leaves_quiet_signal_untouched() {
        let settings = CompressorSettings {
            enabled: true,
            threshold_db: -20.0,
            ratio: 4.0,
            attack_ms: 1.0,
            release_ms: 50.0,
            makeup_gain_db: 0.0,
        };
        let mut samples = loud_tone(0.01, 4410); // ≈ -40 dBFS
        let reduction = apply_compressor(&mut samples, 44100, &settings);
        assert_eq!(reduction, 0.0);
    }

    #[test]
    fn test_compressor_makeup_gain_raises_output() {
        let base = CompressorSettings {
            enabled: true,
            threshold_db: -20.0,
            ratio: 4.0,
            attack_ms: 1.0,
            release_ms: 50.0,
            makeup_gain_db: 0.0,
        };
        let makeup = CompressorSettings {
            makeup_gain_db: 6.0,
            ..base.clone()
        };
        let mut dry = loud_tone(0.8, 4410);
        let mut lifted = dry.clone();
        apply_compressor(&mut dry, 44100, &base);
        apply_compressor(&mut lifted, 44100, &makeup);
        let peak = |s: &[f32]| s.iter().fold(0.0f32, |a, b| a.max(b.abs()));
        assert!(peak(&lifted) > peak(&dry));
    }

    #[test]
    fn test_static_gain_reduction_curve() {
        let settings = CompressorSettings {
            enabled: true,
            threshold_db: -20.0,
            ratio: 4.0,
            ..CompressorSettings::default()
        };
        assert_eq!(settings.gain_reduction_db(-30.0), 0.0);
        // 20 dB over threshold at 4:1 → 15 dB reduction.
        assert!((settings.gain_reduction_db(0.0) - 15.0).abs() < 0.01);
    }

    #[test]
    fn test_interleaved_eq_reports_compressor_reduction() {
        let settings = EqSettings {
            enabled: true,
            high_pass_hz: 20.0,
            low_pass_hz: 20000.0,
            bands: vec![],
            compressor: CompressorSettings {
                enabled: true,
                threshold_db: -20.0,
                ratio: 4.0,
                attack_ms: 1.0,
                release_ms: 50.0,
                makeup_gain_db: 0.0,
            },
        };
        let mut samples = loud_tone(0.8, 4410);
        let reduction =
            apply_interleaved_eq_measured(&mut samples, 1, 44100, &settings);
        assert!(
            reduction > 5.0,
            "expected measured compressor reduction, got {reduction}"
        );
    }

    #[test]
    fn test_interleaved_eq_without_compressor_reports_zero() {
        let settings = EqSettings {
            enabled: true,
            high_pass_hz: 20.0,
            low_pass_hz: 20000.0,
            bands: vec![],
            compressor: CompressorSettings::default(),
        };
        let mut samples = loud_tone(0.8, 4410);
        assert_eq!(
            apply_interleaved_eq_measured(&mut samples, 1, 44100, &settings),
            0.0
        );
    }
}

// ─── Phase F.3: 8-band parametric EQ (RBJ biquad cascade) ──────────────

/// Biquad filter state (Direct Form I — kept here for simplicity; DF-II
/// transposed would be more numerically stable at low frequencies, but
/// for an 8-band EQ at 44.1/48 kHz the difference is inaudible).
///
/// video: Direct Form I, upgrade to DF-II transposed if numerical noise appears at low frequencies
#[derive(Debug, Clone, Copy, Default)]
pub struct BiquadState {
    pub x1: f32, // previous input sample
    pub x2: f32, // input sample before that
    pub y1: f32, // previous output sample
    pub y2: f32, // output sample before that
}

/// Biquad filter coefficients (normalized: a0 = 1).
#[derive(Debug, Clone, Copy)]
pub struct BiquadCoeffs {
    pub b0: f32,
    pub b1: f32,
    pub b2: f32,
    pub a1: f32,
    pub a2: f32,
}

impl BiquadCoeffs {
    /// Peaking EQ filter (boost or cut at center frequency).
    /// gain_db > 0 = boost, gain_db < 0 = cut.
    /// RBJ Audio EQ Cookbook formulas.
    pub fn peaking(freq_hz: f32, sample_rate: f32, gain_db: f32, q: f32) -> Self {
        let a = 10.0f32.powf(gain_db / 40.0);
        let w0 = 2.0 * std::f32::consts::PI * freq_hz / sample_rate;
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * q);

        let b0 = 1.0 + alpha * a;
        let b1 = -2.0 * cos_w0;
        let b2 = 1.0 - alpha * a;
        let a0 = 1.0 + alpha / a;
        let a1 = -2.0 * cos_w0;
        let a2 = 1.0 - alpha / a;

        Self {
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0,
        }
    }

    /// High-pass filter (Butterworth default: Q = 0.707).
    pub fn high_pass(freq_hz: f32, sample_rate: f32, q: f32) -> Self {
        let w0 = 2.0 * std::f32::consts::PI * freq_hz / sample_rate;
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * q);

        let b0 = (1.0 + cos_w0) / 2.0;
        let b1 = -(1.0 + cos_w0);
        let b2 = (1.0 + cos_w0) / 2.0;
        let a0 = 1.0 + alpha;
        let a1 = -2.0 * cos_w0;
        let a2 = 1.0 - alpha;

        Self {
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0,
        }
    }

    /// Low-pass filter (Butterworth default: Q = 0.707).
    pub fn low_pass(freq_hz: f32, sample_rate: f32, q: f32) -> Self {
        let w0 = 2.0 * std::f32::consts::PI * freq_hz / sample_rate;
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * q);

        let b0 = (1.0 - cos_w0) / 2.0;
        let b1 = 1.0 - cos_w0;
        let b2 = (1.0 - cos_w0) / 2.0;
        let a0 = 1.0 + alpha;
        let a1 = -2.0 * cos_w0;
        let a2 = 1.0 - alpha;

        Self {
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0,
        }
    }

    /// Process one sample through the biquad (Direct Form I).
    #[inline]
    pub fn process(&self, state: &mut BiquadState, x: f32) -> f32 {
        let y = self.b0 * x + self.b1 * state.x1 + self.b2 * state.x2
            - self.a1 * state.y1 - self.a2 * state.y2;
        state.x2 = state.x1;
        state.x1 = x;
        state.y2 = state.y1;
        state.y1 = y;
        y
    }
}

/// One EQ band's parameters (mirrors Flutter EqBand).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EqBand {
    pub frequency: f32,
    pub gain_db: f32,
    pub q: f32,
    pub enabled: bool,
}

/// Full EQ settings (mirrors Flutter EqSettings).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EqSettings {
    pub enabled: bool,
    pub high_pass_hz: f32,
    pub low_pass_hz: f32,
    pub bands: Vec<EqBand>,
    /// Optional dynamics stage processed after the EQ chain. Older project
    /// files deserialize as the disabled default.
    #[serde(default)]
    pub compressor: CompressorSettings,
}

/// Feed-forward peak compressor parameters.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CompressorSettings {
    pub enabled: bool,
    pub threshold_db: f32,
    pub ratio: f32,
    pub attack_ms: f32,
    pub release_ms: f32,
    pub makeup_gain_db: f32,
}

impl Default for CompressorSettings {
    fn default() -> Self {
        Self {
            enabled: false,
            threshold_db: -20.0,
            ratio: 4.0,
            attack_ms: 10.0,
            release_ms: 100.0,
            makeup_gain_db: 0.0,
        }
    }
}

impl CompressorSettings {
    /// Static gain reduction (dB, positive) for an input level.
    pub fn gain_reduction_db(&self, input_db: f32) -> f32 {
        if !self.enabled {
            return 0.0;
        }
        let ratio = self.ratio.max(1.0);
        let over = input_db - self.threshold_db;
        if over <= 0.0 {
            0.0
        } else {
            over * (1.0 - 1.0 / ratio)
        }
    }
}

/// Apply a peak compressor in place. Returns the maximum gain reduction in dB
/// observed, which the UI can display as a real measurement.
pub fn apply_compressor(
    samples: &mut [f32],
    sample_rate: u32,
    settings: &CompressorSettings,
) -> f32 {
    if !settings.enabled || samples.is_empty() || sample_rate == 0 {
        return 0.0;
    }
    let rate = sample_rate as f32;
    let attack = (-1.0 / (0.001 * settings.attack_ms.max(0.1) * rate)).exp();
    let release = (-1.0 / (0.001 * settings.release_ms.max(1.0) * rate)).exp();
    let ratio = settings.ratio.max(1.0);
    let mut envelope = 0.0f32;
    let mut max_reduction = 0.0f32;
    for sample in samples.iter_mut() {
        let level = sample.abs();
        let coeff = if level > envelope { attack } else { release };
        envelope = coeff * envelope + (1.0 - coeff) * level;
        let env_db = 20.0 * envelope.max(1e-6).log10();
        let over = env_db - settings.threshold_db;
        let reduction = if over > 0.0 { over * (1.0 - 1.0 / ratio) } else { 0.0 };
        max_reduction = max_reduction.max(reduction);
        let gain_db = -reduction + settings.makeup_gain_db;
        let gain = 10.0f32.powf(gain_db / 20.0);
        *sample = (*sample * gain).clamp(-1.0, 1.0);
    }
    max_reduction
}

/// Apply the full EQ chain (HPF → 8 peaking bands → LPF) to a sample buffer.
/// Returns a new buffer; the input is not modified.
///
/// video: 8-band cascade only, upgrade to 32-band if surgical repair is needed
pub fn apply_eq_chain(samples: &[f32], sample_rate: u32, settings: &EqSettings) -> Vec<f32> {
    let mut output = samples.to_vec();
    apply_interleaved_eq(&mut output, 1, sample_rate, settings);
    output
}

/// Apply the EQ in place, with separate filter history for each PCM channel.
pub fn apply_interleaved_eq(samples: &mut [f32], channels: usize, sample_rate: u32, settings: &EqSettings) {
    let _ = apply_interleaved_eq_measured(samples, channels, sample_rate, settings);
}

/// Apply the EQ in place and return the dynamics stage's measured maximum
/// gain reduction in dB (0.0 when the compressor is bypassed or disabled).
pub fn apply_interleaved_eq_measured(
    samples: &mut [f32],
    channels: usize,
    sample_rate: u32,
    settings: &EqSettings,
) -> f32 {
    if !settings.enabled || samples.is_empty() || channels == 0 || sample_rate == 0 {
        return 0.0;
    }

    let mut cascade = vec![BiquadCoeffs::high_pass(settings.high_pass_hz, sample_rate as f32, 0.707)];

    // 2. Each enabled peaking band
    for band in &settings.bands {
        if band.enabled && band.gain_db.abs() > 0.001 {
            cascade.push(BiquadCoeffs::peaking(band.frequency, sample_rate as f32, band.gain_db, band.q));
        }
    }

    // 3. Low-pass filter (only if below Nyquist/2)
    let nyquist = sample_rate as f32 / 2.0;
    if settings.low_pass_hz < nyquist * 0.95 {
        cascade.push(BiquadCoeffs::low_pass(settings.low_pass_hz, sample_rate as f32, 0.707));
    }

    let mut states = vec![BiquadState::default(); channels.min(samples.len())];
    for coeffs in cascade {
        states.fill(BiquadState::default());
        for frame in samples.chunks_mut(channels) {
            for (sample, state) in frame.iter_mut().zip(&mut states) {
                *sample = coeffs.process(state, *sample);
            }
        }
    }

    // Dynamics stage runs on the filtered signal.
    let mut gain_reduction = 0.0;
    if settings.compressor.enabled {
        gain_reduction = apply_compressor(samples, sample_rate, &settings.compressor);
    }
    gain_reduction
}
