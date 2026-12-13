//! Software video decoder fallback
//!
//! Pure FFmpeg-based software decoder for environments where
//! hardware acceleration is not available or not needed.

#[cfg(feature = "ffmpeg")]
use ffmpeg_next as ffmpeg;

use super::{FrameData, VideoInfo};
#[cfg(feature = "ffmpeg")]
use super::{
    av_time_base_to_ms, display_transform_for_stream, displayed_dimensions, pts_to_ms,
    source_ms_to_av_time_base, start_offset_ms_for, stream_duration_to_ms, DisplayTransform,
};

/// Software-only video decoder using FFmpeg
#[cfg(feature = "ffmpeg")]
pub struct SoftwareDecoder {
    format_context: Option<ffmpeg::format::context::Input>,
    video_stream_index: Option<usize>,
    decoder: Option<ffmpeg::decoder::Video>,
    video_info: Option<VideoInfo>,
    is_open: bool,
    current_position_ms: u64,
    /// Preserve lookahead when selecting the frame active at a timestamp.
    pending_frame: Option<FrameData>,
    /// Last selected frame, kept for nearby forward requests (mirrors
    /// the hardware decoder's streaming cursor): sequential export and
    /// playback requests decode forward instead of reseeking to a
    /// keyframe and discarding up to a whole GOP per frame.
    selected_frame: Option<FrameData>,
    last_frame_request: Option<u64>,
    /// Phase B fix: cache the FFmpeg scaler so we don't recreate it on
    /// every `decode_next_frame()` call. Recreating a scaler per frame
    /// at 30fps = 30 scaler constructions/sec, which is wasteful.
    /// The scaler is invalidated when the input format/dimensions change.
    scaler: Option<ffmpeg::software::scaling::context::Context>,
    /// Cached input format used to detect when the scaler must be rebuilt.
    scaler_src_format: Option<ffmpeg::format::Pixel>,
    scaler_src_width: u32,
    scaler_src_height: u32,
    /// Resolved swscale colour coefficients + range the cached
    /// scaler was configured with (see `color_scaler`): a raw
    /// `Context::get` scaler always assumes BT.601 limited, which
    /// mis-decodes tagged BT.709/full-range sources.
    scaler_coeffs: i32,
    scaler_src_full_range: bool,
    /// Signed start offset in ms (Task A), shared semantics with the
    /// hardware decoder: source_time 0 == first presented frame.
    start_offset_ms: i64,
    /// Display rotation applied to scaled RGBA output (Task B).
    display_transform: DisplayTransform,
    /// Per-clip "interpret footage" overrides (see `color_scaler`).
    interpretation: super::color_scaler::FootageInterpretation,
}

#[cfg(feature = "ffmpeg")]
impl SoftwareDecoder {
    pub fn new() -> Self {
        Self {
            format_context: None,
            video_stream_index: None,
            decoder: None,
            video_info: None,
            is_open: false,
            current_position_ms: 0,
            pending_frame: None,
            selected_frame: None,
            last_frame_request: None,
            scaler: None,
            scaler_src_format: None,
            scaler_src_width: 0,
            scaler_src_height: 0,
            scaler_coeffs: 0,
            scaler_src_full_range: false,
            start_offset_ms: 0,
            display_transform: DisplayTransform::Rot0,
            interpretation: super::color_scaler::FootageInterpretation::default(),
        }
    }

    /// Apply per-clip interpretation overrides. Unlike the hardware
    /// decoder (which caches raw frames), this decoder caches scaled
    /// RGBA, so a change must also drop pending/selected frames.
    pub fn set_interpretation(
        &mut self,
        interpretation: super::color_scaler::FootageInterpretation,
    ) {
        if self.interpretation != interpretation {
            self.interpretation = interpretation;
            self.scaler = None;
            self.scaler_src_format = None;
            self.scaler_src_width = 0;
            self.scaler_src_height = 0;
            self.scaler_coeffs = 0;
            self.scaler_src_full_range = false;
            self.pending_frame = None;
            self.selected_frame = None;
            self.last_frame_request = None;
        }
    }

    /// Manual rotation override wins over container metadata.
    fn effective_display_transform(&self) -> DisplayTransform {
        match self.interpretation.manual_rotation_degrees() {
            Some(90) => DisplayTransform::Clockwise90,
            Some(180) => DisplayTransform::Rot180,
            Some(270) => DisplayTransform::Clockwise270,
            Some(_) => DisplayTransform::Rot0,
            None => self.display_transform,
        }
    }

    /// Open a media file for software decoding
    pub fn open(&mut self, file_path: &str) -> Result<(), String> {
        log::info!("Software decoder opening: {}", file_path);

        let format_context = ffmpeg::format::input(&file_path)
            .map_err(|e| format!("Failed to open '{}': {}", file_path, e))?;

        let video_stream = format_context
            .streams()
            .best(ffmpeg::media::Type::Video)
            .ok_or("No video stream found")?;
        let video_idx = video_stream.index();

        let context = super::software_decoder_context_from_parameters(video_stream.parameters())
            .map_err(|e| format!("Decoder context error: {}", e))?;

        let mut decoder = context
            .decoder()
            .video()
            .map_err(|e| format!("Video decoder error: {}", e))?;
        super::force_software_formats(&mut decoder);

        let frame_rate = video_stream.avg_frame_rate();
        let fps = frame_rate.numerator() as f32 / frame_rate.denominator().max(1) as f32;

        // Task A: source-time basis (shared helpers in decoder/mod.rs,
        // identical to the hardware decoder). av_time_base_to_ms maps
        // AV_NOPTS_VALUE/negative container durations to 0 so the
        // stream-duration fallback below engages.
        let start_offset_ms = start_offset_ms_for(&video_stream, &format_context);
        let display_transform = display_transform_for_stream(&video_stream);
        let (display_width, display_height) =
            displayed_dimensions(decoder.width(), decoder.height(), display_transform);
        if display_transform.degrees_cw() != 0 {
            log::info!(
                "Software decoder: display rotation {}° CW (stored {}x{} presented {}x{})",
                display_transform.degrees_cw(),
                decoder.width(),
                decoder.height(),
                display_width,
                display_height
            );
        }
        let duration_ms = av_time_base_to_ms(format_context.duration());

        let audio_stream = format_context
            .streams()
            .find(|s| s.parameters().medium() == ffmpeg::media::Type::Audio);

        let video_info = VideoInfo {
            width: display_width,
            height: display_height,
            fps,
            duration_ms: if duration_ms > 0 {
                duration_ms
            } else {
                stream_duration_to_ms(
                    video_stream.duration(),
                    video_stream.time_base().numerator() as i64,
                    video_stream.time_base().denominator() as i64,
                )
            },
            codec_name: decoder
                .codec()
                .map(|c| c.name().to_string())
                .unwrap_or_default(),
            bitrate: format_context.bit_rate() as u64,
            has_audio: audio_stream.is_some(),
            audio_codec: audio_stream.as_ref().and_then(|s| {
                let ctx = ffmpeg::codec::context::Context::from_parameters(s.parameters()).ok()?;
                Some(ctx.decoder().audio().ok()?.codec()?.name().to_string())
            }),
            audio_sample_rate: audio_stream.as_ref().and_then(|s| {
                let ctx = ffmpeg::codec::context::Context::from_parameters(s.parameters()).ok()?;
                Some(ctx.decoder().audio().ok()?.rate())
            }),
            audio_channels: audio_stream.as_ref().and_then(|s| {
                let ctx = ffmpeg::codec::context::Context::from_parameters(s.parameters()).ok()?;
                Some(ctx.decoder().audio().ok()?.channels() as u32)
            }),
        };

        log::info!(
            "Software decoder: {}x{} @ {}fps, {}ms, codec: {}",
            video_info.width,
            video_info.height,
            video_info.fps,
            video_info.duration_ms,
            video_info.codec_name
        );

        self.format_context = Some(format_context);
        self.video_stream_index = Some(video_idx);
        self.decoder = Some(decoder);
        self.video_info = Some(video_info);
        self.is_open = true;
        self.pending_frame = None;
        self.selected_frame = None;
        self.last_frame_request = None;
        // Invalidate any cached scaler from a previously-opened file.
        self.scaler = None;
        self.scaler_src_format = None;
        self.scaler_src_width = 0;
        self.scaler_src_height = 0;
        self.scaler_coeffs = 0;
        self.scaler_src_full_range = false;
        self.start_offset_ms = start_offset_ms;
        self.display_transform = display_transform;

        Ok(())
    }

    /// Return a scaler suitable for the decoded frame's format,
    /// dimensions AND colour tags, rebuilding it only when any of
    /// those change. Phase B optimization: avoids creating a fresh
    /// scaler per frame. Colour tags come from the decoded frame
    /// itself (authoritative over the decoder context), resolved
    /// through `color_scaler` — see that module for why a raw
    /// `Context::get` scaler (always BT.601 limited) is wrong for
    /// tagged BT.709 / full-range sources.
    fn scaler_for_decoded_frame(
        &mut self,
        frame: &ffmpeg::util::frame::Video,
    ) -> Result<&mut ffmpeg::software::scaling::context::Context, String> {
        let src_format = frame.format();
        let src_width = frame.width();
        let src_height = frame.height();
        let (coeffs, src_full) = super::color_scaler::resolve_for_frame_with_override(
            frame.color_space(),
            frame.color_range(),
            src_format,
            src_height,
            &self.interpretation,
        );

        let needs_rebuild = self.scaler.is_none()
            || self.scaler_src_format != Some(src_format)
            || self.scaler_src_width != src_width
            || self.scaler_src_height != src_height
            || self.scaler_coeffs != coeffs
            || self.scaler_src_full_range != src_full;

        if needs_rebuild {
            let mut new_scaler = ffmpeg::software::scaling::context::Context::get(
                src_format,
                src_width,
                src_height,
                ffmpeg::format::Pixel::RGBA,
                src_width,
                src_height,
                ffmpeg::software::scaling::Flags::BILINEAR,
            )
            .map_err(|e| format!("Scaler error: {}", e))?;
            super::color_scaler::configure_scaler(
                &mut new_scaler,
                coeffs,
                src_full,
                coeffs,
                true,
            );
            self.scaler = Some(new_scaler);
            self.scaler_src_format = Some(src_format);
            self.scaler_src_width = src_width;
            self.scaler_src_height = src_height;
            self.scaler_coeffs = coeffs;
            self.scaler_src_full_range = src_full;
        }

        Ok(self.scaler.as_mut().expect("scaler was just initialized"))
    }

    /// Seek to a specific timestamp in milliseconds
    pub fn seek_to(&mut self, time_ms: u64) -> Result<(), String> {
        let format_context = self.format_context.as_mut().ok_or("Not open")?;
        // Input::seek takes absolute AV_TIME_BASE units (stream -1);
        // convert from the source-time basis with the Task A offset.
        let target = source_ms_to_av_time_base(time_ms, self.start_offset_ms);
        format_context
            .seek(target, ..target)
            .map_err(|e| format!("Seek failed: {}", e))?;

        self.current_position_ms = time_ms;
        self.pending_frame = None;
        self.selected_frame = None;
        self.last_frame_request = None;
        // Flush the decoder after seeking
        if let Some(decoder) = &mut self.decoder {
            decoder.flush();
        }

        Ok(())
    }

    /// Decode the next available frame
    pub fn decode_next_frame(&mut self) -> Result<Option<FrameData>, String> {
        if !self.is_open {
            return Err("Decoder not open".to_string());
        }
        if let Some(frame) = self.pending_frame.take() {
            self.current_position_ms = frame.timestamp_ms;
            return Ok(Some(frame));
        }
        let video_idx = self.video_stream_index.ok_or("No video stream")?;
        let tb = self
            .format_context
            .as_ref()
            .ok_or("Not open")?
            .stream(video_idx)
            .ok_or("Stream not found")?
            .time_base();
        let mut decoded = ffmpeg::util::frame::Video::empty();
        let mut scaled = ffmpeg::util::frame::Video::empty();
        // Always drain available frames before feeding another packet, and
        // send EOF to recover delayed B-frames at the end of a normal GOP.
        loop {
            match self
                .decoder
                .as_mut()
                .ok_or("No decoder")?
                .receive_frame(&mut decoded)
            {
                Ok(()) => break,
                Err(ffmpeg::Error::Eof) => return Ok(None),
                Err(ffmpeg::Error::Other {
                    errno: ffmpeg::sys::EAGAIN,
                }) => {}
                Err(error) => return Err(format!("Receive frame error: {}", error)),
            }
            let packet = self
                .format_context
                .as_mut()
                .ok_or("Not open")?
                .packets()
                .find(|(stream, _)| stream.index() == video_idx)
                .map(|(_, packet)| packet);
            let decoder = self.decoder.as_mut().ok_or("No decoder")?;
            match packet {
                Some(packet) => decoder
                    .send_packet(&packet)
                    .map_err(|e| format!("Send packet error: {}", e))?,
                None => decoder
                    .send_eof()
                    .map_err(|e| format!("Drain decoder error: {}", e))?,
            }
        }
        // timestamp() is best_effort_timestamp (presentation order);
        // shift into the source-time basis (Task A).
        let pts = decoded
            .timestamp()
            .or(decoded.pts())
            .ok_or("Decoded frame has no timestamp")?;
        let pts_ms = pts_to_ms(
            pts,
            tb.numerator() as i64,
            tb.denominator() as i64,
            self.start_offset_ms,
        );
        self.scaler_for_decoded_frame(&decoded)?
            .run(&decoded, &mut scaled)
            .map_err(|e| format!("Scale error: {}", e))?;
        self.current_position_ms = pts_ms;
        let mut frame = FrameData::with_pool(scaled.width(), scaled.height());
        frame.truncate_to_frame_size();
        let row_bytes = scaled.width() as usize * 4;
        for row in 0..scaled.height() as usize {
            let source = row * scaled.stride(0);
            let destination = row * row_bytes;
            frame.data[destination..destination + row_bytes]
                .copy_from_slice(&scaled.data(0)[source..source + row_bytes]);
        }
        // Task B: rotate the scaled RGBA copy (scaler stays unrotated).
        // A clip's manual rotation override replaces the container
        // transform (manual wins — never both).
        frame.apply_display_transform(self.effective_display_transform());
        frame.timestamp_ms = self.current_position_ms;
        frame.is_keyframe = decoded.is_key();
        Ok(Some(frame))
    }

    /// Decode a frame at a specific timestamp. Nearby forward
    /// requests continue from the streaming cursor (like the hardware
    /// decoder) instead of reseeking to a keyframe and discarding up
    /// to a GOP of frames — the dominant cost when exporting
    /// sequentially. Backward or large jumps reseek.
    pub fn decode_frame_at(&mut self, time_ms: u64) -> Result<FrameData, String> {
        let previous_request = self.last_frame_request.take();
        let continue_forward = previous_request
            .is_some_and(|previous| time_ms >= previous && time_ms - previous <= 1000);
        if !continue_forward {
            self.selected_frame = None;
            self.seek_to(time_ms)?;
        }

        let mut selected = self.selected_frame.take();
        while selected.as_ref().is_none_or(|f| f.timestamp_ms < time_ms) {
            let Some(frame) = self.decode_next_frame()? else {
                break;
            };
            if frame.timestamp_ms > time_ms && selected.is_some() {
                self.pending_frame = Some(frame);
                break;
            }
            selected = Some(frame);
        }
        let frame = selected.ok_or_else(|| format!("No frame found at {}ms", time_ms))?;
        self.current_position_ms = frame.timestamp_ms;
        self.selected_frame = Some(frame.clone());
        self.last_frame_request = Some(time_ms);
        Ok(frame)
    }

    /// Get the current position in milliseconds
    pub fn current_position(&self) -> u64 {
        self.current_position_ms
    }

    /// Get video info
    pub fn get_video_info(&self) -> Option<&VideoInfo> {
        self.video_info.as_ref()
    }

    /// Close the decoder
    pub fn close(&mut self) {
        self.format_context = None;
        self.video_stream_index = None;
        self.decoder = None;
        self.video_info = None;
        self.is_open = false;
        self.pending_frame = None;
        // Phase B: drop cached scaler along with the decoder.
        self.scaler = None;
        self.scaler_src_format = None;
        self.scaler_src_width = 0;
        self.scaler_src_height = 0;
        self.scaler_coeffs = 0;
        self.scaler_src_full_range = false;
        self.start_offset_ms = 0;
        self.display_transform = DisplayTransform::Rot0;
        log::info!("Software decoder closed");
    }
}

#[cfg(feature = "ffmpeg")]
impl Drop for SoftwareDecoder {
    fn drop(&mut self) {
        if self.is_open {
            self.close();
        }
    }
}

// SAFETY: Same rationale as HardwareDecoder - FFmpeg contexts are not
// thread-safe. Send allows moving between threads, but Sync is intentionally
// omitted to prevent shared concurrent access.
#[cfg(feature = "ffmpeg")]
unsafe impl Send for SoftwareDecoder {}

// ─── Stub implementation when FFmpeg is not available ──────────────────────────

#[cfg(not(feature = "ffmpeg"))]
pub struct SoftwareDecoder;

#[cfg(not(feature = "ffmpeg"))]
impl SoftwareDecoder {
    pub fn new() -> Self {
        Self
    }

    pub fn open(&mut self, _file_path: &str) -> Result<(), String> {
        Err("FFmpeg is not available. Enable the 'ffmpeg' feature.".to_string())
    }

    pub fn seek_to(&mut self, _time_ms: u64) -> Result<(), String> {
        Err("FFmpeg is not available. Enable the 'ffmpeg' feature.".to_string())
    }

    pub fn decode_next_frame(&mut self) -> Result<Option<FrameData>, String> {
        Err("FFmpeg is not available. Enable the 'ffmpeg' feature.".to_string())
    }

    pub fn decode_frame_at(&mut self, _time_ms: u64) -> Result<FrameData, String> {
        Err("FFmpeg is not available. Enable the 'ffmpeg' feature.".to_string())
    }

    pub fn current_position(&self) -> u64 {
        0
    }

    pub fn get_video_info(&self) -> Option<&VideoInfo> {
        None
    }

    pub fn close(&mut self) {}

    pub fn set_interpretation(
        &mut self,
        _interpretation: super::color_scaler::FootageInterpretation,
    ) {
    }
}
