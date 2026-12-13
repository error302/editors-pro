//! Hardware-accelerated video decoder
//!
//! Uses FFmpeg for decoding with hardware acceleration support.
//! On Android, this will integrate MediaCodec via NDK for optimal performance.
//! Falls back to software decoding when hardware acceleration is unavailable.

#[cfg(feature = "ffmpeg")]
use ffmpeg_next as ffmpeg;
#[cfg(feature = "ffmpeg")]
use std::sync::atomic::{AtomicBool, Ordering};

use super::{FrameData, VideoInfo};
#[cfg(feature = "ffmpeg")]
use super::{
    display_transform_for_stream, displayed_dimensions, source_ms_to_av_time_base, pts_to_ms,
    start_offset_ms_for, stream_duration_to_ms, av_time_base_to_ms, DisplayTransform,
};

/// Hardware-accelerated video decoder using FFmpeg
#[cfg(feature = "ffmpeg")]
pub struct HardwareDecoder {
    format_context: Option<ffmpeg::format::context::Input>,
    video_stream_index: Option<usize>,
    audio_stream_index: Option<usize>,
    decoder: Option<ffmpeg::decoder::Video>,
    video_info: Option<VideoInfo>,
    is_open: bool,
    last_frame_request: Option<u64>,
    selected_frame: Option<(i64, ffmpeg::util::frame::Video)>,
    next_frame: Option<(i64, ffmpeg::util::frame::Video)>,
    /// Tracks whether a decode operation is in progress to prevent
    /// concurrent access to FFmpeg contexts. This is a runtime check
    /// that complements the compile-time &mut self exclusivity.
    decoding_in_progress: AtomicBool,
    /// Phase B fix: cached scaler, rebuilt only when source format/dims change.
    scaler: Option<ffmpeg::software::scaling::context::Context>,
    scaler_src_format: Option<ffmpeg::format::Pixel>,
    scaler_src_width: u32,
    scaler_src_height: u32,
    /// Colour config the cached scaler was built with (see
    /// `color_scaler`): raw scalers assume BT.601 limited, which
    /// mis-decodes tagged BT.709 / full-range sources.
    scaler_coeffs: i32,
    scaler_src_full_range: bool,
    /// Per-clip "interpret footage" overrides (see `color_scaler`):
    /// forced matrix/range win over frame tags in the scaler.
    /// Set by the api layer from the clip before each decode.
    interpretation: super::color_scaler::FootageInterpretation,
    /// Reused swscale output frame. `scaling::Context::run` only allocates
    /// a buffer when the output frame is empty, so keeping the frame
    /// across calls avoids an (~8 MB at 1080p) alloc/free per decoded
    /// frame. Reuse is safe here (unlike the encoder path) because the
    /// pixels are copied into the returned pooled `FrameData` before the
    /// next call can overwrite this frame. Dimensions are re-checked
    /// against the selected frame before every reuse.
    scaled_frame: Option<ffmpeg::util::frame::Video>,
    /// Signed container/stream start offset in ms (Task A): frame
    /// pts are shifted by this so source_time 0 == first presented
    /// frame even for files with nonzero start_time/edit lists.
    start_offset_ms: i64,
    /// Display-matrix/legacy-tag rotation applied to scaled RGBA
    /// output (Task B); scaler stays unrotated.
    display_transform: DisplayTransform,
    /// Task C: whether the live decoder is a MediaCodec byte-buffer
    /// decoder (Android only; false on software fallback).
    #[cfg(target_os = "android")]
    mediacodec_active: bool,
}

/// Task C: log the MediaCodec→software fallback at most once per process.
#[cfg(all(feature = "ffmpeg", target_os = "android"))]
static MEDIACODEC_FALLBACK_WARNED: AtomicBool = AtomicBool::new(false);

/// Task C: get_format callback accepting AV_PIX_FMT_MEDIACODEC (the
/// only format the mediacodec decoders offer; without a surface they
/// still deliver CPU byte-buffer frames — see
/// `try_build_mediacodec_context`).
#[cfg(all(feature = "ffmpeg", target_os = "android"))]
unsafe extern "C" fn mediacodec_get_format(
    _ctx: *mut ffmpeg::sys::AVCodecContext,
    formats: *const ffmpeg::sys::AVPixelFormat,
) -> ffmpeg::sys::AVPixelFormat {
    use ffmpeg::sys::AVPixelFormat::*;
    let mut first = AV_PIX_FMT_NONE;
    let mut current = formats;
    // SAFETY: `formats` is the NONE-terminated list libavcodec
    // passes to get_format callbacks.
    while !current.is_null() && unsafe { *current } != AV_PIX_FMT_NONE {
        let format = unsafe { *current };
        if first == AV_PIX_FMT_NONE {
            first = format;
        }
        if format == AV_PIX_FMT_MEDIACODEC {
            return format;
        }
        current = unsafe { current.add(1) };
    }
    first
}

#[cfg(feature = "ffmpeg")]
impl HardwareDecoder {
    /// Create a new decoder instance
    pub fn new() -> Self {
        Self {
            format_context: None,
            video_stream_index: None,
            audio_stream_index: None,
            decoder: None,
            video_info: None,
            is_open: false,
            last_frame_request: None,
            selected_frame: None,
            next_frame: None,
            decoding_in_progress: AtomicBool::new(false),
            scaler: None,
            scaler_src_format: None,
            scaler_src_width: 0,
            scaler_src_height: 0,
            scaler_coeffs: 0,
            scaler_src_full_range: false,
            interpretation: super::color_scaler::FootageInterpretation::default(),
            scaled_frame: None,
            start_offset_ms: 0,
            display_transform: DisplayTransform::Rot0,
            #[cfg(target_os = "android")]
            mediacodec_active: false,
        }
    }

    /// Apply per-clip "interpret footage" overrides (api layer sets
    /// these from the clip before each decode). A change invalidates
    /// the cached scaler; cached raw frames re-scale under the new
    /// policy, and a manual rotation replaces the container display
    /// transform (see `effective_display_transform`).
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
        }
    }

    /// Rotation actually applied to scaled output: the clip's manual
    /// override wins over container metadata (Task B transform).
    fn effective_display_transform(&self) -> DisplayTransform {
        match self.interpretation.manual_rotation_degrees() {
            Some(90) => DisplayTransform::Clockwise90,
            Some(180) => DisplayTransform::Rot180,
            Some(270) => DisplayTransform::Clockwise270,
            Some(_) => DisplayTransform::Rot0,
            None => self.display_transform,
        }
    }

    /// Open a media file and prepare for decoding
    pub fn open(&mut self, file_path: &str) -> Result<(), String> {
        log::info!("Opening media file: {}", file_path);

        let format_context = ffmpeg::format::input(&file_path)
            .map_err(|e| format!("Failed to open file '{}': {}", file_path, e))?;

        // Find the best video stream
        let video_stream = format_context
            .streams()
            .best(ffmpeg::media::Type::Video)
            .ok_or_else(|| "No video stream found".to_string())?;
        let video_stream_index = video_stream.index();

        // Find audio stream if present
        let audio_stream_index = format_context
            .streams()
            .find(|s| s.parameters().medium() == ffmpeg::media::Type::Audio)
            .map(|s| s.index());

        // Create the decoder context from stream parameters. On
        // Android this first tries the MediaCodec decoder
        // (`h264_mediacodec` etc., Task C spike); `open_decoder_context`
        // encapsulates the software fallback and threading policy.
        let (context, mediacodec_engaged) =
            self.open_decoder_context(video_stream.parameters())?;
        log::debug!("HardwareDecoder context ready (mediacodec={})", mediacodec_engaged);

        let mut decoder = context
            .decoder()
            .video()
            .map_err(|e| format!("Failed to create video decoder: {}", e))?;
        // Software contexts must not negotiate hwaccel pixel formats
        // (no hwdevice is attached; AV1 on D3D11VA builds hard-fails
        // instead of falling back). The MediaCodec context installs
        // its own get_format and is left alone.
        if !mediacodec_engaged {
            super::force_software_formats(&mut decoder);
        }

        // Extract video information
        let codec_name = decoder
            .codec()
            .map(|c| c.name().to_string())
            .unwrap_or_default();
        let frame_rate = video_stream.avg_frame_rate();
        let fps = (frame_rate.numerator() as f32) / (frame_rate.denominator().max(1) as f32);

        // Task A: source-time basis. The stream start_time (or the
        // container's) is the offset subtracted from every frame pts,
        // so source_time 0 is the first presented frame even when the
        // container starts at a nonzero timestamp (TS PCR offsets,
        // -itsoffset muxes, edit lists).
        let start_offset_ms = start_offset_ms_for(&video_stream, &format_context);
        // Task B: display rotation from the display matrix (preferred)
        // or the legacy "rotate" tag. VideoInfo reports DISPLAYED
        // dimensions; pixels are rotated after scaling (see
        // decode_frame_at_inner).
        let display_transform = display_transform_for_stream(&video_stream);
        let (display_width, display_height) =
            displayed_dimensions(decoder.width(), decoder.height(), display_transform);
        if display_transform.degrees_cw() != 0 {
            log::info!(
                "Display rotation {}° CW (stored {}x{} presented {}x{})",
                display_transform.degrees_cw(),
                decoder.width(),
                decoder.height(),
                display_width,
                display_height
            );
        }

        // Container duration is already a length in AV_TIME_BASE
        // units; av_time_base_to_ms maps AV_NOPTS_VALUE/negative to 0
        // so the stream-duration fallback below engages.
        let duration_ms = av_time_base_to_ms(format_context.duration());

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
            codec_name,
            bitrate: format_context.bit_rate() as u64,
            has_audio: audio_stream_index.is_some(),
            audio_codec: None,
            audio_sample_rate: None,
            audio_channels: None,
        };

        log::info!(
            "Video info: {}x{} @ {}fps, duration: {}ms, codec: {}",
            video_info.width,
            video_info.height,
            video_info.fps,
            video_info.duration_ms,
            video_info.codec_name
        );

        self.format_context = Some(format_context);
        self.video_stream_index = Some(video_stream_index);
        self.audio_stream_index = audio_stream_index;
        self.decoder = Some(decoder);
        self.video_info = Some(video_info);
        self.is_open = true;
        self.last_frame_request = None;
        self.selected_frame = None;
        self.next_frame = None;
        // Phase B: invalidate any cached scaler when opening a new file.
        self.scaler = None;
        self.scaler_src_format = None;
        self.scaler_src_width = 0;
        self.scaler_src_height = 0;
        self.scaler_coeffs = 0;
        self.scaler_src_full_range = false;
        self.scaled_frame = None;
        self.start_offset_ms = start_offset_ms;
        self.display_transform = display_transform;

        // Task C (Android): prove the MediaCodec path actually
        // produces a CPU frame before any caller depends on it; on
        // any failure rebuild the software decoder here (open()
        // stays successful) instead of failing the first decode.
        #[cfg(target_os = "android")]
        {
            self.mediacodec_active = mediacodec_engaged;
            if mediacodec_engaged {
                self.prime_mediacodec_or_fallback(video_stream_index)?;
            }
        }

        Ok(())
    }

    /// Build the decoder context for `open`. On Android, first try
    /// the MediaCodec hardware decoder (Task C); returns
    /// `(context, mediacodec_engaged)`. The software path sets frame
    /// threading (libavcodec defaults to one thread, the 1080p
    /// export bottleneck; count=0 lets libavcodec pick, output order
    /// preserved, and `receive_video_frame` drains delayed frames).
    /// MediaCodec decoders do not accept frame threading, so the
    /// engaged path leaves threading at the default.
    /// Software decoder context with frame threading (see above).
    fn software_decoder_context(
        params: ffmpeg::codec::Parameters,
    ) -> Result<ffmpeg::codec::context::Context, String> {
        // AV1 selects libdav1d when available (native is hwaccel-only
        // in FFmpeg 7.1); get_format is installed pre-open inside.
        let mut context = super::software_decoder_context_from_parameters(params)?;
        context.set_threading(ffmpeg::threading::Config {
            kind: ffmpeg::threading::Type::Frame,
            count: 0,
            ..Default::default()
        });
        Ok(context)
    }

    #[cfg(not(target_os = "android"))]
    fn open_decoder_context(
        &self,
        params: ffmpeg::codec::Parameters,
    ) -> Result<(ffmpeg::codec::context::Context, bool), String> {
        Ok((Self::software_decoder_context(params)?, false))
    }

    #[cfg(target_os = "android")]
    fn open_decoder_context(
        &self,
        params: ffmpeg::codec::Parameters,
    ) -> Result<(ffmpeg::codec::context::Context, bool), String> {
        if let Some(context) = self.try_build_mediacodec_context(&params) {
            return Ok((context, true));
        }
        Ok((Self::software_decoder_context(params)?, false))
    }

    /// Task C spike: build a MediaCodec decoder context, or None to
    /// fall back to software.
    ///
    /// How MediaCodec decoding works in the bundled FFmpeg 7.1.5
    /// (libavcodec/mediacodecdec*.c): the `*_mediacodec` decoders
    /// negotiate AV_PIX_FMT_MEDIACODEC via get_format. With a Surface
    /// (hw_device_ctx native_window or user surface) frames stay on
    /// the Surface as AV_PIX_FMT_MEDIACODEC — and the mediacodec
    /// hwcontext implements NO frames transfer/map callback, so
    /// `av_hwframe_transfer_data` to CPU cannot work for it. Without
    /// a surface the same decoder configures AMediaCodec in
    /// byte-buffer mode and wraps output buffers as ordinary CPU
    /// frames (YUV420P/NV12 via `mediacodec_wrap_sw_video_buffer`),
    /// which is exactly what our scaler consumes. So: swap the codec,
    /// accept AV_PIX_FMT_MEDIACODEC in get_format, attach NO hw
    /// device (no surface), and let `prime_mediacodec_or_fallback`
    /// prove a CPU frame comes out before this path is trusted.
    #[cfg(target_os = "android")]
    fn try_build_mediacodec_context(
        &self,
        params: &ffmpeg::codec::Parameters,
    ) -> Option<ffmpeg::codec::context::Context> {
        let name = match params.id() {
            ffmpeg::codec::Id::H264 => "h264_mediacodec",
            ffmpeg::codec::Id::HEVC => "hevc_mediacodec",
            ffmpeg::codec::Id::VP8 => "vp8_mediacodec",
            ffmpeg::codec::Id::VP9 => "vp9_mediacodec",
            ffmpeg::codec::Id::AV1 => "av1_mediacodec",
            _ => return None,
        };
        let codec = ffmpeg::decoder::find_by_name(name)?;
        let mut context = ffmpeg::codec::context::Context::new_with_codec(codec);
        context.set_parameters(params.clone()).ok()?;
        // SAFETY: context is a live AVCodecContext owned by `context`;
        // installing a plain function pointer get_format is the
        // documented negotiation hook (the mediacodec decoder offers
        // only AV_PIX_FMT_MEDIACODEC).
        unsafe {
            (*context.as_mut_ptr()).get_format = Some(mediacodec_get_format);
        }
        log::info!("Task C: MediaCodec decoder context built for '{}'", name);
        Some(context)
    }

    /// Task C: decode one real frame at open to prove byte-buffer
    /// MediaCodec output works on this device/file; on ANY failure
    /// (EOF, decode error, surface-format frame) rebuild the software
    /// decoder so open() still succeeds. Either way the demuxer is
    /// seeked back to source_time 0 and flushed. NOTE: priming feeds
    /// packets until the first frame or EOF; a pathological codec
    /// stall relies on libavcodec's internal dequeue timeouts —
    /// device validation still needed.
    #[cfg(target_os = "android")]
    fn prime_mediacodec_or_fallback(&mut self, video_idx: usize) -> Result<(), String> {
        let time_base = self
            .format_context
            .as_ref()
            .ok_or("No format context")?
            .stream(video_idx)
            .ok_or("Video stream not found")?
            .time_base();
        let primed = match self.receive_video_frame(video_idx, time_base) {
            Ok(Some((_, frame))) => {
                frame.format() != ffmpeg::format::Pixel::MEDIACODEC
            }
            _ => false,
        };
        if primed {
            log::info!("Task C: MediaCodec byte-buffer decode primed OK");
        } else {
            if !MEDIACODEC_FALLBACK_WARNED.swap(true, Ordering::AcqRel) {
                log::warn!(
                    "Task C: MediaCodec decode did not produce a CPU frame at open; \
                     falling back to software decode"
                );
            }
            self.mediacodec_active = false;
            let params = self
                .format_context
                .as_ref()
                .ok_or("No format context")?
                .stream(video_idx)
                .ok_or("Video stream not found")?
                .parameters();
            let context = Self::software_decoder_context(params)?;
            self.decoder = Some(
                context
                    .decoder()
                    .video()
                    .map_err(|e| format!("Fallback video decoder: {}", e))?,
            );
        }
        // Reset to source_time 0 regardless of priming outcome.
        let target = source_ms_to_av_time_base(0, self.start_offset_ms);
        self.format_context
            .as_mut()
            .ok_or("No format context")?
            .seek(target, ..target)
            .map_err(|e| format!("Post-prime seek failed: {}", e))?;
        if let Some(decoder) = &mut self.decoder {
            decoder.flush();
        }
        self.selected_frame = None;
        self.next_frame = None;
        self.last_frame_request = None;
        Ok(())
    }

    /// Return a scaler suitable for the selected frame's format,
    /// dimensions AND colour tags, rebuilding it only when any of
    /// those change. Phase B optimization: avoids creating a fresh
    /// scaler per frame. Tags come from the frame itself via
    /// `color_scaler` (a raw `Context::get` scaler always assumes
    /// BT.601 limited and mis-decodes tagged BT.709/full-range
    /// sources).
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
            .map_err(|e| format!("Failed to create scaler: {}", e))?;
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

    /// Get video information for the currently opened file
    pub fn get_video_info(&self) -> Option<&VideoInfo> {
        self.video_info.as_ref()
    }

    /// Get the duration in milliseconds
    pub fn get_duration(&self) -> u64 {
        self.video_info.as_ref().map(|i| i.duration_ms).unwrap_or(0)
    }

    /// Decode a single frame at the specified timestamp
    pub fn decode_frame_at(&mut self, time_ms: u64) -> Result<FrameData, String> {
        if !self.is_open {
            return Err("Decoder is not open".to_string());
        }

        // Runtime assertion: prevent concurrent decode operations.
        // While &mut self ensures exclusive access at compile time within
        // a single thread, the unsafe Send impl allows the decoder to be
        // moved between threads. This assertion catches accidental concurrent
        // use if the decoder is shared across threads (e.g., via Arc).
        assert!(
            !self.decoding_in_progress.swap(true, Ordering::Acquire),
            "HardwareDecoder: concurrent decode detected — FFmpeg contexts are not thread-safe"
        );

        let result = self.decode_frame_at_inner(time_ms);

        self.decoding_in_progress.store(false, Ordering::Release);
        result
    }

    /// Inner decode implementation (called after concurrency guard)
    fn decode_frame_at_inner(&mut self, time_ms: u64) -> Result<FrameData, String> {
        let video_idx = self.video_stream_index.ok_or("No video stream index")?;
        let time_base = self
            .format_context
            .as_ref()
            .ok_or("No format context")?
            .stream(video_idx)
            .ok_or("Video stream not found")?
            .time_base();
        // Keep the decoder cursor for nearby forward requests during playback.
        // A backward request, large jump or failed request starts a fresh seek.
        let previous_request = self.last_frame_request.take();
        let continue_forward = previous_request.is_some_and(|previous| {
            time_ms >= previous && time_ms - previous <= 1000
        });
        if !continue_forward {
            self.selected_frame = None;
            self.next_frame = None;
            // Input::seek takes absolute AV_TIME_BASE units (stream
            // -1); convert from the source-time basis with the same
            // start offset used for frame timestamps (Task A).
            let target = source_ms_to_av_time_base(time_ms, self.start_offset_ms);
            self.format_context
                .as_mut()
                .ok_or("No format context")?
                .seek(target, ..target)
                .map_err(|e| format!("Seek failed: {}", e))?;
            self.decoder.as_mut().ok_or("No decoder")?.flush();
        }

        let target_ms = time_ms.min(i64::MAX as u64) as i64;
        let mut selected = self.selected_frame.take();
        while selected
            .as_ref()
            .is_none_or(|(timestamp, _)| *timestamp < target_ms)
        {
            let next = match self.next_frame.take() {
                Some(frame) => Some(frame),
                None => self.receive_video_frame(video_idx, time_base)?,
            };
            let Some((timestamp, frame)) = next else { break };
            if timestamp > target_ms && selected.is_some() {
                self.next_frame = Some((timestamp, frame));
                break;
            }
            selected = Some((timestamp, frame));
        }
        let (pts_ms, selected) = selected.ok_or("No frame found at the specified timestamp")?;
        // Reuse the previous scale output when its dimensions still match
        // the scaler output (source dimensions): `run` only allocates for
        // an empty frame, so this avoids a large alloc/free per frame.
        let mut frame = self
            .scaled_frame
            .take()
            .unwrap_or_else(ffmpeg::util::frame::Video::empty);
        // SAFETY: `frame` is an owned, valid AVFrame; `is_empty` only
        // checks whether its first data plane is null (same check
        // `scaling::Context::run` performs internally).
        let frame_is_empty = unsafe { frame.is_empty() };
        if !frame_is_empty
            && (frame.width() != selected.width() || frame.height() != selected.height())
        {
            frame = ffmpeg::util::frame::Video::empty();
        }
        self.scaler_for_decoded_frame(&selected)?
            .run(&selected, &mut frame)
            .map_err(|e| format!("Scale failed: {}", e))?;
        let mut out_frame = FrameData::with_pool(frame.width(), frame.height());
        out_frame.truncate_to_frame_size();
        let row_bytes = frame.width() as usize * 4;
        if frame.stride(0) == row_bytes {
            // Tight rows (the common aligned-linesize case): one memcpy
            // instead of one per row.
            let needed = row_bytes * frame.height() as usize;
            out_frame.data[..needed].copy_from_slice(&frame.data(0)[..needed]);
        } else {
            for row in 0..frame.height() as usize {
                let source = row * frame.stride(0);
                let destination = row * row_bytes;
                out_frame.data[destination..destination + row_bytes]
                    .copy_from_slice(&frame.data(0)[source..source + row_bytes]);
            }
        }
        // Task B: rotate the scaled RGBA copy (scaler stays unrotated).
        // A clip's manual rotation override replaces the container
        // transform (manual wins — never both).
        out_frame.apply_display_transform(self.effective_display_transform());
        out_frame.timestamp_ms = pts_ms.max(0) as u64;
        out_frame.is_keyframe = selected.is_key();
        self.scaled_frame = Some(frame);
        self.selected_frame = Some((pts_ms, selected));
        self.last_frame_request = Some(time_ms);
        Ok(out_frame)
    }

    fn receive_video_frame(
        &mut self,
        video_idx: usize,
        time_base: ffmpeg::Rational,
    ) -> Result<Option<(i64, ffmpeg::util::frame::Video)>, String> {
        let mut frame = ffmpeg::util::frame::Video::empty();
        loop {
            match self.decoder.as_mut().ok_or("No decoder")?.receive_frame(&mut frame) {
                Ok(()) => {
                    // timestamp() is best_effort_timestamp (presentation
                    // order, B-frames already reordered by the decoder);
                    // shift into the source-time basis (Task A).
                    let pts = frame.timestamp().or(frame.pts())
                        .ok_or("Decoded frame has no timestamp")?;
                    let timestamp = pts_to_ms(
                        pts,
                        time_base.numerator() as i64,
                        time_base.denominator() as i64,
                        self.start_offset_ms,
                    ) as i64;
                    return Ok(Some((timestamp, frame)));
                }
                Err(ffmpeg::Error::Eof) => return Ok(None),
                Err(ffmpeg::Error::Other { errno: ffmpeg::sys::EAGAIN }) => {}
                Err(error) => return Err(format!("Receive frame failed: {}", error)),
            }
            let packet = self.format_context.as_mut().ok_or("No format context")?
                .packets()
                .find(|(stream, _)| stream.index() == video_idx)
                .map(|(_, packet)| packet);
            let decoder = self.decoder.as_mut().ok_or("No decoder")?;
            match packet {
                Some(packet) => decoder.send_packet(&packet)
                    .map_err(|e| format!("Send packet failed: {}", e))?,
                None => decoder.send_eof()
                    .map_err(|e| format!("Drain decoder failed: {}", e))?,
            }
        }
    }

    /// Generate thumbnail images at regular intervals
    pub fn generate_thumbnails(&mut self, count: u32) -> Result<Vec<FrameData>, String> {
        if !self.is_open {
            return Err("Decoder is not open".to_string());
        }

        let duration = self.get_duration();
        if duration == 0 || count == 0 {
            return Err("Invalid duration or count for thumbnail generation".to_string());
        }

        let mut thumbnails = Vec::with_capacity(count as usize);
        let interval = duration / (count as u64 + 1);

        for i in 1..=count {
            let time_ms = interval * i as u64;
            match self.decode_frame_at(time_ms) {
                Ok(frame) => thumbnails.push(frame),
                Err(e) => {
                    log::warn!("Failed to generate thumbnail at {}ms: {}", time_ms, e);
                    thumbnails.push(FrameData::blank(
                        self.video_info.as_ref().map(|i| i.width).unwrap_or(1920),
                        self.video_info.as_ref().map(|i| i.height).unwrap_or(1080),
                    ));
                }
            }
        }

        Ok(thumbnails)
    }

    /// Close the decoder and release resources
    pub fn close(&mut self) {
        self.format_context = None;
        self.video_stream_index = None;
        self.audio_stream_index = None;
        self.decoder = None;
        self.video_info = None;
        self.is_open = false;
        self.last_frame_request = None;
        self.selected_frame = None;
        self.next_frame = None;
        // Phase B: drop cached scaler.
        self.scaler = None;
        self.scaler_src_format = None;
        self.scaler_src_width = 0;
        self.scaler_src_height = 0;
        self.scaler_coeffs = 0;
        self.scaler_src_full_range = false;
        self.scaled_frame = None;
        self.start_offset_ms = 0;
        self.display_transform = DisplayTransform::Rot0;
        #[cfg(target_os = "android")]
        {
            self.mediacodec_active = false;
        }
        log::info!("Decoder closed");
    }
}

#[cfg(feature = "ffmpeg")]
impl Drop for HardwareDecoder {
    fn drop(&mut self) {
        if self.is_open {
            self.close();
        }
    }
}

// SAFETY: HardwareDecoder is NOT thread-safe because FFmpeg's AVFormatContext
// and AVCodecContext are not safe for concurrent access. We implement Send
// (but NOT Sync) to allow moving the decoder between threads, which is safe
// as long as only one thread accesses it at a time.
//
// The EditorsProEngine holds the decoder behind &mut self, ensuring
// exclusive access at the API level. Additionally, the `decoding_in_progress`
// AtomicBool provides a runtime guard against accidental concurrent use if
// the decoder is moved across threads and accessed via shared references.
//
// NOTE: We intentionally do NOT implement Sync for HardwareDecoder.
// If true thread-safe decoding is needed in the future, the recommended
// approach is to spawn a dedicated decode thread and communicate via channels,
// which avoids the need for unsafe Send/Sync entirely.
#[cfg(feature = "ffmpeg")]
unsafe impl Send for HardwareDecoder {}

// ─── Stub implementation when FFmpeg is not available ──────────────────────────

#[cfg(not(feature = "ffmpeg"))]
pub struct HardwareDecoder;

#[cfg(not(feature = "ffmpeg"))]
impl HardwareDecoder {
    pub fn new() -> Self {
        Self
    }

    pub fn open(&mut self, _file_path: &str) -> Result<(), String> {
        Err("FFmpeg is not available. Enable the 'ffmpeg' feature.".to_string())
    }

    pub fn get_video_info(&self) -> Option<&VideoInfo> {
        None
    }

    pub fn get_duration(&self) -> u64 {
        0
    }

    pub fn decode_frame_at(&mut self, _time_ms: u64) -> Result<FrameData, String> {
        Err("FFmpeg is not available. Enable the 'ffmpeg' feature.".to_string())
    }

    pub fn generate_thumbnails(&mut self, _count: u32) -> Result<Vec<FrameData>, String> {
        Err("FFmpeg is not available. Enable the 'ffmpeg' feature.".to_string())
    }

    pub fn close(&mut self) {}

    pub fn set_interpretation(
        &mut self,
        _interpretation: super::color_scaler::FootageInterpretation,
    ) {
    }
}
