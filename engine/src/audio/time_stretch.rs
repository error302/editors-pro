//! Pitch-preserving time-stretch (WSOLA) and tape-style resampling.
//!
//! Slow-motion (and speed-up) audio has two honest options:
//!
//! * **Tape** ([`tape_resample_pcm`]): play the source samples faster or
//!   slower. Duration changes at the *sample* level, so pitch shifts by
//!   exactly the speed ratio (0.5x sounds an octave down). This is what
//!   playing a recording at the wrong RPM does, and it is the correct
//!   choice for music where pitch shift is part of the effect.
//! * **Pitch-locked** ([`time_stretch_pcm`]): WSOLA (waveform-similarity
//!   overlap-add). Grains of ~23 ms are re-spaced in time, each grain
//!   searched to a fraction of a pitch period to align with the tail it
//!   overlaps, so duration changes while pitch and formants stay put.
//!   Speech remains intelligible at 0.5x–1.5x; artefacts (a slight
//!   "doubling"/phasiness on complex polyphonic material) grow at
//!   extreme ratios. It is a small, dependency-free implementation —
//!   not a phase vocoder, and it does not attempt transient preservation
//!   beyond what the similarity search gives for free.
//!
//! Both operate on interleaved f32 PCM (`channels` interleaved) and are
//! channel-count agnostic (mono and stereo are both exercised by tests);
//! the similarity search runs on a mono mixdown so all channels of a
//! grain always move together and stereo image is preserved.

use crate::audio::decoder::DecodedAudio;

/// Hann window of `n` points, endpoints inclusive-ish (0 at both ends).
fn hann(n: usize) -> Vec<f32> {
    if n == 0 {
        return Vec::new();
    }
    if n == 1 {
        return vec![1.0];
    }
    (0..n)
        .map(|i| {
            let phase = std::f32::consts::TAU * i as f32 / (n - 1) as f32;
            0.5 - 0.5 * phase.cos()
        })
        .collect()
}

/// WSOLA time-stretch by `ratio` = output duration / input duration.
///
/// `ratio > 1.0` slows down (0.5x playback ⇒ ratio 2.0), `ratio < 1.0`
/// speeds up. A ratio of exactly 1.0 — and any invalid ratio — returns
/// the input bit-identical. The output frame count is
/// `round(input_frames * ratio)` (truncated/padded at the very tail if
/// the last grain lands short, which affects at most one synthesis hop).
pub fn time_stretch_pcm(samples: &[f32], channels: u32, ratio: f64) -> Vec<f32> {
    if channels == 0 || !ratio.is_finite() || ratio <= 0.0 || (ratio - 1.0).abs() < f64::EPSILON {
        return samples.to_vec();
    }
    let ch = channels as usize;
    if samples.len() % ch != 0 || samples.is_empty() {
        return samples.to_vec();
    }
    let in_frames = samples.len() / ch;
    let target_frames = ((in_frames as f64 * ratio).round() as usize).max(1);

    // Degenerate inputs shorter than one grain cannot be WSOLA'd; fall
    // back to a plain linear resample so duration is still honoured.
    const MIN_WSOLA_FRAMES: usize = 256;
    if in_frames < MIN_WSOLA_FRAMES {
        return tape_resample_pcm(samples, channels, 1.0 / ratio, target_frames);
    }

    let window = 1024usize.min(in_frames);
    let synth_hop = (window / 4).max(1);
    let search_tol = (window / 2) as i64;
    let ana_hop = synth_hop as f64 / ratio;
    let win = hann(window);
    let overlap = window - synth_hop;

    // Mono mixdown for the similarity search (grains move together),
    // plus a prefix-sum of squares so candidate energies are O(1).
    let mut mono = vec![0.0f32; in_frames];
    let mut mono_sq_prefix = vec![0.0f32; in_frames + 1];
    for (frame, chunk) in samples.chunks_exact(ch).enumerate() {
        let m = chunk.iter().sum::<f32>() / ch as f32;
        mono[frame] = m;
        mono_sq_prefix[frame + 1] = mono_sq_prefix[frame] + m * m;
    }

    let mut out = vec![0.0f32; target_frames * ch];
    let mut weights = vec![0.0f32; target_frames];

    let mut out_pos = 0usize; // synthesis position (frames)
    let mut in_pos = 0.0f64; // ideal analysis position (frames)
    while out_pos < target_frames {
        let ideal = in_pos.round() as i64;
        // Candidate start: ideal position, nudged by search to maximise
        // similarity with what's already in `out` at this grain.
        let mut best = ideal.clamp(0, (in_frames - window) as i64);
        if out_pos > 0 && overlap > 0 {
            // Reference = current output tail over the overlap region,
            // normalised by the accumulated weights (the signal the new
            // grain must continue seamlessly).
            let cmp_len = overlap
                .min(window / 2)
                .min(in_frames - best as usize)
                .min(target_frames - out_pos);
            if cmp_len > 0 {
                // Reference once per grain: mono mixdown of the
                // weight-normalised overlap tail.
                let reference: Vec<f32> = (0..cmp_len)
                    .map(|i| {
                        let w = weights[out_pos + i];
                        if w > 1e-4 {
                            (0..ch).map(|c| out[(out_pos + i) * ch + c] / w).sum::<f32>() / ch as f32
                        } else {
                            0.0
                        }
                    })
                    .collect();
                let lo = (ideal - search_tol).max(0);
                let hi = (ideal + search_tol).min((in_frames - window) as i64);
                let mut best_score = f32::NEG_INFINITY;
                let mut cand = lo;
                while cand <= hi {
                    let cstart = cand as usize;
                    // dot(ref, candidate) / sqrt(candidate energy)
                    let mut dot = 0.0f32;
                    for i in 0..cmp_len {
                        dot += reference[i] * mono[cstart + i];
                    }
                    let energy = mono_sq_prefix[cstart + cmp_len] - mono_sq_prefix[cstart];
                    let score = dot / (energy.sqrt() + 1e-6);
                    if score > best_score {
                        best_score = score;
                        best = cand;
                    }
                    cand += 1;
                }
            }
        }
        let start = best as usize;
        let copy_frames = window.min(target_frames - out_pos);
        for i in 0..copy_frames {
            let w = win[i];
            if w == 0.0 {
                continue;
            }
            for c in 0..ch {
                out[(out_pos + i) * ch + c] += samples[(start + i) * ch + c] * w;
            }
            weights[out_pos + i] += w;
        }
        out_pos += synth_hop;
        in_pos += ana_hop;
        if in_pos >= (in_frames - window) as f64 && out_pos >= target_frames {
            break;
        }
    }

    for (i, w) in weights.iter().enumerate() {
        if *w > 1e-4 {
            for c in 0..ch {
                out[i * ch + c] /= *w;
            }
        } else {
            for c in 0..ch {
                out[i * ch + c] = 0.0;
            }
        }
    }
    out
}

/// Tape-style resample: emit `target_frames` frames, advancing
/// `frames_per_output` source frames per output frame (1.0 = identity,
/// 0.5 = half-rate playback / octave down, 2.0 = double rate / octave
/// up). Linear interpolation per channel; positions past the last
/// source frame emit silence. A `frames_per_output` of exactly 1.0
/// with `target_frames` equal to the input frame count returns the
/// input bit-identical.
pub fn tape_resample_pcm(
    samples: &[f32],
    channels: u32,
    frames_per_output: f64,
    target_frames: usize,
) -> Vec<f32> {
    if channels == 0 || !frames_per_output.is_finite() || frames_per_output <= 0.0 {
        return samples.to_vec();
    }
    let ch = channels as usize;
    if samples.len() % ch != 0 {
        return samples.to_vec();
    }
    let in_frames = samples.len() / ch;
    if in_frames == target_frames && (frames_per_output - 1.0).abs() < f64::EPSILON {
        return samples.to_vec();
    }
    let mut out = vec![0.0f32; target_frames * ch];
    if in_frames == 0 || target_frames == 0 {
        return out;
    }
    for (o, chunk) in out.chunks_exact_mut(ch).enumerate() {
        let pos = o as f64 * frames_per_output;
        if pos >= (in_frames - 1) as f64 {
            if pos <= (in_frames - 1) as f64 {
                let last = (in_frames - 1) * ch;
                chunk.copy_from_slice(&samples[last..last + ch]);
            }
            continue; // past the end: silence
        }
        let base = pos.floor() as usize;
        let frac = (pos - base as f64) as f32;
        for c in 0..ch {
            let a = samples[base * ch + c];
            let b = samples[(base + 1) * ch + c];
            chunk[c] = a + (b - a) * frac;
        }
    }
    out
}

impl DecodedAudio {
    /// Pitch-preserving WSOLA stretch; see [`time_stretch_pcm`].
    /// Sample rate and channels are unchanged; duration follows the
    /// stretched frame count.
    pub fn time_stretched(&self, ratio: f64) -> Self {
        if self.channels == 0 || self.samples.is_empty() {
            return Self::empty(self.sample_rate, self.channels);
        }
        let samples = time_stretch_pcm(&self.samples, self.channels, ratio);
        let duration_ms = if self.sample_rate > 0 {
            ((samples.len() / self.channels as usize) as u64 * 1000)
                / u64::from(self.sample_rate)
        } else {
            0
        };
        Self {
            samples,
            sample_rate: self.sample_rate,
            channels: self.channels,
            duration_ms,
        }
    }

    /// Tape-style resample to an exact frame count at
    /// `frames_per_output` source frames per output frame;
    /// see [`tape_resample_pcm`].
    pub fn tape_resampled(&self, frames_per_output: f64, target_frames: usize) -> Self {
        if self.channels == 0 {
            return Self::empty(self.sample_rate, self.channels);
        }
        let samples = tape_resample_pcm(&self.samples, self.channels, frames_per_output, target_frames);
        let duration_ms = if self.sample_rate > 0 {
            ((samples.len() / self.channels as usize) as u64 * 1000)
                / u64::from(self.sample_rate)
        } else {
            0
        };
        Self {
            samples,
            sample_rate: self.sample_rate,
            channels: self.channels,
            duration_ms,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(freq: f64, rate: u32, frames: usize, channels: u32, phase: f64) -> Vec<f32> {
        let mut out = Vec::with_capacity(frames * channels as usize);
        for i in 0..frames {
            let v = (std::f64::consts::TAU * freq * i as f64 / rate as f64 + phase).sin() as f32 * 0.5;
            for _ in 0..channels {
                out.push(v);
            }
        }
        out
    }

    /// Zero-crossings per second on one channel (middle 60% only, so
    /// edge fades from the Hann OLA cannot skew the estimate).
    fn zcr_per_sec(samples: &[f32], channels: u32, channel: u32, rate: u32) -> f64 {
        let ch = channels as usize;
        let frames = samples.len() / ch;
        let lo = frames / 5;
        let hi = frames - frames / 5;
        let mut crossings = 0usize;
        for i in (lo + 1)..hi {
            let a = samples[i * ch + channel as usize];
            let b = samples[(i - 1) * ch + channel as usize];
            if (a < 0.0 && b >= 0.0) || (a >= 0.0 && b < 0.0) {
                crossings += 1;
            }
        }
        crossings as f64 / ((hi - lo) as f64 / rate as f64)
    }

    #[test]
    fn ratio_one_is_bit_identical() {
        let input = sine(220.0, 48000, 48000, 2, 0.0);
        assert_eq!(time_stretch_pcm(&input, 2, 1.0), input);
        // Invalid ratios are also identity (callers validate speed).
        assert_eq!(time_stretch_pcm(&input, 2, f64::NAN), input);
        assert_eq!(time_stretch_pcm(&input, 2, 0.0), input);
        assert_eq!(tape_resample_pcm(&input, 2, 1.0, 48000), input);
    }

    #[test]
    fn stretch_preserves_pitch_while_tape_shifts_it() {
        let rate = 48000u32;
        let input = sine(220.0, rate, 48000, 2, 0.0);
        let base = zcr_per_sec(&input, 2, 0, rate); // ~440 crossings/s

        for (speed, ratio) in [(0.5f64, 2.0f64), (0.75, 1.0 / 0.75), (1.5, 1.0 / 1.5)] {
            let stretched = time_stretch_pcm(&input, 2, ratio);
            let frames = stretched.len() / 2;
            let expected = (48000.0 * ratio) as usize;
            assert!(
                (frames as i64 - expected as i64).abs() <= 256,
                "speed {speed}: stretched frames {frames}, expected ~{expected}"
            );
            let locked = zcr_per_sec(&stretched, 2, 0, rate) / base;
            assert!(
                (0.85..=1.15).contains(&locked),
                "speed {speed}: pitch-locked ZCR ratio {locked:.3} (want ~1.0)"
            );
            let taped = tape_resample_pcm(&input, 2, speed, frames);
            let tape_ratio = zcr_per_sec(&taped, 2, 0, rate) / base;
            assert!(
                (tape_ratio - speed).abs() < 0.08,
                "speed {speed}: tape ZCR ratio {tape_ratio:.3} (want ~{speed})"
            );
            assert!(stretched.iter().all(|s| s.is_finite()));
        }
    }

    #[test]
    fn stretch_preserves_distinct_stereo_channels_and_mono() {
        let rate = 48000u32;
        // L = 220 Hz, R = 440 Hz.
        let mut stereo = Vec::with_capacity(48000 * 2);
        for i in 0..48000 {
            let t = i as f64 / rate as f64;
            stereo.push((std::f64::consts::TAU * 220.0 * t).sin() as f32 * 0.5);
            stereo.push((std::f64::consts::TAU * 440.0 * t).sin() as f32 * 0.5);
        }
        let out = time_stretch_pcm(&stereo, 2, 2.0);
        let l = zcr_per_sec(&out, 2, 0, rate);
        let r = zcr_per_sec(&out, 2, 1, rate);
        assert!((l / 440.0 - 1.0).abs() < 0.15, "left ZCR/s {l}");
        assert!((r / 880.0 - 1.0).abs() < 0.15, "right ZCR/s {r}");

        let mono_in = sine(330.0, rate, 48000, 1, 0.0);
        let mono_out = time_stretch_pcm(&mono_in, 1, 0.5);
        assert!((mono_out.len() as i64 - 24000).abs() <= 256);
        let mz = zcr_per_sec(&mono_out, 1, 0, rate);
        assert!((mz / 660.0 - 1.0).abs() < 0.15, "mono ZCR/s {mz}");
    }

    #[test]
    fn silence_stays_silent_and_no_clicks_at_grain_joins() {
        let silent = vec![0.0f32; 48000 * 2];
        let out = time_stretch_pcm(&silent, 2, 2.0);
        assert!(out.iter().all(|s| *s == 0.0), "silence must stay exactly silent");

        // A smooth sine stretched must not develop discontinuities
        // larger than the source's own per-sample step (scaled a bit).
        let input = sine(220.0, 48000, 48000, 2, 0.0);
        let max_step_in = input.windows(2).map(|w| (w[1] - w[0]).abs()).fold(0.0f32, f32::max);
        let stretched = time_stretch_pcm(&input, 2, 2.0);
        let max_step_out = stretched.windows(2).map(|w| (w[1] - w[0]).abs()).fold(0.0f32, f32::max);
        assert!(
            max_step_out < max_step_in * 3.0 + 0.02,
            "stretch click: step {max_step_out:.4} vs source {max_step_in:.4}"
        );
        // Amplitude is preserved (weight-normalised OLA).
        let peak_in = input.iter().map(|s| s.abs()).fold(0.0f32, f32::max);
        let peak_out = stretched.iter().map(|s| s.abs()).fold(0.0f32, f32::max);
        assert!((peak_out / peak_in - 1.0).abs() < 0.2, "peaks {peak_in} -> {peak_out}");
    }

    #[test]
    fn short_and_empty_inputs_keep_the_duration_contract() {
        assert!(time_stretch_pcm(&[], 2, 2.0).is_empty());
        let tiny = sine(220.0, 48000, 100, 2, 0.0);
        let out = time_stretch_pcm(&tiny, 2, 2.0);
        assert_eq!(out.len() / 2, 200);
        // DecodedAudio wrapper keeps rate/channels and sets duration.
        let audio = DecodedAudio {
            samples: sine(220.0, 48000, 48000, 2, 0.0),
            sample_rate: 48000,
            channels: 2,
            duration_ms: 1000,
        };
        let slow = audio.time_stretched(2.0);
        assert_eq!(slow.sample_rate, 48000);
        assert_eq!(slow.channels, 2);
        assert!((slow.duration_ms as i64 - 2000).abs() <= 6, "duration {}", slow.duration_ms);
    }
}
