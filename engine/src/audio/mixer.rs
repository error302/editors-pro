//! Audio mixer - Combines multiple audio tracks with volume control
//!
//! Mixes audio from multiple tracks, applying volume, fade in/out,
//! and ducking effects to produce a final audio output.
//! Supports resampling to a common sample rate for mixing.

use serde::{Deserialize, Serialize};

fn sample_index(time_ms: u64, sample_rate: u32, channels: u32) -> usize {
    let frames = u128::from(time_ms) * u128::from(sample_rate) / 1000;
    usize::try_from(frames * u128::from(channels)).unwrap_or(usize::MAX)
}

/// Audio sample data in interleaved f32 format
#[derive(Debug, Clone)]
pub struct AudioBuffer {
    pub samples: Vec<f32>,
    pub sample_rate: u32,
    pub channels: u32,
    pub start_ms: u64,
    pub duration_ms: u64,
}

impl AudioBuffer {
    pub fn new(sample_rate: u32, channels: u32, duration_ms: u64) -> Self {
        let sample_count = sample_index(duration_ms, sample_rate, channels);
        Self {
            samples: vec![0.0; sample_count],
            sample_rate,
            channels,
            start_ms: 0,
            duration_ms,
        }
    }

    pub fn sample_count(&self) -> usize {
        self.samples.len() / self.channels as usize
    }

    pub fn duration_ms(&self) -> u64 {
        self.duration_ms
    }

    /// Get samples at a specific time offset
    ///
    /// Returns a slice of interleaved samples for the given time range.
    pub fn samples_at_time(&self, time_ms: u64, duration_ms: u64) -> &[f32] {
        self.samples_between(time_ms, time_ms.saturating_add(duration_ms))
    }

    fn samples_between(&self, start_ms: u64, end_ms: u64) -> &[f32] {
        let channels = self.channels as usize;
        if channels == 0 || end_ms <= start_ms {
            return &[];
        }
        let length = self.samples.len() / channels * channels;
        let start = sample_index(start_ms, self.sample_rate, self.channels).min(length);
        let end = sample_index(end_ms, self.sample_rate, self.channels).min(length);
        &self.samples[start..end]
    }

    /// Calculate the peak amplitude of the buffer
    pub fn peak_amplitude(&self) -> f32 {
        self.samples.iter().map(|s| s.abs()).fold(0.0f32, f32::max)
    }

    /// Calculate the RMS (root mean square) energy of the buffer
    pub fn rms_energy(&self) -> f32 {
        if self.samples.is_empty() {
            return 0.0;
        }
        (self.samples.iter().map(|s| s * s).sum::<f32>() / self.samples.len() as f32).sqrt()
    }

    /// Get a segment of the audio between start_ms and end_ms
    ///
    /// Returns a new AudioBuffer containing only the samples
    /// in the specified time range.
    pub fn segment(&self, start_ms: u64, end_ms: u64) -> AudioBuffer {
        if self.samples.is_empty() || self.sample_rate == 0 {
            return AudioBuffer::new(self.sample_rate, self.channels, 0);
        }

        let samples = self.samples_between(start_ms, end_ms);
        let segment_duration = if !samples.is_empty() {
            (samples.len() as f64 * 1000.0 / (self.sample_rate as f64 * self.channels as f64))
                as u64
        } else {
            0
        };

        AudioBuffer {
            samples: samples.to_vec(),
            sample_rate: self.sample_rate,
            channels: self.channels,
            start_ms: self.start_ms + start_ms,
            duration_ms: segment_duration,
        }
    }

    /// 30ms linear fades at true clip boundaries, so abutting segments
    /// meet at silence instead of clicking. Only the requested edges
    /// are faded — callers pass `fade_in`/`fade_out` for segment edges
    /// that coincide with clip start/end (never for mix-window edges,
    /// which would pulse every chunk).
    pub fn apply_cut_edge_fades(&mut self, fade_in: bool, fade_out: bool) {
        if self.channels == 0 || self.samples.is_empty() || self.sample_rate == 0 {
            return;
        }
        let channels = self.channels as usize;
        let frames = self.samples.len() / channels;
        if frames == 0 {
            return;
        }
        let fade_frames =
            ((self.sample_rate as f64 * 0.030).round() as usize).min(frames);
        if fade_frames == 0 {
            return;
        }
        if fade_in {
            for i in 0..fade_frames {
                let gain = i as f32 / fade_frames as f32;
                for c in 0..channels {
                    self.samples[i * channels + c] *= gain;
                }
            }
        }
        if fade_out {
            for i in 0..fade_frames {
                let idx = frames - fade_frames + i;
                let gain = (fade_frames - 1 - i) as f32 / fade_frames as f32;
                for c in 0..channels {
                    self.samples[idx * channels + c] *= gain;
                }
            }
        }
    }
}

impl From<crate::audio::decoder::DecodedAudio> for AudioBuffer {
    /// Convert DecodedAudio from the FFmpeg decoder into an AudioBuffer
    /// for use in the mixer and audio pipeline.
    fn from(audio: crate::audio::decoder::DecodedAudio) -> Self {
        AudioBuffer {
            samples: audio.samples,
            sample_rate: audio.sample_rate,
            channels: audio.channels,
            start_ms: 0,
            duration_ms: audio.duration_ms,
        }
    }
}

/// Volume envelope for fade in/out effects
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct VolumeEnvelope {
    pub volume: f32,
    pub fade_in_ms: u64,
    pub fade_out_ms: u64,
}

impl Default for VolumeEnvelope {
    fn default() -> Self {
        Self {
            volume: 1.0,
            fade_in_ms: 0,
            fade_out_ms: 0,
        }
    }
}

/// Represents a track's audio contribution for mixing
#[derive(Debug, Clone)]
pub struct TrackAudioSource {
    /// The audio buffer for this track
    pub buffer: AudioBuffer,
    /// Volume level for this track (0.0 to 2.0, 1.0 = normal)
    pub volume: f32,
    /// Offset in milliseconds from the timeline start
    pub offset_ms: u64,
    /// Volume envelope for fade effects
    pub envelope: VolumeEnvelope,
    /// Whether this track is muted
    pub muted: bool,
    /// Phase F.4: Pan (-1.0 = full left, 0.0 = center, +1.0 = full right).
    /// Applied after volume + envelope, before mixing into the output.
    /// For mono buffers, this attenuates the opposite channel.
    /// For stereo buffers, this crossfades between channels.
    /// video: pan uses constant-power panning law; upgrade to true stereo
    /// panner if surround sound is needed.
    pub pan: f32,
    /// Phase F.4: Whether this track is soloed. When any source has
    /// `solo = true`, all sources with `solo = false` are muted during mixing.
    pub solo: bool,
    /// Phase F.4: Optional per-track EQ settings. Applied before volume +
    /// pan, after envelope. None = no EQ processing.
    /// video: EQ applied per-track during mix, upgrade to real-time IIR
    /// streaming when the audio pipeline supports per-sample effect chains.
    pub eq_settings: Option<crate::audio::effects::EqSettings>,
}

/// Lowest level displayed on mixer meters.
pub const METER_FLOOR_DB: f64 = -60.0;
/// Highest level displayed on mixer meters.
pub const METER_CEILING_DB: f64 = 6.0;

/// Peak and RMS reading for a single timeline track.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TrackMeterResult {
    pub track_id: String,
    pub peak_db: f64,
    pub rms_db: f64,
    /// Measured maximum compressor gain reduction (dB, positive) applied to
    /// this track on the last mix. Zero when no compressor ran.
    #[serde(default)]
    pub gain_reduction_db: f64,
}

/// Metering snapshot produced whenever the mixer renders an audio chunk.
///
/// The values are measured on the audio the mixer actually produced, so the
/// meters track real edits (volume, mute, solo, ducking, EQ) instead of the UI
/// state. They are pre-master-fader because the master volume is applied by
/// the playback layer.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct AudioMetersResult {
    /// Monotonic counter bumped by the engine each time it stores a fresh
    /// measurement. The UI compares this against the last sequence it saw so a
    /// repeated reading (playback paused) is treated as stale and decays to
    /// silence instead of freezing the meters.
    #[serde(default)]
    pub sequence: u64,
    pub tracks: Vec<TrackMeterResult>,
    pub master_peak_l_db: f64,
    pub master_peak_r_db: f64,
    pub master_rms_l_db: f64,
    pub master_rms_r_db: f64,
}

/// Convert a linear amplitude to the clamped dB range used by the meters.
pub fn amplitude_to_db(amplitude: f32) -> f64 {
    if !amplitude.is_finite() || amplitude <= 1e-6 {
        return METER_FLOOR_DB;
    }
    let db = 20.0 * (amplitude as f64).log10();
    db.clamp(METER_FLOOR_DB, METER_CEILING_DB)
}

/// Measure per-track and master meters for a chunk that was just mixed.
///
/// `track_ids` runs parallel to `sources`, exactly like the mixer's internal
/// loop. Muted tracks, zero-gain tracks and non-soloed tracks while another
/// track is soloed read as silence.
pub fn measure_audio_meters(
    track_ids: &[String],
    sources: &[TrackAudioSource],
    mixed: &AudioBuffer,
) -> AudioMetersResult {
    let any_soloed = sources.iter().any(|source| source.solo);

    // A track can contribute several clips to the same chunk. Aggregate them
    // into one reading per track: peak takes the maximum, RMS combines the
    // summed energy over the summed sample count.
    let mut accumulated: Vec<(String, f32, f64, u64)> = Vec::new();
    for (track_id, source) in track_ids.iter().zip(sources.iter()) {
        let audible = !source.muted
            && source.volume > 0.0
            && (!any_soloed || source.solo);
        let (peak, sum_squares, count) = if audible {
            let volume = f64::from(source.volume);
            let sum_squares = source
                .buffer
                .samples
                .iter()
                .map(|sample| (f64::from(*sample) * volume).powi(2))
                .sum::<f64>();
            (
                source.buffer.peak_amplitude() * source.volume,
                sum_squares,
                source.buffer.samples.len() as u64,
            )
        } else {
            (0.0, 0.0, 0)
        };

        if let Some(entry) = accumulated.iter_mut().find(|entry| entry.0 == *track_id) {
            entry.1 = entry.1.max(peak);
            entry.2 += sum_squares;
            entry.3 += count;
        } else {
            accumulated.push((track_id.clone(), peak, sum_squares, count));
        }
    }

    let tracks = accumulated
        .into_iter()
        .map(|(track_id, peak, sum_squares, count)| TrackMeterResult {
            track_id,
            peak_db: amplitude_to_db(peak),
            rms_db: amplitude_to_db(if count == 0 {
                0.0
            } else {
                (sum_squares / count as f64).sqrt() as f32
            }),
            gain_reduction_db: 0.0,
        })
        .collect();

    let channels = mixed.channels.max(1) as usize;
    let mut peaks = vec![0.0f32; channels];
    let mut sums = vec![0.0f64; channels];
    let mut counts = vec![0u64; channels];
    for frame in mixed.samples.chunks_exact(channels) {
        for (channel, sample) in frame.iter().enumerate() {
            peaks[channel] = peaks[channel].max(sample.abs());
            sums[channel] += f64::from(*sample) * f64::from(*sample);
            counts[channel] += 1;
        }
    }
    let rms = |channel: usize| -> f32 {
        if counts[channel] == 0 {
            0.0
        } else {
            (sums[channel] / counts[channel] as f64).sqrt() as f32
        }
    };
    let left_peak = peaks.first().copied().unwrap_or(0.0);
    let right_peak = peaks.get(1).copied().unwrap_or(left_peak);
    let left_rms = rms(0);
    let right_rms = if channels > 1 { rms(1) } else { left_rms };

    AudioMetersResult {
        sequence: 0,
        tracks,
        master_peak_l_db: amplitude_to_db(left_peak),
        master_peak_r_db: amplitude_to_db(right_peak),
        master_rms_l_db: amplitude_to_db(left_rms),
        master_rms_r_db: amplitude_to_db(right_rms),
    }
}

/// The audio mixer combines multiple audio sources
pub struct AudioMixer {
    sample_rate: u32,
    channels: u32,
}

impl AudioMixer {
    pub fn new(sample_rate: u32, channels: u32) -> Self {
        Self {
            sample_rate,
            channels,
        }
    }

    /// Mix multiple audio track sources into a single output
    ///
    /// Each source has its own volume, offset, and envelope settings.
    /// The output is at the mixer's configured sample rate and channel count.
    /// Soft clipping (tanh) is applied to prevent harsh distortion.
    pub fn mix_sources(
        &self,
        sources: &[TrackAudioSource],
        output_duration_ms: u64,
    ) -> AudioBuffer {
        self.mix_sources_measured(sources, output_duration_ms).0
    }

    /// Mix sources and also report the compressor's measured maximum gain
    /// reduction per source. The returned vector runs parallel to `sources`;
    /// entries are 0.0 when no dynamics stage ran (bypassed, muted or silent).
    pub fn mix_sources_measured(
        &self,
        sources: &[TrackAudioSource],
        output_duration_ms: u64,
    ) -> (AudioBuffer, Vec<f32>) {
        let mut gain_reductions = vec![0.0f32; sources.len()];
        if sources.is_empty() || output_duration_ms == 0 {
            return (
                AudioBuffer::new(self.sample_rate, self.channels, 0),
                gain_reductions,
            );
        }

        // Phase F.4: if any source is soloed, mute all non-soloed sources.
        let any_soloed = sources.iter().any(|s| s.solo);

        let sample_offset = |ms| sample_index(ms, self.sample_rate, self.channels);
        let output_sample_count = sample_offset(output_duration_ms);
        let mut output = vec![0.0f32; output_sample_count];

        for (index, source) in sources.iter().enumerate() {
            // Phase F.4: respect solo — if any track is soloed, skip non-soloed.
            if any_soloed && !source.solo {
                continue;
            }
            if source.muted || source.volume <= 0.0 {
                continue;
            }

            // Calculate the offset in samples
            let offset_samples = sample_offset(source.offset_ms);

            // Phase F.5: Only clone the buffer if we need to modify it
            // (envelope, EQ, or pan). If none of those apply, mix directly
            // from the source — avoids a full buffer allocation per source.
            let needs_processing = source.envelope != VolumeEnvelope::default()
                || source.eq_settings.as_ref().map_or(false, |eq| eq.enabled)
                || source.pan.abs() > 0.001;

            if !needs_processing {
                // Fast path: mix directly from source, no clone
                for (i, &sample) in source.buffer.samples.iter().enumerate() {
                    let out_idx = offset_samples + i;
                    if out_idx < output.len() {
                        output[out_idx] += sample * source.volume;
                    }
                }
                continue;
            }

            // Slow path: clone, apply envelope + EQ, then mix with pan
            let mut processed = source.buffer.clone();
            self.apply_envelope(&mut processed, &source.envelope);

            // Phase F.4: apply per-track EQ if configured
            if let Some(eq) = &source.eq_settings {
                if eq.enabled {
                    gain_reductions[index] =
                        crate::audio::effects::apply_interleaved_eq_measured(
                            &mut processed.samples,
                            processed.channels as usize,
                            processed.sample_rate,
                            eq,
                        );
                }
            }

            // Phase F.4: apply pan (constant-power panning law).
            // At pan=0 (center): left_gain = right_gain = cos(pi/4) ≈ 0.707
            // At pan=-1 (full left): left_gain = 1.0, right_gain = 0.0
            // At pan=+1 (full right): left_gain = 0.0, right_gain = 1.0
            let pan = source.pan.clamp(-1.0, 1.0);
            let theta = (pan + 1.0) * std::f32::consts::FRAC_PI_4;
            let left_gain = theta.cos();
            let right_gain = theta.sin();

            if self.channels == 2 && processed.channels == 2 {
                // Stereo-to-stereo: preserve width at center, collapse at extremes
                let left_gain = (left_gain / std::f32::consts::FRAC_1_SQRT_2).clamp(0.0, 1.0);
                let right_gain = (right_gain / std::f32::consts::FRAC_1_SQRT_2).clamp(0.0, 1.0);
                for (frame, pair) in processed.samples.chunks_exact(2).enumerate() {
                    let out_idx = offset_samples + frame * 2;
                    if out_idx + 1 < output.len() {
                        let l = pair[0] * source.volume;
                        let r = pair[1] * source.volume;
                        output[out_idx] += l * left_gain + r * (1.0 - left_gain);
                        output[out_idx + 1] += r * right_gain + l * (1.0 - right_gain);
                    }
                }
            } else if self.channels == 2 && processed.channels == 1 {
                // Mono-to-stereo: apply pan directly
                for (i, &sample) in processed.samples.iter().enumerate() {
                    let out_idx = offset_samples + i * 2;
                    if out_idx + 1 < output.len() {
                        let s = sample * source.volume;
                        output[out_idx] += s * left_gain;
                        output[out_idx + 1] += s * right_gain;
                    }
                }
            } else {
                for (i, &sample) in processed.samples.iter().enumerate() {
                    let out_idx = offset_samples + i;
                    if out_idx < output.len() {
                        output[out_idx] += sample * source.volume;
                    }
                }
            }
        }

        // Soft clipping using tanh to prevent harsh distortion
        for sample in output.iter_mut() {
            *sample = sample.tanh();
        }

        (
            AudioBuffer {
                samples: output,
                sample_rate: self.sample_rate,
                channels: self.channels,
                start_ms: 0,
                duration_ms: output_duration_ms,
            },
            gain_reductions,
        )
    }

    /// Mix multiple audio buffers into a single output (simple version)
    pub fn mix(&self, sources: &[(&AudioBuffer, f32)]) -> AudioBuffer {
        if sources.is_empty() {
            return AudioBuffer::new(self.sample_rate, self.channels, 0);
        }

        // Find the longest buffer
        let max_duration = sources
            .iter()
            .map(|(buf, _)| buf.duration_ms)
            .max()
            .unwrap_or(0);
        let max_samples = (self.sample_rate as f64 * self.channels as f64 * max_duration as f64
            / 1000.0) as usize;

        let mut output = vec![0.0f32; max_samples];

        for (buffer, volume) in sources {
            let samples_to_mix = buffer.samples.len().min(max_samples);
            for i in 0..samples_to_mix {
                output[i] += buffer.samples[i] * volume;
            }
        }

        // Soft clipping
        for sample in output.iter_mut() {
            *sample = sample.tanh();
        }

        AudioBuffer {
            samples: output,
            sample_rate: self.sample_rate,
            channels: self.channels,
            start_ms: 0,
            duration_ms: max_duration,
        }
    }

    /// Apply a volume envelope (fade in/out) to an audio buffer
    pub fn apply_envelope(&self, buffer: &mut AudioBuffer, envelope: &VolumeEnvelope) {
        let total_samples = buffer.samples.len();
        let channels = buffer.channels as usize;
        let samples_per_ms = (buffer.sample_rate as f64 * channels as f64 / 1000.0) as usize;

        // Apply fade in
        let fade_in_samples = (envelope.fade_in_ms as usize * samples_per_ms).min(total_samples);
        for i in 0..fade_in_samples {
            let progress = i as f32 / fade_in_samples as f32;
            buffer.samples[i] *= progress * envelope.volume;
        }

        // Apply constant volume to middle section
        let fade_in_end = fade_in_samples;
        let fade_out_start = total_samples
            .saturating_sub((envelope.fade_out_ms as usize * samples_per_ms).min(total_samples));

        for i in fade_in_end..fade_out_start {
            buffer.samples[i] *= envelope.volume;
        }

        // Apply fade out
        for i in fade_out_start..total_samples {
            let remaining = total_samples - i;
            let fade_out_total = total_samples - fade_out_start;
            let progress = remaining as f32 / fade_out_total as f32;
            buffer.samples[i] *= progress * envelope.volume;
        }
    }

    /// Apply audio ducking (reduce volume when another track is active)
    pub fn apply_ducking(
        &self,
        main_buffer: &mut AudioBuffer,
        duck_trigger: &AudioBuffer,
        duck_level: f32,
        attack_ms: u64,
        release_ms: u64,
    ) {
        let channels = main_buffer.channels as usize;
        let samples_per_ms = (main_buffer.sample_rate as f64 * channels as f64 / 1000.0) as usize;

        let attack_samples = (attack_ms as usize * samples_per_ms).min(main_buffer.samples.len());
        let release_samples = (release_ms as usize * samples_per_ms).min(main_buffer.samples.len());

        let min_len = main_buffer.samples.len().min(duck_trigger.samples.len());

        // Detect when the duck trigger is active (simplified: RMS energy threshold)
        let window_size =
            (50.0 * main_buffer.sample_rate as f64 * channels as f64 / 1000.0) as usize;

        let mut is_ducking = false;
        let mut duck_progress = 0.0f32;

        for i in (0..min_len).step_by(window_size.max(1)) {
            // Calculate RMS energy of the duck trigger in this window
            let end = (i + window_size).min(duck_trigger.samples.len());
            let window = &duck_trigger.samples[i..end];
            let rms = if window.is_empty() {
                0.0
            } else {
                (window.iter().map(|s| s * s).sum::<f32>() / window.len() as f32).sqrt()
            };

            let should_duck = rms > 0.05; // Threshold for ducking

            // Smooth transition between ducking and not ducking
            if should_duck && !is_ducking {
                is_ducking = true;
                duck_progress = 0.0;
            } else if !should_duck && is_ducking {
                is_ducking = false;
                duck_progress = 1.0;
            }

            // Apply ducking with smooth attack/release
            for j in i..end.min(min_len) {
                if is_ducking {
                    duck_progress = (duck_progress + 1.0 / attack_samples as f32).min(1.0);
                } else {
                    duck_progress = (duck_progress - 1.0 / release_samples as f32).max(0.0);
                }

                let volume = 1.0 - (1.0 - duck_level) * duck_progress;
                main_buffer.samples[j] *= volume;
            }
        }
    }

    /// Normalize audio levels
    pub fn normalize(&self, buffer: &mut AudioBuffer, target_peak: f32) {
        let peak = buffer
            .samples
            .iter()
            .map(|s| s.abs())
            .fold(0.0f32, f32::max);

        if peak > 0.0 {
            let gain = target_peak / peak;
            for sample in buffer.samples.iter_mut() {
                *sample *= gain;
            }
        }
    }

    /// Resample audio to a different sample rate
    ///
    /// Uses linear interpolation for simplicity. For production use,
    /// a proper resampling library (rubato) should be used.
    pub fn resample(&self, buffer: &AudioBuffer, target_sample_rate: u32) -> AudioBuffer {
        if buffer.sample_rate == target_sample_rate {
            return buffer.clone();
        }

        let ratio = target_sample_rate as f64 / buffer.sample_rate as f64;
        let channels = buffer.channels as usize;
        let input_frames = buffer.samples.len() / channels;
        let output_frames = (input_frames as f64 * ratio) as usize;
        let output_duration_ms = (output_frames as f64 * 1000.0 / target_sample_rate as f64) as u64;

        let mut output = vec![0.0f32; output_frames * channels];

        for frame in 0..output_frames {
            let src_frame = frame as f64 / ratio;
            let src_frame_floor = src_frame.floor() as usize;
            let src_frame_ceil = (src_frame_floor + 1).min(input_frames - 1);
            let frac = src_frame - src_frame_floor as f64;

            for ch in 0..channels {
                let src_idx_floor = src_frame_floor * channels + ch;
                let src_idx_ceil = src_frame_ceil * channels + ch;
                let value = buffer.samples[src_idx_floor] * (1.0 - frac as f32)
                    + buffer.samples[src_idx_ceil] * frac as f32;
                output[frame * channels + ch] = value;
            }
        }

        AudioBuffer {
            samples: output,
            sample_rate: target_sample_rate,
            channels: buffer.channels,
            start_ms: buffer.start_ms,
            duration_ms: output_duration_ms,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_mix_empty_sources() {
        let mixer = AudioMixer::new(44100, 2);
        let result = mixer.mix(&[]);
        assert_eq!(result.samples.len(), 0);
    }

    #[test]
    fn test_mix_single_source() {
        let mixer = AudioMixer::new(44100, 2);
        let buffer = AudioBuffer {
            samples: vec![0.5; 100],
            sample_rate: 44100,
            channels: 2,
            start_ms: 0,
            duration_ms: 100,
        };

        let result = mixer.mix(&[(&buffer, 1.0)]);
        // tanh(0.5) ≈ 0.4621
        assert!((result.samples[0] - 0.4621).abs() < 0.01);
    }

    #[test]
    fn test_mix_two_sources() {
        let mixer = AudioMixer::new(44100, 2);
        let buf1 = AudioBuffer {
            samples: vec![0.5; 100],
            sample_rate: 44100,
            channels: 2,
            start_ms: 0,
            duration_ms: 100,
        };
        let buf2 = AudioBuffer {
            samples: vec![0.3; 100],
            sample_rate: 44100,
            channels: 2,
            start_ms: 0,
            duration_ms: 100,
        };

        let result = mixer.mix(&[(&buf1, 1.0), (&buf2, 1.0)]);
        // 0.5 + 0.3 = 0.8, tanh(0.8) ≈ 0.6640
        assert!((result.samples[0] - 0.664).abs() < 0.01);
    }

    #[test]
    fn test_mix_sources_with_offset() {
        let mixer = AudioMixer::new(44100, 2);
        let buf1 = AudioBuffer {
            samples: vec![1.0; 100],
            sample_rate: 44100,
            channels: 2,
            start_ms: 0,
            duration_ms: 100,
        };

        let sources = vec![TrackAudioSource {
            buffer: buf1,
            volume: 1.0,
            offset_ms: 0,
            envelope: VolumeEnvelope::default(),
            muted: false,
            pan: 0.0,
            solo: false,
            eq_settings: None,
        }];

        let result = mixer.mix_sources(&sources, 200);
        // Output should be 200ms long, first 100ms has signal, rest is silence
        assert!(result.samples.len() > 100);
        assert!(result.samples[0].abs() > 0.0);
    }

    #[test]
    fn test_stereo_eq_preserves_channel_separation_and_frame_offset() {
        let mixer = AudioMixer::new(44100, 2);
        let mut buffer = AudioBuffer::new(44100, 2, 12);
        let source_start = 264 * 2;
        buffer.samples[source_start] = 0.5;
        let dry = buffer.samples[source_start].tanh();
        assert_eq!(buffer.samples_at_time(6, 1), &buffer.samples[source_start..source_start + 88]);
        assert!(buffer.segment(9, 3).samples.is_empty());
        let buffer = buffer.segment(6, 12);
        let result = mixer.mix_sources(&[TrackAudioSource {
            buffer,
            volume: 1.0,
            offset_ms: 6,
            envelope: VolumeEnvelope::default(),
            muted: false,
            pan: 0.0,
            solo: false,
            eq_settings: Some(crate::audio::effects::EqSettings {
                enabled: true,
                high_pass_hz: 100.0,
                low_pass_hz: 1_000.0,
                bands: vec![],
                compressor: crate::audio::effects::CompressorSettings::default(),
            }),
        }], 25);

        let first = 264 * 2;
        assert!(result.samples[..first].iter().all(|&sample| sample == 0.0));
        assert!(result.samples[first] > 0.0 && result.samples[first] < dry);
        assert!(result.samples.iter().skip(1).step_by(2).all(|&sample| sample == 0.0));
        assert_eq!(result.samples.len(), 1102 * 2);
    }

    #[test]
    fn test_mix_sources_measured_reports_compressor_reduction() {
        let mixer = AudioMixer::new(44100, 2);
        let mut buffer = AudioBuffer::new(44100, 2, 100);
        for (i, sample) in buffer.samples.iter_mut().enumerate() {
            *sample = 0.8 * (i as f32 * 0.1).sin();
        }
        let (mixed, reductions) = mixer.mix_sources_measured(
            &[TrackAudioSource {
                buffer,
                volume: 1.0,
                offset_ms: 0,
                envelope: VolumeEnvelope::default(),
                muted: false,
                pan: 0.0,
                solo: false,
                eq_settings: Some(crate::audio::effects::EqSettings {
                    enabled: true,
                    high_pass_hz: 20.0,
                    low_pass_hz: 20_000.0,
                    bands: vec![],
                    compressor: crate::audio::effects::CompressorSettings {
                        enabled: true,
                        threshold_db: -20.0,
                        ratio: 4.0,
                        attack_ms: 1.0,
                        release_ms: 50.0,
                        makeup_gain_db: 0.0,
                    },
                }),
            }],
            100,
        );
        assert_eq!(reductions.len(), 1);
        assert!(
            reductions[0] > 5.0,
            "expected measured reduction, got {}",
            reductions[0]
        );
        assert!(!mixed.samples.is_empty());
    }

    #[test]
    fn test_volume_envelope_fade_in() {
        let mixer = AudioMixer::new(44100, 2);
        let mut buffer = AudioBuffer::new(44100, 2, 1000);
        buffer.samples.fill(1.0);

        let envelope = VolumeEnvelope {
            volume: 1.0,
            fade_in_ms: 500,
            fade_out_ms: 0,
        };

        mixer.apply_envelope(&mut buffer, &envelope);

        // First sample should be near 0 (fade in start)
        assert!(buffer.samples[0].abs() < 0.01);
        // Middle should be at full volume
        let mid = buffer.samples.len() / 2;
        assert!((buffer.samples[mid] - 1.0).abs() < 0.01);
    }

    #[test]
    fn test_normalize() {
        let mixer = AudioMixer::new(44100, 2);
        let mut buffer = AudioBuffer {
            samples: vec![0.5, -0.5, 0.3, -0.3],
            sample_rate: 44100,
            channels: 2,
            start_ms: 100,
            duration_ms: 100,
        };

        mixer.normalize(&mut buffer, 1.0);
        // Peak should be 1.0
        let peak = buffer
            .samples
            .iter()
            .map(|s| s.abs())
            .fold(0.0f32, f32::max);
        assert!((peak - 1.0).abs() < 0.01);
    }

    #[test]
    fn test_resample_up() {
        let mixer = AudioMixer::new(44100, 2);
        let buffer = AudioBuffer {
            samples: vec![0.5; 44100], // 0.5s at 44100Hz mono
            sample_rate: 44100,
            channels: 1,
            start_ms: 0,
            duration_ms: 500,
        };

        let resampled = mixer.resample(&buffer, 48000);
        assert_eq!(resampled.sample_rate, 48000);
        // Should have more samples (upsampled)
        assert!(resampled.samples.len() > buffer.samples.len());
    }

    #[test]
    fn test_peak_amplitude() {
        let buffer = AudioBuffer {
            samples: vec![0.1, -0.5, 0.3, -0.8, 0.2],
            sample_rate: 44100,
            channels: 1,
            start_ms: 0,
            duration_ms: 100,
        };

        assert!((buffer.peak_amplitude() - 0.8).abs() < 0.001);
    }

    #[test]
    fn test_rms_energy() {
        let buffer = AudioBuffer {
            samples: vec![1.0, -1.0, 1.0, -1.0],
            sample_rate: 44100,
            channels: 1,
            start_ms: 0,
            duration_ms: 100,
        };

        assert!((buffer.rms_energy() - 1.0).abs() < 0.001);
    }

    fn meter_source(samples: Vec<f32>, volume: f32, muted: bool, solo: bool) -> TrackAudioSource {
        TrackAudioSource {
            buffer: AudioBuffer {
                samples,
                sample_rate: 44100,
                channels: 2,
                start_ms: 0,
                duration_ms: 1,
            },
            volume,
            offset_ms: 0,
            envelope: VolumeEnvelope::default(),
            muted,
            pan: 0.0,
            solo,
            eq_settings: None,
        }
    }

    #[test]
    fn test_amplitude_to_db_clamps_floor_and_ceiling() {
        assert!((amplitude_to_db(1.0) - 0.0).abs() < 0.001);
        assert!((amplitude_to_db(0.5) - (-6.0206)).abs() < 0.01);
        assert_eq!(amplitude_to_db(0.0), METER_FLOOR_DB);
        assert_eq!(amplitude_to_db(f32::NAN), METER_FLOOR_DB);
        assert_eq!(amplitude_to_db(10.0), METER_CEILING_DB);
    }

    #[test]
    fn test_measure_audio_meters_reports_real_levels() {
        let sources = vec![
            meter_source(vec![0.5, -0.5, 0.5, -0.5], 1.0, false, false),
            meter_source(vec![0.25, 0.25, 0.25, 0.25], 0.5, false, false),
        ];
        let ids = vec!["track-a".to_string(), "track-b".to_string()];
        let mixed = AudioBuffer {
            samples: vec![0.5, 0.25, 0.5, 0.25],
            sample_rate: 44100,
            channels: 2,
            start_ms: 0,
            duration_ms: 1,
        };

        let meters = measure_audio_meters(&ids, &sources, &mixed);

        assert_eq!(meters.tracks.len(), 2);
        assert_eq!(meters.tracks[0].track_id, "track-a");
        // 0.5 amplitude == -6.02 dB, RMS of alternating ±0.5 is also 0.5.
        assert!((meters.tracks[0].peak_db - (-6.0206)).abs() < 0.01);
        assert!((meters.tracks[0].rms_db - (-6.0206)).abs() < 0.01);
        // Track B: 0.25 * 0.5 volume == 0.125 == -18.06 dB.
        assert!((meters.tracks[1].peak_db - (-18.0618)).abs() < 0.01);
        // Master peak from the mixed buffer.
        assert!((meters.master_peak_l_db - (-6.0206)).abs() < 0.01);
        assert!((meters.master_peak_r_db - (-12.0412)).abs() < 0.01);
    }

    #[test]
    fn test_measure_audio_meters_aggregates_clips_on_same_track() {
        // One track contributing two clips in the same chunk.
        let sources = vec![
            meter_source(vec![0.25, 0.25], 1.0, false, false),
            meter_source(vec![0.5, 0.5], 1.0, false, false),
        ];
        let ids = vec!["track-a".to_string(), "track-a".to_string()];
        let mixed = AudioBuffer {
            samples: vec![0.75, 0.75],
            sample_rate: 44100,
            channels: 2,
            start_ms: 0,
            duration_ms: 1,
        };

        let meters = measure_audio_meters(&ids, &sources, &mixed);

        // One reading per track, not one per clip.
        assert_eq!(meters.tracks.len(), 1);
        assert_eq!(meters.tracks[0].track_id, "track-a");
        // Peak is the loudest clip: 0.5 == -6.02 dB.
        assert!((meters.tracks[0].peak_db - (-6.0206)).abs() < 0.01);
        // RMS combines both clips: sqrt((0.25^2 * 2 + 0.5^2 * 2) / 4)
        // == sqrt(0.15625) ≈ 0.3953 == -8.06 dB.
        assert!((meters.tracks[0].rms_db - (-8.0618)).abs() < 0.01);
    }

    #[test]
    fn test_measure_audio_meters_mutes_and_solo() {
        let sources = vec![
            meter_source(vec![0.5, 0.5], 1.0, false, false),
            meter_source(vec![0.5, 0.5], 1.0, false, true),
            meter_source(vec![0.5, 0.5], 1.0, true, false),
        ];
        let ids = vec!["a".to_string(), "b".to_string(), "c".to_string()];
        let mixed = AudioBuffer {
            samples: vec![0.5, 0.5],
            sample_rate: 44100,
            channels: 2,
            start_ms: 0,
            duration_ms: 1,
        };

        let meters = measure_audio_meters(&ids, &sources, &mixed);

        // Solo on "b" silences non-soloed "a"; "c" is explicitly muted.
        assert_eq!(meters.tracks[0].peak_db, METER_FLOOR_DB);
        assert!(meters.tracks[1].peak_db > METER_FLOOR_DB);
        assert_eq!(meters.tracks[2].peak_db, METER_FLOOR_DB);
    }

    #[test]
    fn test_measure_audio_meters_silent_buffer_is_floor() {
        let sources = vec![meter_source(vec![0.0, 0.0, 0.0, 0.0], 1.0, false, false)];
        let ids = vec!["a".to_string()];
        let mixed = AudioBuffer {
            samples: vec![0.0, 0.0, 0.0, 0.0],
            sample_rate: 44100,
            channels: 2,
            start_ms: 0,
            duration_ms: 1,
        };

        let meters = measure_audio_meters(&ids, &sources, &mixed);

        assert_eq!(meters.tracks[0].peak_db, METER_FLOOR_DB);
        assert_eq!(meters.master_peak_l_db, METER_FLOOR_DB);
        assert_eq!(meters.master_rms_l_db, METER_FLOOR_DB);
    }

    #[test]
    fn cut_edge_fades_ramp_to_silence_at_both_ends() {
        // 100ms of constant 1.0 stereo at 44.1kHz; no fade → untouched.
        let mut buffer = AudioBuffer {
            samples: vec![1.0; 4410 * 2],
            sample_rate: 44100,
            channels: 2,
            start_ms: 0,
            duration_ms: 100,
        };
        buffer.apply_cut_edge_fades(false, false);
        assert_eq!(buffer.samples[0], 1.0);
        assert_eq!(buffer.samples[buffer.samples.len() - 1], 1.0);

        buffer.apply_cut_edge_fades(true, true);
        // Edges land on exact silence (click-free abutment), middle intact.
        assert_eq!(buffer.samples[0], 0.0);
        assert_eq!(buffer.samples[buffer.samples.len() - 1], 0.0);
        let mid = buffer.samples.len() / 2;
        assert_eq!(buffer.samples[mid], 1.0);
        // Monotonic ramp across the 30ms (1323-frame) fade-in.
        assert!(buffer.samples[100 * 2] < buffer.samples[600 * 2]);
        assert!(buffer.samples[600 * 2] < 1.0);
    }

    #[test]
    fn cut_edge_fades_short_buffers_do_not_panic() {
        let mut tiny = AudioBuffer {
            samples: vec![0.5, -0.5],
            sample_rate: 44100,
            channels: 2,
            start_ms: 0,
            duration_ms: 1,
        };
        tiny.apply_cut_edge_fades(true, true);
        assert_eq!(tiny.samples.len(), 2);
    }
}
