//! Audio decoder using FFmpeg
//!
//! Decodes audio streams from media files into PCM float32 samples
//! for playback and processing. Supports resampling to a target
//! sample rate and channel layout.

#[cfg(feature = "ffmpeg")]
use ffmpeg_next as ff;

/// Decoded audio data in interleaved f32 format
#[derive(Debug, Clone)]
pub struct DecodedAudio {
    /// Interleaved PCM samples (stereo: L R L R ...)
    pub samples: Vec<f32>,
    /// Sample rate of the decoded audio
    pub sample_rate: u32,
    /// Number of audio channels (1 = mono, 2 = stereo)
    pub channels: u32,
    /// Duration of the audio in milliseconds
    pub duration_ms: u64,
}

impl DecodedAudio {
    /// Create an empty audio buffer
    pub fn empty(sample_rate: u32, channels: u32) -> Self {
        Self {
            samples: Vec::new(),
            sample_rate,
            channels,
            duration_ms: 0,
        }
    }

    /// Create a silent audio buffer of a given duration
    pub fn silence(sample_rate: u32, channels: u32, duration_ms: u64) -> Self {
        let frame_count = (u128::from(sample_rate) * u128::from(duration_ms) / 1000) as usize;
        let sample_count = frame_count.saturating_mul(channels as usize);
        Self {
            samples: vec![0.0f32; sample_count],
            sample_rate,
            channels,
            duration_ms,
        }
    }

    /// Get the number of audio frames (samples per channel)
    pub fn frame_count(&self) -> usize {
        if self.channels == 0 {
            0
        } else {
            self.samples.len() / self.channels as usize
        }
    }

    /// Get a segment of the audio between start_ms and end_ms
    pub fn segment(&self, start_ms: u64, end_ms: u64) -> Self {
        if self.samples.is_empty() || self.sample_rate == 0 || self.channels == 0 || end_ms <= start_ms {
            return Self::empty(self.sample_rate, self.channels);
        }
        // Round timestamps to complete channel frames before interleaving.
        // At 44.1kHz, floor(5ms * rate * 2) = 441 would swap left/right.
        let frames = self.frame_count();
        let frame_at = |time_ms| ((u128::from(time_ms) * u128::from(self.sample_rate) / 1000)
            .min(frames as u128)) as usize;
        let start_frame = frame_at(start_ms);
        let end_frame = frame_at(end_ms);
        let start = start_frame * self.channels as usize;
        let end = end_frame * self.channels as usize;
        let segment_duration = ((end_frame - start_frame) as u128 * 1000 / u128::from(self.sample_rate)) as u64;

        Self {
            samples: self.samples[start..end].to_vec(),
            sample_rate: self.sample_rate,
            channels: self.channels,
            duration_ms: segment_duration,
        }
    }

    /// Convert mono to stereo by duplicating the channel
    pub fn to_stereo(&self) -> Self {
        if self.channels == 2 {
            return self.clone();
        }

        let mut stereo = Vec::with_capacity(self.samples.len() * 2);
        for &sample in &self.samples {
            stereo.push(sample); // Left
            stereo.push(sample); // Right
        }

        Self {
            samples: stereo,
            sample_rate: self.sample_rate,
            channels: 2,
            duration_ms: self.duration_ms,
        }
    }
}

/// Copy only initialized samples, excluding FFmpeg line alignment padding.
#[cfg(feature = "ffmpeg")]
fn append_packed_f32(frame: &ff::frame::Audio, channels: u32, output: &mut Vec<f32>) -> Result<usize, String> {
    if frame.format() != ff::format::Sample::F32(ff::format::sample::Type::Packed)
        || u32::from(frame.channels()) != channels {
        return Err("Unexpected decoded audio format or channel count".into());
    }
    let sample_count = frame.samples().checked_mul(channels as usize).ok_or("Decoded sample count overflow")?;
    if sample_count == 0 { return Ok(0); }
    let bytes = frame.data(0);
    let byte_count = sample_count.checked_mul(4).ok_or("Decoded byte count overflow")?;
    if bytes.len() < byte_count { return Err("Decoded audio plane is smaller than its sample count".into()); }
    let start = output.len();
    for bytes in bytes[..byte_count].chunks_exact(4) {
        let sample = f32::from_ne_bytes(bytes.try_into().expect("four sample bytes"));
        if !sample.is_finite() {
            output.truncate(start);
            return Err("Decoded audio contains a non-finite sample".into());
        }
        output.push(sample);
    }
    Ok(sample_count)
}

/// Audio decoder that reads audio from media files using FFmpeg
#[cfg(feature = "ffmpeg")]
pub struct AudioDecoder {
    /// Whether the decoder has an open file
    is_open: bool,
    /// The file path currently being decoded
    file_path: Option<String>,
    /// Sample rate of the source audio
    source_sample_rate: u32,
    /// Number of channels in the source audio
    source_channels: u32,
    /// Duration of the audio stream in milliseconds
    duration_ms: u64,
    /// Codec name of the audio stream
    codec_name: String,
}

#[cfg(feature = "ffmpeg")]
impl AudioDecoder {
    /// Create a new audio decoder
    pub fn new() -> Self {
        Self {
            is_open: false,
            file_path: None,
            source_sample_rate: 44100,
            source_channels: 2,
            duration_ms: 0,
            codec_name: String::new(),
        }
    }

    /// Open a media file and read audio stream information
    pub fn open(&mut self, file_path: &str) -> Result<(), String> {
        self.close();

        let input = ff::format::input(&file_path)
            .map_err(|e| format!("Failed to open file '{}': {}", file_path, e))?;

        // Find the best audio stream
        let audio_stream = input
            .streams()
            .best(ff::media::Type::Audio)
            .ok_or_else(|| format!("No audio stream found in '{}'", file_path))?;

        let context = ff::codec::context::Context::from_parameters(audio_stream.parameters())
            .map_err(|e| format!("Failed to create codec context: {}", e))?;

        let codec = context
            .decoder()
            .audio()
            .map_err(|e| format!("Failed to get audio decoder: {}", e))?;

        self.source_sample_rate = codec.rate();
        self.source_channels = codec.channels() as u32;
        self.codec_name = codec
            .codec()
            .map(|c| c.name().to_string())
            .unwrap_or_default();

        // Calculate duration
        if audio_stream.duration() > 0 {
            self.duration_ms = (audio_stream.duration() as f64
                * 1000.0
                * f64::from(audio_stream.time_base())) as u64;
        } else {
            // Fallback: estimate from format duration.
            // Phase A fix: guard against AV_NOPTS_VALUE (INT64_MIN) which
            // would overflow on `as u64` + `* 1000`.
            const AV_NOPTS_VALUE: i64 = i64::MIN;
            let container_duration = input.duration();
            self.duration_ms = if container_duration > 0 && container_duration != AV_NOPTS_VALUE {
                (container_duration as u64)
                    .saturating_mul(1000)
                    .checked_div(ff::sys::AV_TIME_BASE as u64)
                    .unwrap_or(0)
            } else {
                0
            };
        }

        self.file_path = Some(file_path.to_string());
        self.is_open = true;

        log::info!(
            "AudioDecoder opened: {} ({}Hz, {}ch, {}ms, codec={})",
            file_path,
            self.source_sample_rate,
            self.source_channels,
            self.duration_ms,
            self.codec_name
        );

        Ok(())
    }

    /// Close the currently open file
    pub fn close(&mut self) {
        self.is_open = false;
        self.file_path = None;
        self.source_sample_rate = 44100;
        self.source_channels = 2;
        self.duration_ms = 0;
        self.codec_name = String::new();
    }

    /// Check if a file is currently open
    pub fn is_open(&self) -> bool {
        self.is_open
    }

    /// Get audio information for the currently open file
    pub fn audio_info(&self) -> AudioInfo {
        AudioInfo {
            sample_rate: self.source_sample_rate,
            channels: self.source_channels,
            duration_ms: self.duration_ms,
            codec_name: self.codec_name.clone(),
        }
    }

    /// Decode the entire audio stream from the open file
    ///
    /// Returns interleaved f32 PCM at the requested sample rate and
    /// mono/stereo channel count, resampling when the source differs.
    pub fn decode_all(
        &self,
        target_sample_rate: u32,
        target_channels: u32,
    ) -> Result<DecodedAudio, String> {
        self.decode_with_limit(target_sample_rate, target_channels, None)
    }

    pub fn decode_with_limit(
        &self,
        target_sample_rate: u32,
        target_channels: u32,
        max_samples: Option<usize>,
    ) -> Result<DecodedAudio, String> {
        if target_sample_rate == 0 || target_sample_rate > i32::MAX as u32 || !(1..=2).contains(&target_channels) {
            return Err("Decoded audio requires a valid sample rate and mono or stereo output".into());
        }
        let file_path = self.file_path.as_ref().ok_or("No file is open")?;

        let mut input =
            ff::format::input(file_path).map_err(|e| format!("Failed to open file: {}", e))?;

        let audio_stream = input
            .streams()
            .best(ff::media::Type::Audio)
            .ok_or("No audio stream found")?;

        let stream_index = audio_stream.index();

        let context = ff::codec::context::Context::from_parameters(audio_stream.parameters())
            .map_err(|e| format!("Failed to create codec context: {}", e))?;

        let mut decoder = context
            .decoder()
            .audio()
            .map_err(|e| format!("Failed to get audio decoder: {}", e))?;

        // Set up resampler if needed
        let needs_resample = decoder.rate() != target_sample_rate
            || decoder.channels() as u32 != target_channels
            || decoder.format() != ff::format::Sample::F32(ff::format::sample::Type::Packed);

        let mut resampler = if needs_resample {
            let in_rate = decoder.rate();
            let out_rate = target_sample_rate;
            let source_layout = decoder.channel_layout();
            let in_layout = if source_layout.is_empty() {
                ff::channel_layout::ChannelLayout::default(decoder.channels() as i32)
            } else {
                source_layout
            };
            let out_layout = ff::channel_layout::ChannelLayout::default(target_channels as i32);
            let in_format = decoder.format();
            let out_format = ff::format::Sample::F32(ff::format::sample::Type::Packed);

            Some(
                ff::software::resampling::context::Context::get(
                    in_format, in_layout, in_rate, out_format, out_layout, out_rate,
                )
                .map_err(|e| format!("Failed to create resampler: {}", e))?,
            )
        } else {
            None
        };

        let mut all_samples: Vec<f32> = Vec::new();
        let mut frames_decoded = 0u64;
        // Encoder-priming compensation for containers without an edit
        // list (Matroska/WebM): AAC (and other codecs) stamp the first
        // packet/frame with a negative pts of -initial_padding. MP4/MOV
        // demuxers honour that via the edit list and libavcodec trims
        // the priming itself (first frame pts is then >= 0, so this is a
        // no-op there); Matroska has no edit list, so concatenated
        // decoding would otherwise place the program ~1024 samples
        // (21 ms at 48 kHz) late. Honour a negative first-frame pts by
        // dropping that many output frames from the head.
        let stream_tb = audio_stream.time_base();
        let mut head_skip_frames: usize = 0;
        let mut saw_first_frame = false;

        // Decode packets
        let mut receive_and_send = |decoder: &mut ff::decoder::Audio,
                                    resampler: &mut Option<
            ff::software::resampling::context::Context,
        >|
         -> Result<(), String> {
            // Send packet already done outside
            let mut frame = ff::util::frame::Audio::empty();

            loop {
                match decoder.receive_frame(&mut frame) {
                    Ok(()) => {
                        frames_decoded += 1;
                        if !saw_first_frame {
                            saw_first_frame = true;
                            if let Some(pts) = frame.pts() {
                                if pts < 0 && stream_tb.denominator() > 0 {
                                    head_skip_frames = ((-(pts as i128)
                                        * i128::from(stream_tb.numerator())
                                        * i128::from(target_sample_rate))
                                        / i128::from(stream_tb.denominator())) as usize;
                                }
                            }
                        }

                        // Containers such as PCM WAV can omit the layout
                        // on decoded frames even though the channel count
                        // is known. swr_convert_frame requires it to match.
                        if frame.channel_layout().is_empty() {
                            frame.set_channel_layout(ff::channel_layout::ChannelLayout::default(
                                decoder.channels() as i32,
                            ));
                        }
                        if frame.rate() == 0 {
                            frame.set_rate(decoder.rate());
                        }

                        if let Some(r) = resampler {
                            let capacity = (frame.samples() as u64 * target_sample_rate as u64)
                                .div_ceil(frame.rate() as u64)
                                as usize
                                + 32;
                            let mut resampled = ff::util::frame::Audio::new(
                                ff::format::Sample::F32(ff::format::sample::Type::Packed),
                                capacity,
                                ff::channel_layout::ChannelLayout::default(target_channels as i32),
                            );
                            r.run(&frame, &mut resampled)
                                .map_err(|e| format!("Resampling failed: {}", e))?;

                            append_packed_f32(&resampled, target_channels, &mut all_samples)?;
                        } else {
                            append_packed_f32(&frame, target_channels, &mut all_samples)?;
                        }

                        if max_samples.is_some_and(|limit| all_samples.len() > limit) {
                            return Err("Audio exceeds the local analysis duration limit".into());
                        }
                        frame = ff::util::frame::Audio::empty();
                    }
                    Err(ff::Error::Other {
                        errno: ff::sys::EAGAIN,
                    }) => {
                        // Need more input
                        break;
                    }
                    Err(ff::Error::Eof) => {
                        // Flush resampler
                        if let Some(r) = resampler {
                            loop {
                                let mut resampled = ff::util::frame::Audio::new(
                                    ff::format::Sample::F32(ff::format::sample::Type::Packed),
                                    4096,
                                    ff::channel_layout::ChannelLayout::default(
                                        target_channels as i32,
                                    ),
                                );
                                let delay = r
                                    .flush(&mut resampled)
                                    .map_err(|e| format!("Resampler flush failed: {}", e))?;
                                let sample_count = append_packed_f32(&resampled, target_channels, &mut all_samples)?;
                                if max_samples.is_some_and(|limit| all_samples.len() > limit) {
                                    return Err("Audio exceeds the local analysis duration limit".into());
                                }
                                if delay.is_none() || sample_count == 0 {
                                    break;
                                }
                            }
                        }
                        break;
                    }
                    Err(e) => {
                        return Err(format!("Audio decode error: {}", e));
                    }
                }
            }

            Ok(())
        };

        // Process all packets from the audio stream
        for (stream, packet) in input.packets() {
            if stream.index() == stream_index {
                decoder
                    .send_packet(&packet)
                    .map_err(|e| format!("Failed to send packet: {}", e))?;
                receive_and_send(&mut decoder, &mut resampler)?;
            }
        }

        // Flush decoder
        decoder
            .send_eof()
            .map_err(|e| format!("Failed to send EOF: {}", e))?;
        receive_and_send(&mut decoder, &mut resampler)?;

        if head_skip_frames > 0 {
            let drop = (head_skip_frames * target_channels as usize).min(all_samples.len());
            // Keep whole channel frames when dropping.
            let drop = drop / target_channels as usize * target_channels as usize;
            if drop > 0 {
                log::info!(
                    "Dropping {} priming frames from head (negative first pts signalling)",
                    drop / target_channels as usize
                );
                all_samples.drain(..drop);
            }
        }

        let duration_ms = if target_sample_rate > 0 && target_channels > 0 {
            (all_samples.len() as f64 * 1000.0
                / (target_sample_rate as f64 * target_channels as f64)) as u64
        } else {
            0
        };

        log::info!(
            "Decoded {} frames, {} samples ({}ms at {}Hz/{})",
            frames_decoded,
            all_samples.len(),
            duration_ms,
            target_sample_rate,
            target_channels
        );

        Ok(DecodedAudio {
            samples: all_samples,
            sample_rate: target_sample_rate,
            channels: target_channels,
            duration_ms,
        })
    }

    /// Decode a specific time range of audio
    ///
    /// Decodes the entire source, then extracts a channel-aligned time range.
    /// This is not a bounded-memory streaming seek.
    pub fn decode_range(
        &self,
        start_ms: u64,
        end_ms: u64,
        target_sample_rate: u32,
        target_channels: u32,
    ) -> Result<DecodedAudio, String> {
        let full_audio = self.decode_all(target_sample_rate, target_channels)?;
        Ok(full_audio.segment(start_ms, end_ms))
    }
}

/// Information about an audio stream
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct AudioInfo {
    pub sample_rate: u32,
    pub channels: u32,
    pub duration_ms: u64,
    pub codec_name: String,
}

#[cfg(feature = "ffmpeg")]
impl Default for AudioDecoder {
    fn default() -> Self {
        Self::new()
    }
}

// ─── Stub implementation when FFmpeg is not available ──────────────────────────

#[cfg(not(feature = "ffmpeg"))]
pub struct AudioDecoder {
    is_open: bool,
    file_path: Option<String>,
    source_sample_rate: u32,
    source_channels: u32,
    duration_ms: u64,
    codec_name: String,
}

#[cfg(not(feature = "ffmpeg"))]
impl AudioDecoder {
    pub fn new() -> Self {
        Self {
            is_open: false,
            file_path: None,
            source_sample_rate: 44100,
            source_channels: 2,
            duration_ms: 0,
            codec_name: String::new(),
        }
    }

    pub fn open(&mut self, _file_path: &str) -> Result<(), String> {
        Err("FFmpeg is not available. Enable the 'ffmpeg' feature.".to_string())
    }

    pub fn close(&mut self) {
        self.is_open = false;
        self.file_path = None;
    }

    pub fn is_open(&self) -> bool {
        self.is_open
    }

    pub fn audio_info(&self) -> AudioInfo {
        AudioInfo {
            sample_rate: self.source_sample_rate,
            channels: self.source_channels,
            duration_ms: self.duration_ms,
            codec_name: self.codec_name.clone(),
        }
    }

    pub fn decode_all(
        &self,
        _target_sample_rate: u32,
        _target_channels: u32,
    ) -> Result<DecodedAudio, String> {
        Err("FFmpeg is not available. Enable the 'ffmpeg' feature.".to_string())
    }

    pub fn decode_with_limit(
        &self,
        sample_rate: u32,
        channels: u32,
        _max_samples: Option<usize>,
    ) -> Result<DecodedAudio, String> {
        self.decode_all(sample_rate, channels)
    }

    pub fn decode_range(
        &self,
        _start_ms: u64,
        _end_ms: u64,
        _target_sample_rate: u32,
        _target_channels: u32,
    ) -> Result<DecodedAudio, String> {
        Err("FFmpeg is not available. Enable the 'ffmpeg' feature.".to_string())
    }
}

#[cfg(not(feature = "ffmpeg"))]
impl Default for AudioDecoder {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_decoded_audio_silence() {
        let silence = DecodedAudio::silence(44100, 2, 1000);
        assert_eq!(silence.sample_rate, 44100);
        assert_eq!(silence.channels, 2);
        assert_eq!(silence.duration_ms, 1000);
        assert_eq!(silence.frame_count(), 44100);
        assert!(silence.samples.iter().all(|&s| s == 0.0));
    }

    #[test]
    fn test_decoded_audio_segment() {
        let mut audio = DecodedAudio::silence(44100, 2, 2000);
        // Put a marker at sample index 44100 (1 second in)
        audio.samples[44100 * 2] = 1.0;

        let segment = audio.segment(500, 1500);
        assert!(segment.duration_ms > 0);
        // The marker should not be in the 0.5s-1.5s segment
        // because the marker is at exactly 1.0s which maps to
        // sample index 44100*2 in the original, which becomes
        // index (44100 - 22050)*2 = 44100 in the segment
    }

    #[test]
    fn test_decoded_audio_to_stereo() {
        let mono = DecodedAudio {
            samples: vec![0.5, -0.3, 0.8],
            sample_rate: 44100,
            channels: 1,
            duration_ms: 100,
        };

        let stereo = mono.to_stereo();
        assert_eq!(stereo.channels, 2);
        assert_eq!(stereo.samples.len(), 6);
        assert_eq!(stereo.samples[0], 0.5); // L
        assert_eq!(stereo.samples[1], 0.5); // R
        assert_eq!(stereo.samples[2], -0.3); // L
        assert_eq!(stereo.samples[3], -0.3); // R
    }

    #[test]
    fn test_audio_decoder_new() {
        let decoder = AudioDecoder::new();
        assert!(!decoder.is_open());
        let info = decoder.audio_info();
        assert_eq!(info.sample_rate, 44100);
        assert_eq!(info.channels, 2);
    }
}
