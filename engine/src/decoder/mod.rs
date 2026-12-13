//! Video/Audio decoder module
//!
//! Handles decoding media files using FFmpeg with hardware acceleration
//! support (MediaCodec on Android) and software fallback.

pub mod color_scaler;
pub mod hardware;
pub mod software;
pub mod still_image;
pub mod worker;

#[cfg(test)]
mod tests;

use once_cell::sync::Lazy;

use crate::system::buffer_pool::{BufferPool, BufferPoolConfig, PooledBuffer};

/// `AVCodecContext.get_format` callback that refuses hardware pixel
/// formats. Some builds advertise hwaccel formats first (e.g.
/// D3D11VA AV1 on Windows): libavcodec's default choice then fails
/// hard ("Your platform doesn't support hardware accelerated AV1
/// decoding" → send_packet error) because no hwdevice context is
/// attached, instead of falling back to software decode. Every
/// decoder here scales frames on the CPU, so software formats are
/// the only usable ones; picking the first non-hwaccel format
/// restores the software path for AV1/HEVC on such builds.
#[cfg(feature = "ffmpeg")]
unsafe extern "C" fn software_get_format(
    _ctx: *mut ffmpeg_next::sys::AVCodecContext,
    formats: *const ffmpeg_next::sys::AVPixelFormat,
) -> ffmpeg_next::sys::AVPixelFormat {
    use ffmpeg_next::sys;
    let mut first = sys::AVPixelFormat::AV_PIX_FMT_NONE;
    let mut current = formats;
    while !current.is_null() && *current != sys::AVPixelFormat::AV_PIX_FMT_NONE {
        if first == sys::AVPixelFormat::AV_PIX_FMT_NONE {
            first = *current;
        }
        let desc = sys::av_pix_fmt_desc_get(*current);
        if !desc.is_null() && (*desc).flags & (sys::AV_PIX_FMT_FLAG_HWACCEL as u64) == 0 {
            return *current;
        }
        current = current.add(1);
    }
    first
}

/// Install [`software_get_format`] on a codec context *before*
/// `avcodec_open2`. This matters with frame threading: libavcodec
/// clones per-thread contexts at open, so a callback installed
/// afterwards on the main context never reaches the workers (the
/// AV1-on-D3D11VA failure: main context negotiates software, the
/// threaded workers pick a hw format and hard-fail ENOSYS).
#[cfg(feature = "ffmpeg")]
pub(crate) fn install_software_get_format(
    context: &mut ffmpeg_next::codec::context::Context,
) {
    // SAFETY: plain function pointer assignment, the documented
    // negotiation hook (see software_get_format).
    unsafe {
        (*context.as_mut_ptr()).get_format = Some(software_get_format);
    }
}

/// Build a software video decoder context from stream parameters.
///
/// AV1 special case: FFmpeg 7.1's native `av1` decoder is a
/// hwaccel-only frontend — it returns ENOSYS ("Your platform
/// doesn't support hardware accelerated AV1 decoding") whenever no
/// hwaccel is attached, even though negotiation chose a software
/// format. Software AV1 requires the libdav1d decoder, so when the
/// stream is AV1 and libdav1d is in the build, select it explicitly
/// (falls back to the native decoder otherwise, preserving the
/// previous behaviour on builds without dav1d).
#[cfg(feature = "ffmpeg")]
pub(crate) fn software_decoder_context_from_parameters(
    params: ffmpeg_next::codec::Parameters,
) -> Result<ffmpeg_next::codec::context::Context, String> {
    if params.id() == ffmpeg_next::codec::Id::AV1 {
        if let Some(codec) = ffmpeg_next::decoder::find_by_name("libdav1d") {
            let mut context = ffmpeg_next::codec::context::Context::new_with_codec(codec);
            context
                .set_parameters(params)
                .map_err(|e| format!("Failed to apply AV1 parameters: {e}"))?;
            install_software_get_format(&mut context);
            log::info!("AV1: using libdav1d software decoder (native av1 is hwaccel-only)");
            return Ok(context);
        }
        log::warn!("AV1 stream but no libdav1d decoder in this build; native av1 will fail without hwaccel");
    }
    let mut context = ffmpeg_next::codec::context::Context::from_parameters(params)
        .map_err(|e| format!("Failed to create decoder context: {e}"))?;
    install_software_get_format(&mut context);
    Ok(context)
}

/// Install [`software_get_format`] on a freshly opened decoder.
/// Call after `avcodec_open2` (i.e. on the `decoder::Video` the
/// open paths build) and before any frame is received.
#[cfg(feature = "ffmpeg")]
pub(crate) fn force_software_formats(decoder: &mut ffmpeg_next::decoder::Video) {
    // SAFETY: the callback only reads the formats array libavcodec
    // hands it and returns one of its entries (or NONE), matching
    // the documented get_format contract.
    unsafe {
        (*decoder.as_mut_ptr()).get_format = Some(software_get_format);
    }
}

/// Information about a video file
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct VideoInfo {
    pub width: u32,
    pub height: u32,
    pub fps: f32,
    pub duration_ms: u64,
    pub codec_name: String,
    pub bitrate: u64,
    pub has_audio: bool,
    pub audio_codec: Option<String>,
    pub audio_sample_rate: Option<u32>,
    pub audio_channels: Option<u32>,
}

/// Global frame buffer pool (Phase C.15).
///
/// A single process-wide pool that recycles `Vec<u8>` allocations for
/// decoded RGBA frames. The hot path for 1080p playback allocates 8 MB
/// per frame (1920×1080×4 bytes) at 30 fps = 240 MB/s of allocations.
/// Without a pool this triggers frequent malloc/free syscalls and
/// fragments the heap; with the pool, the same buffer is reused across
/// frames once the steady-state working set is reached.
///
/// The pool is bounded per size class (default 8 buffers per class) so
/// it never grows unbounded. Under memory pressure the engine calls
/// `release_all()` to drop every pooled buffer.
pub static FRAME_BUFFER_POOL: Lazy<BufferPool> = Lazy::new(|| {
    BufferPool::with_config(BufferPoolConfig {
        max_per_class: 8,
        prewarm: true,
    })
});

/// A decoded frame with RGBA pixel data
///
/// Phase C.15: `data` can optionally be backed by the global
/// [`FRAME_BUFFER_POOL`]. Use [`FrameData::with_pool`] to allocate
/// from the pool, and [`FrameData::return_to_pool`] to return the
/// buffer when the frame is no longer needed. Frames constructed via
/// [`FrameData::blank`] or by deserialization use a plain `Vec<u8>`
/// and are not pooled.
#[derive(Debug, Clone)]
pub struct FrameData {
    pub width: u32,
    pub height: u32,
    pub data: Vec<u8>, // RGBA format, 4 bytes per pixel
    pub timestamp_ms: u64,
    pub is_keyframe: bool,
    /// Whether `data` was allocated from the pool and should be
    /// returned on drop. Set by `with_pool`, cleared by `into_data`
    /// or any operation that takes ownership of the `Vec`.
    pub pooled: bool,
}

impl FrameData {
    /// Create a blank black frame.
    ///
    /// Uses a plain `Vec<u8>` (not pooled). Suitable for test fixtures
    /// and one-off placeholders. For decode hot paths, use
    /// [`FrameData::with_pool`] instead.
    pub fn blank(width: u32, height: u32) -> Self {
        let size = (width * height * 4) as usize;
        Self {
            width,
            height,
            data: vec![0u8; size],
            timestamp_ms: 0,
            is_keyframe: true,
            pooled: false,
        }
    }

    /// Phase C.15: allocate a frame from the global buffer pool.
    ///
    /// The returned `FrameData` has `data.len()` >= `width * height * 4`
    /// (the pool rounds up to the nearest size class). Callers should
    /// use [`FrameData::truncate_to_size`] to shrink the `Vec` to the
    /// exact frame size before passing it to consumers that expect
    /// tightly-sized buffers.
    ///
    /// When this `FrameData` is dropped, the buffer is automatically
    /// returned to the pool (see `Drop` impl).
    pub fn with_pool(width: u32, height: u32) -> Self {
        let size = (width * height * 4) as usize;
        let pooled_buf: PooledBuffer = FRAME_BUFFER_POOL.allocate(size);
        // We take ownership of the underlying Vec so we can store it
        // in FrameData. The pool's `Drop` would normally return the
        // buffer; by calling `into_vec()` we prevent that and instead
        // mark `pooled: true` so FrameData's own Drop returns it.
        let data = pooled_buf.into_vec();
        Self {
            width,
            height,
            data,
            timestamp_ms: 0,
            is_keyframe: false,
            pooled: true,
        }
    }

    /// Phase C.15: shrink the data buffer to exactly `width * height * 4`
    /// bytes. Useful after `with_pool` rounds up to a size class.
    ///
    /// This is a no-op if the buffer is already the right size.
    pub fn truncate_to_frame_size(&mut self) {
        let expected = (self.width * self.height * 4) as usize;
        if self.data.len() != expected {
            self.data.resize(expected, 0);
        }
    }

    /// Phase C.15: take ownership of the underlying `Vec<u8>`.
    ///
    /// The buffer will NOT be returned to the pool when this `FrameData`
    /// is dropped. Use this when transferring the bytes to a consumer
    /// that doesn't know about the pool (e.g., serializing across FFI).
    pub fn into_data(mut self) -> Vec<u8> {
        self.pooled = false;
        std::mem::take(&mut self.data)
    }

    /// Phase C.15: explicitly return the buffer to the pool, if pooled.
    ///
    /// After this call, `data` is empty and `pooled` is false. Safe to
    /// call on non-pooled frames (no-op).
    pub fn return_to_pool(&mut self) {
        if self.pooled {
            let data = std::mem::take(&mut self.data);
            FRAME_BUFFER_POOL.handle().return_vec(data);
            self.pooled = false;
        }
    }

    /// Get the total number of pixels
    pub fn pixel_count(&self) -> u32 {
        self.width * self.height
    }

    /// Get the data size in bytes (width * height * 4)
    pub fn data_size(&self) -> usize {
        (self.width * self.height * 4) as usize
    }

    /// Rotate the RGBA pixels in place for a display transform
    /// (Task B). Applied once after scaling, on the pooled copy, so
    /// the scaler itself stays unrotated. Unknown/mirrored transforms
    /// are a no-op (see [`DisplayTransform::Mirrored`]).
    pub fn apply_display_transform(&mut self, transform: DisplayTransform) {
        if transform == DisplayTransform::Rot0 || transform == DisplayTransform::Mirrored {
            return;
        }
        let (w, h) = (self.width as usize, self.height as usize);
        if w == 0 || h == 0 || self.data.len() < w * h * 4 {
            return;
        }
        match transform {
            DisplayTransform::Rot180 => {
                // In-place pixel reversal keeps the pooled buffer.
                let pixels = self.data.len() / 4;
                for i in 0..pixels / 2 {
                    let a = i * 4;
                    let b = (pixels - 1 - i) * 4;
                    for c in 0..4 {
                        self.data.swap(a + c, b + c);
                    }
                }
            }
            DisplayTransform::Clockwise90 | DisplayTransform::Clockwise270 => {
                let mut rotated = vec![0u8; w * h * 4];
                for sy in 0..h {
                    for sx in 0..w {
                        let (dx, dy) = if transform == DisplayTransform::Clockwise90 {
                            // Stored (sx,sy) lands at (h-1-sy, sx): the
                            // stored top-left corner ends up top-right.
                            (h - 1 - sy, sx)
                        } else {
                            (sy, w - 1 - sx)
                        };
                        let src = (sy * w + sx) * 4;
                        let dst = (dy * h + dx) * 4;
                        rotated[dst..dst + 4].copy_from_slice(&self.data[src..src + 4]);
                    }
                }
                let old = std::mem::replace(&mut self.data, rotated);
                if self.pooled {
                    FRAME_BUFFER_POOL.handle().return_vec(old);
                    self.pooled = false;
                }
                self.width = h as u32;
                self.height = w as u32;
            }
            DisplayTransform::Rot0 | DisplayTransform::Mirrored => unreachable!(),
        }
    }
}

impl Drop for FrameData {
    fn drop(&mut self) {
        // Phase C.15: if the buffer was allocated from the pool and the
        // caller didn't take ownership via `into_data` or `return_to_pool`,
        // return it to the pool now. This closes the recycle loop so the
        // same 8 MB buffer is reused for the next frame decode.
        //
        // We swallow any panic from the pool's lock (e.g., if the mutex
        // is poisoned) — dropping a frame should never crash the engine.
        if self.pooled {
            let data = std::mem::take(&mut self.data);
            // Don't let a poisoned pool panic propagate out of Drop.
            let _ = std::panic::catch_unwind(|| {
                FRAME_BUFFER_POOL.handle().return_vec(data);
            });
            self.pooled = false;
        }
    }
}

// ─── Timestamp basis (Task A) ──────────────────────────────────────────────
//
// Every decoder speaks the editor's *source-time* basis to callers:
// source_time 0 is the first presented frame, regardless of container
// start_time / edit-list offsets. Frame timestamps arrive in stream
// time_base units (best_effort_timestamp, i.e. presentation order even
// for B-frames) and are shifted by the stream's start offset at open.
// Seeks use the inverse mapping into AV_TIME_BASE microseconds, which
// is what `ffmpeg_next::format::context::Input::seek` takes (it calls
// `avformat_seek_file` with stream_index -1). All conversions funnel
// through these helpers so both decoders stay identical.

/// Convert a stream-time-base pts to source-basis milliseconds:
/// `(pts - start_offset) * tb_num * 1000 / tb_den`, clamped at 0.
/// `start_offset_ms` is the signed start offset in milliseconds (see
/// decoders' `open`). Invalid time bases yield 0. i128 math avoids
/// the overflow the old `pts * num * 1000 / den` i64 form risked on
/// long-running files.
pub fn pts_to_ms(pts: i64, tb_num: i64, tb_den: i64, start_offset_ms: i64) -> u64 {
    pts_to_ms_signed(pts, tb_num, tb_den, start_offset_ms).max(0) as u64
}

/// Signed variant of [`pts_to_ms`] (no clamp), for deriving the start
/// offset itself from a stream/container start_time.
pub fn pts_to_ms_signed(pts: i64, tb_num: i64, tb_den: i64, start_offset_ms: i64) -> i64 {
    if tb_den <= 0 || tb_num <= 0 {
        return 0;
    }
    let ms = pts as i128 * tb_num as i128 * 1000 / tb_den as i128 - start_offset_ms as i128;
    ms.clamp(i64::MIN as i128, i64::MAX as i128) as i64
}

/// Inverse of [`pts_to_ms`] for seeks: source-basis ms → absolute
/// AV_TIME_BASE (microsecond) timestamp for `Input::seek`, i.e.
/// `(source_ms + start_offset_ms) * 1000`, clamped to i64 range.
pub fn source_ms_to_av_time_base(source_ms: u64, start_offset_ms: i64) -> i64 {
    let avtb = source_ms as i128 * 1000 + start_offset_ms as i128 * 1000;
    avtb.clamp(i64::MIN as i128, i64::MAX as i128) as i64
}

/// Container duration (already a duration in AV_TIME_BASE units) →
/// milliseconds. AV_NOPTS_VALUE (i64::MIN) and negative values → 0.
pub fn av_time_base_to_ms(avtb: i64) -> u64 {
    if avtb <= 0 {
        return 0;
    }
    (avtb as u64).saturating_mul(1000) / 1_000_000
}

/// Stream duration (a length in stream time-base units; NOT shifted
/// by start offset) → milliseconds. AV_NOPTS_VALUE / negative → 0.
pub fn stream_duration_to_ms(duration_pts: i64, tb_num: i64, tb_den: i64) -> u64 {
    if duration_pts <= 0 || tb_den <= 0 || tb_num <= 0 {
        return 0;
    }
    let ms = duration_pts as i128 * tb_num as i128 * 1000 / tb_den as i128;
    if ms <= 0 {
        0
    } else if ms > u64::MAX as i128 {
        u64::MAX
    } else {
        ms as u64
    }
}

// ─── Display rotation (Task B) ─────────────────────────────────────────────
//
// Phone/action-cam/drone files often store landscape pixels plus a
// display matrix (or legacy "rotate" tag) saying how to present them.
// Variants name the CLOCKWISE pixel rotation to apply for display.
// Verified against ffmpeg-CLI autorotation: a display matrix built by
// `av_display_rotation_set(90)` (av_display_rotation_get == -90) is
// presented rotated 90° clockwise, so clockwise_degrees =
// -av_display_rotation_get(matrix). Mirrored matrices (negative
// determinant, e.g. some front-camera flips) are reported distinctly;
// decoders log and ignore them rather than guessing a flip+rotate
// decomposition.

/// How stored pixels must be rotated for display.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DisplayTransform {
    Rot0,
    Clockwise90,
    Rot180,
    Clockwise270,
    /// Mirror flip present in the display matrix; not applied.
    Mirrored,
}

impl DisplayTransform {
    /// Whether displayed width/height swap relative to stored pixels.
    pub fn swaps_dimensions(self) -> bool {
        matches!(self, DisplayTransform::Clockwise90 | DisplayTransform::Clockwise270)
    }

    /// Clockwise degrees to apply (0 for Rot0/Mirrored).
    pub fn degrees_cw(self) -> u16 {
        match self {
            DisplayTransform::Rot0 | DisplayTransform::Mirrored => 0,
            DisplayTransform::Clockwise90 => 90,
            DisplayTransform::Rot180 => 180,
            DisplayTransform::Clockwise270 => 270,
        }
    }
}

/// Displayed (width, height) for stored dimensions under a transform.
pub fn displayed_dimensions(width: u32, height: u32, transform: DisplayTransform) -> (u32, u32) {
    if transform.swaps_dimensions() {
        (height, width)
    } else {
        (width, height)
    }
}

/// Pure decomposition of an AV display matrix (9 x i32, 16.16 fixed
/// point, row-major as in `av_display_rotation_set`): replicates
/// `av_display_rotation_get` (atan2 with column scales) and mirrors,
/// then snaps the clockwise angle to the nearest cardinal direction.
/// Returns None for a singular/empty matrix.
pub fn display_transform_from_matrix(matrix: &[i32; 9]) -> Option<DisplayTransform> {
    let conv = |v: i32| v as f64 / 65536.0;
    let (m0, m1, m3, m4) = (conv(matrix[0]), conv(matrix[1]), conv(matrix[3]), conv(matrix[4]));
    let scale0 = (m0 * m0 + m3 * m3).sqrt();
    let scale1 = (m1 * m1 + m4 * m4).sqrt();
    if scale0 == 0.0 || scale1 == 0.0 {
        return None;
    }
    // Negative determinant ⇒ reflection (mirror) component present.
    let det = m0 * m4 - m1 * m3;
    if det < 0.0 {
        return Some(DisplayTransform::Mirrored);
    }
    // av_display_rotation_get: -atan2(m1/scale1, m0/scale0) in degrees;
    // clockwise-to-apply is its negation.
    let rotation_get = -(m1 / scale1).atan2(m0 / scale0) * 180.0 / std::f64::consts::PI;
    let cw = ((-rotation_get) % 360.0 + 360.0) % 360.0;
    let snapped = ((cw + 45.0) / 90.0).floor() as i64 % 4;
    Some(match snapped {
        1 => DisplayTransform::Clockwise90,
        2 => DisplayTransform::Rot180,
        3 => DisplayTransform::Clockwise270,
        _ => DisplayTransform::Rot0,
    })
}

/// Parse the legacy "rotate" stream metadata tag (clockwise degrees
/// some muxers/pre-displaymatrix Android files still carry). Values
/// snap to the nearest cardinal direction; non-numeric → None.
pub fn display_transform_from_rotate_tag(value: &str) -> Option<DisplayTransform> {
    let deg: i32 = value.trim().parse().ok()?;
    let cw = ((deg % 360) + 360) % 360;
    let snapped = ((cw + 45) / 90) % 4;
    Some(match snapped {
        1 => DisplayTransform::Clockwise90,
        2 => DisplayTransform::Rot180,
        3 => DisplayTransform::Clockwise270,
        _ => DisplayTransform::Rot0,
    })
}

/// Signed start offset (ms) of the video stream: stream start_time in
/// stream time-base units, falling back to the container start_time
/// (AV_TIME_BASE) when the stream's is AV_NOPTS_VALUE. 0 when neither
/// is known (the common case).
#[cfg(feature = "ffmpeg")]
pub fn start_offset_ms_for(
    stream: &ffmpeg_next::format::stream::Stream,
    format_context: &ffmpeg_next::format::context::Input,
) -> i64 {
    const AV_NOPTS_VALUE: i64 = i64::MIN;
    let stream_start = stream.start_time();
    if stream_start != AV_NOPTS_VALUE {
        let tb = stream.time_base();
        return pts_to_ms_signed(stream_start, tb.numerator() as i64, tb.denominator() as i64, 0);
    }
    // SAFETY: as_ptr() on a live Input yields its AVFormatContext.
    let container_start = unsafe { (*format_context.as_ptr()).start_time };
    if container_start != AV_NOPTS_VALUE {
        return container_start / 1000;
    }
    0
}

/// Display transform for a stream: display-matrix side data first
/// (via `av_stream_get_side_data`), legacy "rotate" tag as fallback.
#[cfg(feature = "ffmpeg")]
pub fn display_transform_for_stream(
    stream: &ffmpeg_next::format::stream::Stream,
) -> DisplayTransform {
    // SAFETY: as_ptr() on a live Stream yields its AVStream.
    let stream_ptr = unsafe { stream.as_ptr() };
    let mut size: usize = 0;
    let data = unsafe {
        ffmpeg_next::sys::av_stream_get_side_data(
            stream_ptr,
            ffmpeg_next::sys::AVPacketSideDataType::AV_PKT_DATA_DISPLAYMATRIX,
            &mut size,
        )
    };
    if !data.is_null() && size >= 36 {
        // SAFETY: side data is a 9-element i32 display matrix.
        let matrix: [i32; 9] = unsafe { std::ptr::read(data as *const [i32; 9]) };
        if let Some(transform) = display_transform_from_matrix(&matrix) {
            if transform == DisplayTransform::Mirrored {
                log::warn!(
                    "Display matrix contains a mirror flip; presenting unflipped (rotation ignored)"
                );
            }
            return transform;
        }
    }
    match stream.metadata().get("rotate") {
        Some(tag) => display_transform_from_rotate_tag(tag).unwrap_or(DisplayTransform::Rot0),
        None => DisplayTransform::Rot0,
    }
}

/// Audio sample data
#[derive(Debug, Clone)]
pub struct AudioData {
    pub samples: Vec<f32>, // Interleaved stereo samples
    pub sample_rate: u32,
    pub channels: u32,
    pub timestamp_ms: u64,
    pub duration_ms: u64,
}
