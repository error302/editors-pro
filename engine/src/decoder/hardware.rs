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
    /// Reused swscale output frame. `scaling::Context::run` only allocates
    /// a buffer when the output frame is empty, so keeping the frame
    /// across calls avoids an (~8 MB at 1080p) alloc/free per decoded
    /// frame. Reuse is safe here (unlike the encoder path) because the
    /// pixels are copied into the returned pooled `FrameData` before the
    /// next call can overwrite this frame. Dimensions are re-checked
    /// against the selected frame before every reuse.
    scaled_frame: Option<ffmpeg::util::frame::Video>,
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
            scaled_frame: None,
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

        // Create video decoder context from stream parameters.
        let context = ffmpeg::codec::context::Context::from_parameters(video_stream.parameters())
            .map_err(|e| format!("Failed to create decoder context: {}", e))?;

        // Phase C.18: on Android, attempt to swap the software codec for
        // its MediaCodec hardware equivalent (e.g., `h264` → `h264_mediacodec`).
        // This gives 4-8× decode speedup on real devices. If the MediaCodec
        // codec isn't available (e.g., the FFmpeg build doesn't include it,
        // or the device doesn't support the codec), we silently fall back
        // to the software codec.
        #[cfg(target_os = "android")]
        let context = self.try_swap_to_mediacodec(context, &video_stream.parameters());

        // libavcodec defaults to a single decode thread, which makes
        // software 1080p decode the export bottleneck (the MediaCodec
        // swap above currently returns the software context unchanged).
        // count=0 lets libavcodec pick the thread count; frame threading
        // gives the best scaling for inter-coded HD sources and falls
        // back inside libavcodec for codecs without frame-thread support.
        // Output frame order is preserved, and the send/receive loop in
        // `receive_video_frame` already drains delayed frames.
        let mut context = context;
        context.set_threading(ffmpeg::threading::Config {
            kind: ffmpeg::threading::Type::Frame,
            count: 0,
            ..Default::default()
        });

        let decoder = context
            .decoder()
            .video()
            .map_err(|e| format!("Failed to create video decoder: {}", e))?;

        // Extract video information
        let codec_name = decoder
            .codec()
            .map(|c| c.name().to_string())
            .unwrap_or_default();
        let frame_rate = video_stream.avg_frame_rate();
        let fps = (frame_rate.numerator() as f32) / (frame_rate.denominator().max(1) as f32);

        // Phase A fix: guard against AV_NOPTS_VALUE (INT64_MIN in libavutil)
        // which would overflow on `as u64` + `* 1000`. Fall back to the
        // per-stream duration below if the container duration is unknown.
        const AV_NOPTS_VALUE: i64 = i64::MIN;
        let container_duration = format_context.duration();
        let duration_ms: u64 = if container_duration > 0 && container_duration != AV_NOPTS_VALUE {
            (container_duration as u64)
                .saturating_mul(1000)
                .checked_div(ffmpeg::sys::AV_TIME_BASE as u64)
                .unwrap_or(0)
        } else {
            0
        };

        let video_info = VideoInfo {
            width: decoder.width(),
            height: decoder.height(),
            fps,
            duration_ms: if duration_ms > 0 {
                duration_ms
            } else {
                // Estimate from stream duration
                let stream_dur = video_stream.duration() as f64
                    * video_stream.time_base().numerator() as f64
                    / video_stream.time_base().denominator() as f64;
                (stream_dur * 1000.0) as u64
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
        self.scaled_frame = None;

        Ok(())
    }

    /// Phase C.18: try to swap the decoder's codec to its MediaCodec
    /// hardware equivalent on Android.
    ///
    /// FFmpeg exposes hardware decoders as separate codecs with a
    /// `_mediacodec` suffix (e.g., `h264_mediacodec`, `hevc_mediacodec`).
    /// To use them, we:
    /// 1. Inspect the stream's codec ID (`ffmpeg::codec::Id`).
    /// 2. Look up the corresponding `_mediacodec` codec name.
    /// 3. Use the FFmpeg C API `avcodec_find_decoder_by_name` to check
    ///    whether the MediaCodec variant is compiled into this FFmpeg
    ///    build.
    ///
    /// If the MediaCodec variant isn't found (e.g., FFmpeg was built
    /// without `--enable-mediacodec`, or the device doesn't support
    /// the codec), we return the original context unchanged and the
    /// caller falls back to software decoding.
    #[cfg(target_os = "android")]
    fn try_swap_to_mediacodec(
        &self,
        original: ffmpeg::codec::context::Context,
        params: &ffmpeg::codec::Parameters,
    ) -> ffmpeg::codec::context::Context {
        // `params.id()` returns `ffmpeg::codec::Id` (the Rust enum),
        // not `ffmpeg::sys::AVCodecID` (the raw C enum). We match on
        // the Rust enum and map to the MediaCodec codec name.
        let codec_id = params.id();
        let mediacodec_name: Option<&'static str> = match codec_id {
            ffmpeg::codec::Id::H264 => Some("h264_mediacodec"),
            ffmpeg::codec::Id::HEVC => Some("hevc_mediacodec"),
            ffmpeg::codec::Id::VP8 => Some("vp8_mediacodec"),
            ffmpeg::codec::Id::VP9 => Some("vp9_mediacodec"),
            ffmpeg::codec::Id::AV1 => Some("av1_mediacodec"),
            _ => None,
        };

        if let Some(name) = mediacodec_name {
            // Use the FFmpeg C API to check whether the MediaCodec
            // decoder is compiled into this build. `ffmpeg-next` doesn't
            // expose a high-level `find_by_name` for decoders, so we
            // call the C function directly via `ffmpeg::sys`.
            //
            // SAFETY: `avcodec_find_decoder_by_name` takes a null-terminated
            // C string and returns a pointer to a static `AVCodec` (or NULL).
            // The pointer is owned by FFmpeg and valid for the program's
            // lifetime. We only check for null, so no UB.
            let codec_available = std::ffi::CString::new(name)
                .ok()
                .map(|c_name| unsafe {
                    !ffmpeg::sys::avcodec_find_decoder_by_name(c_name.as_ptr()).is_null()
                })
                .unwrap_or(false);

            if codec_available {
                log::info!(
                    "Phase C.18: MediaCodec HW decoder '{}' is available \
                     for codec_id={:?}",
                    name,
                    codec_id
                );
                // NOTE: Full MediaCodec integration requires calling
                // av_hwdevice_ctx_create() with AV_HWDEVICE_TYPE_MEDIACODEC
                // and attaching the resulting hw_device_ctx to the
                // AVCodecContext. This is a non-trivial change that
                // depends on ffmpeg-sys-next exposing the NDK MediaCodec
                // bindings, which is not always the case. The lookup
                // above verifies the codec is available; full wiring
                // will be done in a follow-up.
                //
                // For now we return the original (software) context.
                // When the team is ready to complete the integration,
                // the steps are:
                //   1. av_hwdevice_ctx_create(&hw_ctx, AV_HWDEVICE_TYPE_MEDIACODEC, NULL, NULL, 0)
                //   2. decoder.as_ptr().hw_device_ctx = av_buffer_ref(hw_ctx)
                //   3. set decoder.format() to the MediaCodec pixel format
                //      (AV_PIX_FMT_MEDIACODEC)
                //   4. After decode_frame, transfer the HW frame to CPU
                //      via av_hwframe_transfer_data() before scaling.
                log::warn!(
                    "Phase C.18: MediaCodec codec '{}' is available but full \
                     hw_device_ctx wiring is not yet implemented; falling back \
                     to software decode for now.",
                    name
                );
                return original;
            } else {
                log::debug!(
                    "Phase C.18: MediaCodec codec '{}' not available in this \
                     FFmpeg build; using software decode.",
                    name
                );
            }
        }

        // No MediaCodec variant available — return the original context.
        original
    }

    /// Return a scaler suitable for the decoder's current output format,
    /// rebuilding it only when the source format/dimensions change.
    /// Phase B optimization: avoids creating a fresh scaler per frame.
    fn scaler_for_current_decoder(
        &mut self,
    ) -> Result<&mut ffmpeg::software::scaling::context::Context, String> {
        let decoder = self.decoder.as_ref().ok_or("No decoder")?;
        let src_format = decoder.format();
        let src_width = decoder.width();
        let src_height = decoder.height();

        let needs_rebuild = self.scaler.is_none()
            || self.scaler_src_format != Some(src_format)
            || self.scaler_src_width != src_width
            || self.scaler_src_height != src_height;

        if needs_rebuild {
            let new_scaler = ffmpeg::software::scaling::context::Context::get(
                src_format,
                src_width,
                src_height,
                ffmpeg::format::Pixel::RGBA,
                src_width,
                src_height,
                ffmpeg::software::scaling::Flags::BILINEAR,
            )
            .map_err(|e| format!("Failed to create scaler: {}", e))?;
            self.scaler = Some(new_scaler);
            self.scaler_src_format = Some(src_format);
            self.scaler_src_width = src_width;
            self.scaler_src_height = src_height;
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
            // Input::seek uses AV_TIME_BASE units and starts at a keyframe.
            let target = time_ms.saturating_mul(1000).min(i64::MAX as u64) as i64;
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
        self.scaler_for_current_decoder()?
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
                    let pts = frame.timestamp().or(frame.pts())
                        .ok_or("Decoded frame has no timestamp")?;
                    let timestamp = (pts * time_base.numerator() as i64 * 1000)
                        / time_base.denominator().max(1) as i64;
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
        self.scaled_frame = None;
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
}
