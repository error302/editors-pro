//! Colour-matrix / range handling for every FFmpeg scaler in the app.
//!
//! One policy, shared by decode (YUV→RGBA), proxy transcode
//! (YUV→YUV) and export (RGBA→YUV):
//!
//! - Working space is full-range 8-bit RGBA (what the effect chain,
//!   scopes, PNG and preview JPEG all assume).
//! - Decode honours the *source* matrix/range tags when present
//!   (BT.709 / BT.2020 / SMPTE 240 / full-range JPEG), because a raw
//!   `sws_getContext` scaler otherwise always assumes BT.601 limited
//!   (`libswscale/utils.c`: `sws_init_single_context` installs
//!   `ff_yuv2rgb_coeffs[SWS_CS_DEFAULT]` = BT.601 and
//!   `srcRange`/`dstRange` default to limited). Decoding a tagged
//!   BT.709 phone clip with BT.601 coefficients shifts saturated
//!   colours (reds/greens especially) in preview, scopes *and*
//!   export alike — the classic "washed/wrong-hue preview" bug.
//! - Untagged sources fall back to the industry heuristic the
//!   `scale` filter uses: height > 576 → BT.709, else BT.601;
//!   limited range unless the pixel format is a JPEG-range variant.
//! - Export encodes BT.709 limited and *tags* the bitstream
//!   (matrix + range on the encoder context, primaries/transfer on
//!   frames), so players decode the file with the same matrix the
//!   pixels were encoded with instead of guessing by resolution.
//!
//! The pure resolution functions take plain tags so they are unit
//! testable without FFmpeg; the `ffmpeg`-gated wrappers map
//! `ffmpeg_next` colour enums onto them and apply the result to a
//! scaler via `sws_setColorspaceDetails` (which `Context::get`
//! never calls).

/// Matrix tag of a source, decoupled from FFmpeg enums for testing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MatrixTag {
    Bt709,
    Bt2020,
    Smpte240,
    /// Explicitly something else (601, FCC, RGB, …): keep BT.601.
    Other601,
    Unspecified,
}

/// Range tag of a source, decoupled from FFmpeg enums for testing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RangeTag {
    Limited,
    Full,
    Unspecified,
}

/// libswscale coefficient-table ids (`SWS_CS_*` in `swscale.h`).
/// BT.601/624/170M all share table 5 (`SWS_CS_DEFAULT`).
pub const COEFFS_BT709: i32 = 1;
pub const COEFFS_BT601: i32 = 5;
pub const COEFFS_SMPTE240: i32 = 7;
pub const COEFFS_BT2020: i32 = 9;

/// Resolve the swscale coefficient table for a source.
pub fn resolve_coeffs(tag: MatrixTag, height: u32) -> i32 {
    match tag {
        MatrixTag::Bt709 => COEFFS_BT709,
        MatrixTag::Bt2020 => COEFFS_BT2020,
        MatrixTag::Smpte240 => COEFFS_SMPTE240,
        MatrixTag::Other601 => COEFFS_BT601,
        // Untagged: the vf_scale/ffplay heuristic. Untagged HD phone
        // clips are overwhelmingly BT.709; untagged SD is BT.601.
        MatrixTag::Unspecified => {
            if height > 576 {
                COEFFS_BT709
            } else {
                COEFFS_BT601
            }
        }
    }
}

/// Per-clip "interpret footage" colour-matrix override. `Auto`
/// defers to the stream tags (with the height heuristic for untagged
/// sources); a forced value wins over tags — this is what a
/// videographer reaches for when a phone/camera file is mistagged
/// (e.g. LOG tagged BT.2020, or a full-range BT.601 game capture
/// tagged BT.709).
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, Default, serde::Serialize, serde::Deserialize,
)]
#[serde(rename_all = "snake_case")]
pub enum ColorMatrixOverride {
    #[default]
    Auto,
    Bt709,
    Bt601,
    Bt2020,
}

impl ColorMatrixOverride {
    /// Coefficient table for a forced value; `None` for `Auto`.
    pub fn coeffs(self) -> Option<i32> {
        match self {
            ColorMatrixOverride::Auto => None,
            ColorMatrixOverride::Bt709 => Some(COEFFS_BT709),
            ColorMatrixOverride::Bt601 => Some(COEFFS_BT601),
            ColorMatrixOverride::Bt2020 => Some(COEFFS_BT2020),
        }
    }

    /// Short label used for detected values in the UI ("709", …).
    pub fn label(self) -> &'static str {
        match self {
            ColorMatrixOverride::Auto => "auto",
            ColorMatrixOverride::Bt709 => "709",
            ColorMatrixOverride::Bt601 => "601",
            ColorMatrixOverride::Bt2020 => "2020",
        }
    }
}

/// Per-clip colour-range override; `Auto` defers to tags/format.
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, Default, serde::Serialize, serde::Deserialize,
)]
#[serde(rename_all = "snake_case")]
pub enum ColorRangeOverride {
    #[default]
    Auto,
    Limited,
    Full,
}

impl ColorRangeOverride {
    pub fn full_range(self) -> Option<bool> {
        match self {
            ColorRangeOverride::Auto => None,
            ColorRangeOverride::Limited => Some(false),
            ColorRangeOverride::Full => Some(true),
        }
    }
}

/// Per-clip rotation override in display degrees. `Auto` defers to
/// container metadata (rotate tag / displaymatrix); a forced value
/// is absolute and wins over metadata.
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, Default, serde::Serialize, serde::Deserialize,
)]
pub enum RotationOverride {
    #[default]
    Auto,
    #[serde(rename = "0")]
    Deg0,
    #[serde(rename = "90")]
    Deg90,
    #[serde(rename = "180")]
    Deg180,
    #[serde(rename = "270")]
    Deg270,
}

impl RotationOverride {
    pub fn degrees(self) -> Option<i32> {
        match self {
            RotationOverride::Auto => None,
            RotationOverride::Deg0 => Some(0),
            RotationOverride::Deg90 => Some(90),
            RotationOverride::Deg180 => Some(180),
            RotationOverride::Deg270 => Some(270),
        }
    }
}

/// Per-clip "interpret footage" overrides, persisted on the clip.
/// All-auto is the default and serializes identically to clips made
/// before this field existed (serde default + skip-if-auto).
#[derive(Debug, Clone, Copy, PartialEq, Default, serde::Serialize, serde::Deserialize)]
pub struct FootageInterpretation {
    #[serde(default)]
    pub color_matrix: ColorMatrixOverride,
    #[serde(default)]
    pub color_range: ColorRangeOverride,
    #[serde(default)]
    pub rotation: RotationOverride,
    /// Assumed frame rate for VFR/wrong-fps sources; `None` = Auto.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fps: Option<f32>,
}

impl FootageInterpretation {
    pub fn is_auto(&self) -> bool {
        *self == FootageInterpretation::default()
    }

    /// Manual rotation wins over container metadata; Auto takes the
    /// (normalized) detected rotation.
    pub fn resolved_rotation_degrees(&self, detected_degrees: i32) -> i32 {
        self.rotation
            .degrees()
            .unwrap_or_else(|| normalize_rotation_degrees(detected_degrees))
    }

    pub fn manual_rotation_degrees(&self) -> Option<i32> {
        self.rotation.degrees()
    }

    pub fn resolved_fps(&self, detected_fps: f32) -> f32 {
        self.fps.unwrap_or(detected_fps)
    }

    /// Conform a source timestamp onto the assumed-fps frame grid.
    /// With no fps override this is the identity. This is the
    /// api-layer honoring available without a frame-index decode
    /// API: VFR sources whose *container fps metadata* is wrong are
    /// sampled at the assumed cadence in preview and export alike
    /// (true PTS retiming needs index-based decode — see the slice
    /// report limitations).
    pub fn conform_source_time_ms(&self, source_time_ms: u64) -> u64 {
        match self.fps {
            Some(fps) if fps.is_finite() && fps > 0.0 => {
                let frame = (source_time_ms as f64 * fps as f64 / 1000.0).round();
                (frame * 1000.0 / fps as f64).round().max(0.0) as u64
            }
            _ => source_time_ms,
        }
    }

    /// Stable component for frame-cache keys: changing any override
    /// must not serve RGBA decoded under the previous interpretation.
    pub fn cache_key_component(&self) -> String {
        let fps = match self.fps {
            Some(value) => value.to_bits().to_string(),
            None => "auto".to_string(),
        };
        format!(
            "{:?}|{:?}|{:?}|{fps}",
            self.color_matrix, self.color_range, self.rotation
        )
    }
}

/// Normalize a detected rotation to 0/90/180/270 clockwise degrees
/// (nearest quarter turn; -90 → 270).
pub fn normalize_rotation_degrees(degrees: i32) -> i32 {
    let normalized = ((degrees % 360) + 360) % 360;
    ((normalized + 45) / 90 % 4) * 90
}

/// Clockwise display rotation from an AVDisplayMatrix payload:
/// 9 i32 laid out as `[a b u; c d v; x y w]` with a/b/c/d ×2^16
/// fixed point (host byte order in the side-data buffer). The
/// display rotation is `-atan2(c, a)`: a portrait phone file
/// (a=0, c=-1) yields +90° clockwise, where ffprobe's raw
/// `rotation` field reports the same matrix as -90.
pub fn rotation_from_displaymatrix(data: &[u8]) -> Option<i32> {
    if data.len() < 36 {
        return None;
    }
    let fixed = |index: usize| -> i32 {
        i32::from_ne_bytes([
            data[index * 4],
            data[index * 4 + 1],
            data[index * 4 + 2],
            data[index * 4 + 3],
        ])
    };
    let (a, c) = (fixed(0) as f64, fixed(3) as f64);
    if a == 0.0 && c == 0.0 {
        return None;
    }
    let degrees = (-c).atan2(a).to_degrees().round() as i32;
    Some(normalize_rotation_degrees(degrees))
}

/// Label for a resolved coefficient table ("709"/"601"/"2020").
pub fn matrix_label_for_coeffs(coeffs: i32) -> &'static str {
    match coeffs {
        COEFFS_BT709 => "709",
        COEFFS_BT2020 => "2020",
        COEFFS_SMPTE240 => "smpte240",
        _ => "601",
    }
}

/// Resolve the swscale coefficient table honouring an override.
pub fn resolve_coeffs_with_override(
    tag: MatrixTag,
    height: u32,
    override_: ColorMatrixOverride,
) -> i32 {
    override_.coeffs().unwrap_or_else(|| resolve_coeffs(tag, height))
}

/// Resolve full-range honouring an override.
pub fn resolve_full_range_with_override(
    tag: RangeTag,
    is_jpeg_format: bool,
    override_: ColorRangeOverride,
) -> bool {
    override_
        .full_range()
        .unwrap_or_else(|| resolve_full_range(tag, is_jpeg_format))
}

/// Resolve whether the source is full-range (JPEG swing).
/// JPEG-range pixel formats (`YUVJ*`) imply full range even when the
/// range tag is unspecified — libswscale's `handle_jpeg` does the
/// same at context-init time.
pub fn resolve_full_range(tag: RangeTag, is_jpeg_format: bool) -> bool {
    match tag {
        RangeTag::Full => true,
        RangeTag::Limited => false,
        RangeTag::Unspecified => is_jpeg_format,
    }
}

/// The delivery encoding for exports and proxies: BT.709 limited,
/// tagged. Single definition so the swscale output, the scalar
/// fallback and the bitstream metadata cannot drift apart.
pub const DELIVERY_COEFFS: i32 = COEFFS_BT709;
pub const DELIVERY_FULL_RANGE: bool = false;

#[cfg(feature = "ffmpeg")]
pub fn matrix_tag(space: ffmpeg_next::color::Space) -> MatrixTag {
    use ffmpeg_next::color::Space;
    match space {
        Space::BT709 => MatrixTag::Bt709,
        Space::BT2020NCL | Space::BT2020CL => MatrixTag::Bt2020,
        Space::SMPTE240M => MatrixTag::Smpte240,
        Space::Unspecified | Space::Reserved => MatrixTag::Unspecified,
        _ => MatrixTag::Other601,
    }
}

#[cfg(feature = "ffmpeg")]
pub fn range_tag(range: ffmpeg_next::color::Range) -> RangeTag {
    use ffmpeg_next::color::Range;
    match range {
        Range::JPEG => RangeTag::Full,
        Range::MPEG => RangeTag::Limited,
        Range::Unspecified => RangeTag::Unspecified,
    }
}

#[cfg(feature = "ffmpeg")]
pub fn is_jpeg_range_format(format: ffmpeg_next::format::Pixel) -> bool {
    use ffmpeg_next::format::Pixel;
    matches!(
        format,
        Pixel::YUVJ420P
            | Pixel::YUVJ422P
            | Pixel::YUVJ444P
            | Pixel::YUVJ411P
            | Pixel::YUVJ440P
    )
}

/// Resolve (coeffs, full_range) for a decoded frame / decoder.
#[cfg(feature = "ffmpeg")]
pub fn resolve_for_frame(
    space: ffmpeg_next::color::Space,
    range: ffmpeg_next::color::Range,
    format: ffmpeg_next::format::Pixel,
    height: u32,
) -> (i32, bool) {
    (
        resolve_coeffs(matrix_tag(space), height),
        resolve_full_range(range_tag(range), is_jpeg_range_format(format)),
    )
}

/// Resolve (coeffs, full_range) honouring per-clip overrides:
/// forced values win over frame/stream tags (see module docs).
#[cfg(feature = "ffmpeg")]
pub fn resolve_for_frame_with_override(
    space: ffmpeg_next::color::Space,
    range: ffmpeg_next::color::Range,
    format: ffmpeg_next::format::Pixel,
    height: u32,
    interpretation: &FootageInterpretation,
) -> (i32, bool) {
    (
        resolve_coeffs_with_override(
            matrix_tag(space),
            height,
            interpretation.color_matrix,
        ),
        resolve_full_range_with_override(
            range_tag(range),
            is_jpeg_range_format(format),
            interpretation.color_range,
        ),
    )
}

/// Colour/rotation tags detected by probing a file — what the
/// inspector shows next to each `Auto` override ("Auto (709 ·
/// limited)"). Matrix/range are the *resolved* labels (tags with
/// the untagged heuristic applied), because that is what decode
/// would use with no override.
#[derive(Debug, Clone, PartialEq)]
pub struct DetectedVideoTags {
    pub fps: f32,
    pub color_matrix: String,
    pub color_range: String,
    pub rotation_degrees: i32,
}

/// Probe a media file's video tags without decoding frames.
#[cfg(feature = "ffmpeg")]
pub fn probe_video_tags(file_path: &str) -> Result<DetectedVideoTags, String> {
    use ffmpeg_next as ffmpeg;
    ffmpeg::init().map_err(|e| format!("FFmpeg init failed: {e}"))?;
    let input = ffmpeg::format::input(file_path)
        .map_err(|e| format!("Failed to open '{file_path}': {e}"))?;
    let stream = input
        .streams()
        .best(ffmpeg::media::Type::Video)
        .ok_or("No video stream found")?;
    let context = ffmpeg::codec::context::Context::from_parameters(stream.parameters())
        .map_err(|e| format!("Decoder context error: {e}"))?;
    let decoder = context
        .decoder()
        .video()
        .map_err(|e| format!("Video decoder error: {e}"))?;
    let (coeffs, full_range) = resolve_for_frame(
        decoder.color_space(),
        decoder.color_range(),
        decoder.format(),
        decoder.height(),
    );
    let frame_rate = stream.avg_frame_rate();
    let fps = frame_rate.numerator() as f32 / frame_rate.denominator().max(1) as f32;
    // Rotation: shared decoder helper (displaymatrix side data,
    // legacy `rotate` tag fallback) — same source the decoders
    // rotate with, so the inspector's Auto label matches decode.
    let rotation_degrees =
        crate::decoder::display_transform_for_stream(&stream).degrees_cw() as i32;
    Ok(DetectedVideoTags {
        fps,
        color_matrix: matrix_label_for_coeffs(coeffs).to_string(),
        color_range: if full_range {
            "full".to_string()
        } else {
            "limited".to_string()
        },
        rotation_degrees,
    })
}

/// Apply explicit matrix/range details to a swscale context.
/// Must be called after `Context::get`; safe to call again when the
/// values change (libswscale re-inits only on a real change).
#[cfg(feature = "ffmpeg")]
pub fn configure_scaler(
    ctx: &mut ffmpeg_next::software::scaling::context::Context,
    src_coeffs: i32,
    src_full_range: bool,
    dst_coeffs: i32,
    dst_full_range: bool,
) {
    // SAFETY: ctx is a live SwsContext created by Context::get.
    // sws_getCoefficients returns pointers to static tables, and
    // sws_setColorspaceDetails copies them (brightness 0, unity
    // contrast/saturation = 1<<16 each, the libswscale defaults).
    unsafe {
        let inv_table = ffmpeg_next::sys::sws_getCoefficients(src_coeffs);
        let table = ffmpeg_next::sys::sws_getCoefficients(dst_coeffs);
        ffmpeg_next::sys::sws_setColorspaceDetails(
            ctx.as_mut_ptr(),
            inv_table,
            if src_full_range { 1 } else { 0 },
            table,
            if dst_full_range { 1 } else { 0 },
            0,
            1 << 16,
            1 << 16,
        );
    }
}

/// Map a resolved coefficient table back to its colour-space tag
/// (for writing stream/encoder metadata that matches the pixels).
#[cfg(feature = "ffmpeg")]
pub fn space_for_coeffs(coeffs: i32) -> ffmpeg_next::color::Space {
    use ffmpeg_next::color::Space;
    match coeffs {
        COEFFS_BT709 => Space::BT709,
        COEFFS_BT2020 => Space::BT2020NCL,
        COEFFS_SMPTE240 => Space::SMPTE240M,
        _ => Space::SMPTE170M,
    }
}

/// Tag an encoder context with a matrix/range so the encoder
/// writes them into the bitstream (H.264 SPS VUI, MediaCodec
/// colour-format metadata, …). Call before `open`.
#[cfg(feature = "ffmpeg")]
pub fn tag_encoder_with(
    encoder: &mut ffmpeg_next::codec::encoder::video::Video,
    coeffs: i32,
    full_range: bool,
) {
    encoder.set_colorspace(space_for_coeffs(coeffs));
    encoder.set_color_range(if full_range {
        ffmpeg_next::color::Range::JPEG
    } else {
        ffmpeg_next::color::Range::MPEG
    });
}

/// Tag an encoder context with the delivery description (BT.709
/// limited). Call before `open`.
#[cfg(feature = "ffmpeg")]
pub fn tag_encoder(encoder: &mut ffmpeg_next::codec::encoder::video::Video) {
    tag_encoder_with(encoder, DELIVERY_COEFFS, DELIVERY_FULL_RANGE);
}

/// Tag a frame with a full colour description. Encoders that read
/// frame properties (and muxers copying codec parameters) then
/// agree with the encoder-context tags above.
#[cfg(feature = "ffmpeg")]
pub fn tag_frame_with(frame: &mut ffmpeg_next::frame::Video, coeffs: i32, full_range: bool) {
    use ffmpeg_next::color::{Primaries, TransferCharacteristic};
    frame.set_color_space(space_for_coeffs(coeffs));
    frame.set_color_range(if full_range {
        ffmpeg_next::color::Range::JPEG
    } else {
        ffmpeg_next::color::Range::MPEG
    });
    let (primaries, trc) = match coeffs {
        COEFFS_BT2020 => (Primaries::BT2020, TransferCharacteristic::BT2020_10),
        COEFFS_SMPTE240 => (Primaries::SMPTE240M, TransferCharacteristic::SMPTE240M),
        COEFFS_BT709 => (Primaries::BT709, TransferCharacteristic::BT709),
        _ => (Primaries::SMPTE170M, TransferCharacteristic::SMPTE170M),
    };
    frame.set_color_primaries(primaries);
    frame.set_color_transfer_characteristic(trc);
}

/// Tag a frame with the delivery description (BT.709 limited).
#[cfg(feature = "ffmpeg")]
pub fn tag_delivery_frame(frame: &mut ffmpeg_next::frame::Video) {
    tag_frame_with(frame, DELIVERY_COEFFS, DELIVERY_FULL_RANGE);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tagged_matrices_are_honoured() {
        assert_eq!(resolve_coeffs(MatrixTag::Bt709, 480), COEFFS_BT709);
        assert_eq!(resolve_coeffs(MatrixTag::Bt2020, 1080), COEFFS_BT2020);
        assert_eq!(resolve_coeffs(MatrixTag::Smpte240, 1080), COEFFS_SMPTE240);
        assert_eq!(resolve_coeffs(MatrixTag::Other601, 2160), COEFFS_BT601);
    }

    #[test]
    fn untagged_falls_back_by_height() {
        assert_eq!(resolve_coeffs(MatrixTag::Unspecified, 480), COEFFS_BT601);
        assert_eq!(resolve_coeffs(MatrixTag::Unspecified, 576), COEFFS_BT601);
        assert_eq!(resolve_coeffs(MatrixTag::Unspecified, 577), COEFFS_BT709);
        assert_eq!(resolve_coeffs(MatrixTag::Unspecified, 2160), COEFFS_BT709);
    }

    #[test]
    fn overrides_win_over_tags() {
        // Auto keeps tag resolution (incl. the untagged heuristic).
        assert_eq!(
            resolve_coeffs_with_override(
                MatrixTag::Bt709,
                240,
                ColorMatrixOverride::Auto
            ),
            COEFFS_BT709
        );
        assert_eq!(
            resolve_coeffs_with_override(
                MatrixTag::Unspecified,
                240,
                ColorMatrixOverride::Auto
            ),
            COEFFS_BT601
        );
        // Forced values win over any tag.
        assert_eq!(
            resolve_coeffs_with_override(
                MatrixTag::Bt709,
                1080,
                ColorMatrixOverride::Bt601
            ),
            COEFFS_BT601
        );
        assert_eq!(
            resolve_coeffs_with_override(
                MatrixTag::Other601,
                480,
                ColorMatrixOverride::Bt2020
            ),
            COEFFS_BT2020
        );
        assert!(resolve_full_range_with_override(
            RangeTag::Limited,
            false,
            ColorRangeOverride::Full
        ));
        assert!(!resolve_full_range_with_override(
            RangeTag::Full,
            true,
            ColorRangeOverride::Limited
        ));
        assert!(resolve_full_range_with_override(
            RangeTag::Unspecified,
            true,
            ColorRangeOverride::Auto
        ));
    }

    #[test]
    fn interpretation_defaults_and_fps_conform() {
        let auto = FootageInterpretation::default();
        assert!(auto.is_auto());
        assert_eq!(auto.fps, None);
        assert_eq!(auto.conform_source_time_ms(12345), 12345);
        assert_eq!(auto.resolved_fps(29.97), 29.97);
        assert_eq!(auto.resolved_rotation_degrees(-90), 270);

        // 24 fps grid: 1000ms is exactly on-grid; 1020ms snaps to
        // frame 24 (1000ms) or 25 (1041.67ms) — nearest is 1000.
        let forced = FootageInterpretation {
            fps: Some(24.0),
            ..Default::default()
        };
        assert!(!forced.is_auto());
        assert_eq!(forced.conform_source_time_ms(1000), 1000);
        assert_eq!(forced.conform_source_time_ms(1020), 1000);
        assert_eq!(forced.conform_source_time_ms(1030), 1042);
        assert_eq!(forced.resolved_fps(29.97), 24.0);
        assert_ne!(forced.cache_key_component(), auto.cache_key_component());
    }

    #[test]
    fn rotation_override_wins_and_displaymatrix_parses() {
        let manual = FootageInterpretation {
            rotation: RotationOverride::Deg90,
            ..Default::default()
        };
        assert_eq!(manual.resolved_rotation_degrees(270), 90);
        assert_eq!(manual.manual_rotation_degrees(), Some(90));

        // Portrait-phone tkhd matrix a=0 b=1 c=-1 d=0 (×2^16).
        let mut data = Vec::new();
        for value in [0i32, 0x10000, 0, -0x10000, 0, 0, 0, 0, 0x40000000] {
            data.extend_from_slice(&value.to_ne_bytes());
        }
        assert_eq!(rotation_from_displaymatrix(&data), Some(90));
        // Identity.
        let mut identity = Vec::new();
        for value in [0x10000i32, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000] {
            identity.extend_from_slice(&value.to_ne_bytes());
        }
        assert_eq!(rotation_from_displaymatrix(&identity), Some(0));
        assert_eq!(rotation_from_displaymatrix(&[0u8; 8]), None);
    }

    #[test]
    fn interpretation_serde_round_trip_and_legacy_absence() {
        let forced = FootageInterpretation {
            color_matrix: ColorMatrixOverride::Bt601,
            color_range: ColorRangeOverride::Full,
            rotation: RotationOverride::Deg180,
            fps: Some(23.976),
        };
        let json = serde_json::to_string(&forced).unwrap();
        let back: FootageInterpretation = serde_json::from_str(&json).unwrap();
        assert_eq!(back, forced);

        // Legacy payloads without the fields load as Auto.
        let legacy: FootageInterpretation = serde_json::from_str("{}").unwrap();
        assert!(legacy.is_auto());
        let auto_json = serde_json::to_string(&FootageInterpretation::default()).unwrap();
        let auto_back: FootageInterpretation = serde_json::from_str(&auto_json).unwrap();
        assert!(auto_back.is_auto());
    }

    #[cfg(feature = "ffmpeg")]
    #[test]
    fn forced_matrix_changes_decoded_pixel_of_tagged_frame() {
        use ffmpeg_next as ffmpeg;
        ffmpeg::init().unwrap();
        // BT.709-limited YUV420 encoding of pure red (63,102,240):
        // decoding with the 709 matrix returns red; forcing the 601
        // override must measurably shift the pixel — this is the
        // scaler-policy contract the decoders now honour.
        let mut src = ffmpeg::frame::Video::new(ffmpeg::format::Pixel::YUV420P, 16, 16);
        for plane in 0..3 {
            for byte in src.data_mut(plane).iter_mut() {
                *byte = match plane {
                    0 => 63,
                    1 => 102,
                    _ => 240,
                };
            }
        }
        src.set_color_space(ffmpeg::color::Space::BT709);
        src.set_color_range(ffmpeg::color::Range::MPEG);

        let decode_with = |interpretation: &FootageInterpretation| -> [u8; 4] {
            let (coeffs, full) = resolve_for_frame_with_override(
                src.color_space(),
                src.color_range(),
                src.format(),
                src.height(),
                interpretation,
            );
            let mut scaler = ffmpeg::software::scaling::context::Context::get(
                ffmpeg::format::Pixel::YUV420P,
                16,
                16,
                ffmpeg::format::Pixel::RGBA,
                16,
                16,
                ffmpeg::software::scaling::Flags::BILINEAR,
            )
            .unwrap();
            configure_scaler(&mut scaler, coeffs, full, coeffs, true);
            let mut out = ffmpeg::frame::Video::empty();
            scaler.run(&src, &mut out).unwrap();
            let mut px = [0u8; 4];
            px.copy_from_slice(&out.data(0)[..4]);
            px
        };

        let auto = decode_with(&FootageInterpretation::default());
        assert!((auto[0] as i32 - 255).abs() <= 3, "auto R {:?}", auto);
        assert!(auto[1] <= 3 && auto[2] <= 3, "auto G/B {:?}", auto);

        let forced = FootageInterpretation {
            color_matrix: ColorMatrixOverride::Bt601,
            ..Default::default()
        };
        let wrong = decode_with(&forced);
        let drift: i32 = auto
            .iter()
            .zip(&wrong)
            .map(|(a, b)| (*a as i32 - *b as i32).abs())
            .sum();
        assert!(drift > 20, "601 override barely moved pixel: {auto:?} -> {wrong:?}");
    }

    #[test]
    fn range_resolution() {
        assert!(resolve_full_range(RangeTag::Full, false));
        assert!(!resolve_full_range(RangeTag::Limited, true));
        assert!(resolve_full_range(RangeTag::Unspecified, true));
        assert!(!resolve_full_range(RangeTag::Unspecified, false));
    }

    /// Reference BT.709 limited YUV→RGB inverse, for the synthetic
    /// frame test below. This is the mathematical contract the
    /// scaler is configured to implement (verified against
    /// libswscale's table-1 coefficients); it cannot run swscale
    /// without the ffmpeg feature, so the integration itself is
    /// compile-checked for Android and needs device confirmation.
    fn bt709_limited_yuv_to_rgb(y: f32, cb: f32, cr: f32) -> [i32; 3] {
        // Limited-range expansion folded into the 709 inverse.
        let y = (y - 16.0) * 255.0 / 219.0;
        let cb = (cb - 128.0) * 255.0 / 224.0;
        let cr = (cr - 128.0) * 255.0 / 224.0;
        [
            (y + 1.5748 * cr).round() as i32,
            (y - 0.1873 * cb - 0.4681 * cr).round() as i32,
            (y + 1.8556 * cb).round() as i32,
        ]
    }

    #[test]
    fn synthetic_bt709_limited_red_round_trips_and_601_would_miss() {
        // Pure sRGB red (255,0,0) encoded as BT.709 limited YUV420:
        // Y=63, Cb=102, Cr=240 (see export scalar tests). Decoding
        // with the *709* matrix returns red; decoding the same codes
        // with BT.601 inverse coefficients visibly shifts green/blue.
        let (y, u, v) = (63.0f32, 102.0f32, 240.0f32);
        let rgb = bt709_limited_yuv_to_rgb(y, u, v);
        assert!((rgb[0] - 255).abs() <= 3, "R {rgb:?}");
        assert!(rgb[1].abs() <= 3, "G {rgb:?}");
        assert!(rgb[2].abs() <= 3, "B {rgb:?}");

        // BT.601 inverse of the same codes (the old unconditional
        // swscale default) — must land measurably elsewhere, which
        // is exactly the preview/export hue error being fixed.
        let yy = (y - 16.0) * 255.0 / 219.0;
        let cb = (u - 128.0) * 255.0 / 224.0;
        let cr = (v - 128.0) * 255.0 / 224.0;
        let wrong = [
            (yy + 1.596 * cr).round() as i32,
            (yy - 0.391 * cb - 0.813 * cr).round() as i32,
            (yy + 2.018 * cb).round() as i32,
        ];
        let drift: i32 = rgb.iter().zip(&wrong).map(|(a, b)| (a - b).abs()).sum();
        assert!(drift > 20, "601 decode of 709 codes drifted only {drift}: {wrong:?}");
    }
}
