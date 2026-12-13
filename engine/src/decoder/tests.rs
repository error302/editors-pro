//! Tests for the decoder module — VideoInfo, FrameData, AudioData structs
//!
//! Note: SoftwareDecoder and HardwareDecoder require actual media files
//! to test open/decode operations. These tests cover the data structures
//! and edge cases that can be tested without FFmpeg file I/O.

use crate::decoder::{AudioData, FrameData, VideoInfo};

#[test]
fn frame_data_blank_creates_correct_sized_frame() {
    let frame = FrameData::blank(1920, 1080);
    assert_eq!(frame.width, 1920);
    assert_eq!(frame.height, 1080);
    assert_eq!(frame.data.len(), 1920 * 1080 * 4);
    assert!(frame.data.iter().all(|&b| b == 0));
    assert_eq!(frame.timestamp_ms, 0);
    assert!(frame.is_keyframe);
}

#[test]
fn frame_data_blank_small_dimensions() {
    let frame = FrameData::blank(2, 2);
    assert_eq!(frame.data.len(), 16); // 2*2*4
}

#[test]
fn frame_data_pixel_count() {
    let frame = FrameData::blank(1920, 1080);
    assert_eq!(frame.pixel_count(), 1920 * 1080);
}

#[test]
fn frame_data_data_size() {
    let frame = FrameData::blank(640, 480);
    assert_eq!(frame.data_size(), 640 * 480 * 4);
}

#[test]
fn video_info_serialization() {
    let info = VideoInfo {
        width: 1920,
        height: 1080,
        fps: 29.97,
        duration_ms: 60000,
        codec_name: "h264".to_string(),
        bitrate: 5000000,
        has_audio: true,
        audio_codec: Some("aac".to_string()),
        audio_sample_rate: Some(44100),
        audio_channels: Some(2),
    };

    let json = serde_json::to_string(&info).unwrap();
    let parsed: VideoInfo = serde_json::from_str(&json).unwrap();

    assert_eq!(parsed.width, 1920);
    assert_eq!(parsed.height, 1080);
    assert!((parsed.fps - 29.97).abs() < 0.01);
    assert_eq!(parsed.duration_ms, 60000);
    assert_eq!(parsed.codec_name, "h264");
    assert_eq!(parsed.bitrate, 5000000);
    assert!(parsed.has_audio);
    assert_eq!(parsed.audio_codec.as_deref(), Some("aac"));
    assert_eq!(parsed.audio_sample_rate, Some(44100));
    assert_eq!(parsed.audio_channels, Some(2));
}

#[test]
fn video_info_minimal() {
    let info = VideoInfo {
        width: 640,
        height: 480,
        fps: 30.0,
        duration_ms: 10000,
        codec_name: "vp8".to_string(),
        bitrate: 1000000,
        has_audio: false,
        audio_codec: None,
        audio_sample_rate: None,
        audio_channels: None,
    };

    let json = serde_json::to_string(&info).unwrap();
    let parsed: VideoInfo = serde_json::from_str(&json).unwrap();
    assert!(!parsed.has_audio);
    assert!(parsed.audio_codec.is_none());
}

#[test]
fn audio_data_construction() {
    let audio = AudioData {
        samples: vec![0.0, 0.5, -0.5, 1.0],
        sample_rate: 44100,
        channels: 2,
        timestamp_ms: 1000,
        duration_ms: 500,
    };

    assert_eq!(audio.samples.len(), 4);
    assert_eq!(audio.sample_rate, 44100);
    assert_eq!(audio.channels, 2);
}

#[test]
fn software_decoder_new_is_not_open() {
    use crate::decoder::software::SoftwareDecoder;
    let decoder = SoftwareDecoder::new();
    assert!(decoder.get_video_info().is_none());
    assert_eq!(decoder.current_position(), 0);
}

#[test]
fn software_decoder_close_resets_state() {
    use crate::decoder::software::SoftwareDecoder;
    let mut decoder = SoftwareDecoder::new();
    decoder.close(); // Should not panic
    assert!(decoder.get_video_info().is_none());
}

#[test]
fn hardware_decoder_new_is_not_open() {
    use crate::decoder::hardware::HardwareDecoder;
    let decoder = HardwareDecoder::new();
    assert!(decoder.get_video_info().is_none());
    assert_eq!(decoder.get_duration(), 0);
}

#[test]
fn hardware_decoder_close_resets_state() {
    use crate::decoder::hardware::HardwareDecoder;
    let mut decoder = HardwareDecoder::new();
    decoder.close(); // Should not panic
    assert!(decoder.get_video_info().is_none());
    assert_eq!(decoder.get_duration(), 0);
}

#[test]
fn hardware_decoder_decode_not_open_errors() {
    use crate::decoder::hardware::HardwareDecoder;
    let mut decoder = HardwareDecoder::new();
    let error = decoder.decode_frame_at(1000).unwrap_err();
    #[cfg(feature = "ffmpeg")]
    assert_eq!(error, "Decoder is not open");
    #[cfg(not(feature = "ffmpeg"))]
    assert_eq!(error, "FFmpeg is not available. Enable the 'ffmpeg' feature.");
}

#[test]
fn hardware_decoder_thumbnails_not_open_errors() {
    use crate::decoder::hardware::HardwareDecoder;
    let mut decoder = HardwareDecoder::new();
    let result = decoder.generate_thumbnails(5);
    assert!(result.is_err());
}

#[test]
fn frame_data_equality_by_value() {
    let f1 = FrameData::blank(100, 100);
    let f2 = FrameData::blank(100, 100);
    assert_eq!(f1.width, f2.width);
    assert_eq!(f1.height, f2.height);
    assert_eq!(f1.data, f2.data);
}

// ─── Task A: timestamp basis helpers ───────────────────────────────────────

#[test]
fn pts_to_ms_shifts_by_start_offset() {
    use crate::decoder::pts_to_ms;
    // 1.5s offset, tb 1/12800 (the -itsoffset fixture): first frame -> 0.
    assert_eq!(pts_to_ms(19200, 1, 12800, 1500), 0);
    assert_eq!(pts_to_ms(19200 + 12800, 1, 12800, 1500), 1000);
    // Zero offset identity.
    assert_eq!(pts_to_ms(90000, 1, 90000, 0), 1000);
    assert_eq!(pts_to_ms(45000, 1, 90000, 0), 500);
    // NTSC-ish rational tb 1001/30000: 30 ticks = 1.001s.
    assert_eq!(pts_to_ms(30, 1001, 30000, 0), 1001);
}

#[test]
fn pts_to_ms_clamps_negative_and_invalid() {
    use crate::decoder::pts_to_ms;
    // Frame before the offset (edit-list pre-roll) clamps to 0.
    assert_eq!(pts_to_ms(0, 1, 12800, 1500), 0);
    assert_eq!(pts_to_ms(-5000, 1, 90000, 0), 0);
    // Negative start offset (edit list) shifts timestamps up.
    assert_eq!(pts_to_ms(0, 1, 1000, -250), 250);
    // Invalid time bases yield 0 rather than dividing by garbage.
    assert_eq!(pts_to_ms(12345, 1, 0, 0), 0);
    assert_eq!(pts_to_ms(12345, 0, 90000, 0), 0);
}

#[test]
fn source_ms_to_av_time_base_is_inverse_of_pts_shift() {
    use crate::decoder::source_ms_to_av_time_base;
    assert_eq!(source_ms_to_av_time_base(0, 1500), 1_500_000);
    assert_eq!(source_ms_to_av_time_base(500, 1500), 2_000_000);
    assert_eq!(source_ms_to_av_time_base(500, 0), 500_000);
    assert_eq!(source_ms_to_av_time_base(500, -250), 250_000);
    // Saturates instead of overflowing on absurd inputs.
    assert_eq!(source_ms_to_av_time_base(u64::MAX, 0), i64::MAX);
}

#[test]
fn duration_helpers_treat_nopts_as_zero() {
    use crate::decoder::{av_time_base_to_ms, stream_duration_to_ms};
    assert_eq!(av_time_base_to_ms(i64::MIN), 0);
    assert_eq!(av_time_base_to_ms(-5), 0);
    assert_eq!(av_time_base_to_ms(2_000_000), 2000);
    assert_eq!(stream_duration_to_ms(i64::MIN, 1, 12800), 0);
    assert_eq!(stream_duration_to_ms(25600, 1, 12800), 2000);
    assert_eq!(stream_duration_to_ms(25600, 1, 0), 0);
}

// ─── Task B: display rotation helpers ──────────────────────────────────────

fn gray_frame(w: u32, h: u32, pixels: &[u8]) -> FrameData {
    let mut frame = FrameData::blank(w, h);
    for (i, v) in pixels.iter().enumerate() {
        frame.data[i * 4] = *v;
        frame.data[i * 4 + 1] = *v;
        frame.data[i * 4 + 2] = *v;
        frame.data[i * 4 + 3] = 255;
    }
    frame
}

fn gray_pixels(frame: &FrameData) -> Vec<u8> {
    frame.data.chunks_exact(4).map(|p| p[0]).collect()
}

#[test]
fn rotation_pixel_remaps_match_expected_grids() {
    use crate::decoder::DisplayTransform::*;
    // Stored 3x2 (w=3,h=2):
    //   1 2 3
    //   4 5 6
    let stored = [1u8, 2, 3, 4, 5, 6];

    let mut f = gray_frame(3, 2, &stored);
    f.apply_display_transform(Rot0);
    assert_eq!((f.width, f.height), (3, 2));
    assert_eq!(gray_pixels(&f), stored);

    let mut f = gray_frame(3, 2, &stored);
    f.apply_display_transform(Clockwise90);
    assert_eq!((f.width, f.height), (2, 3));
    //   4 1
    //   5 2
    //   6 3
    assert_eq!(gray_pixels(&f), [4, 1, 5, 2, 6, 3]);

    let mut f = gray_frame(3, 2, &stored);
    f.apply_display_transform(Rot180);
    assert_eq!((f.width, f.height), (3, 2));
    assert_eq!(gray_pixels(&f), [6, 5, 4, 3, 2, 1]);

    let mut f = gray_frame(3, 2, &stored);
    f.apply_display_transform(Clockwise270);
    assert_eq!((f.width, f.height), (2, 3));
    //   3 6
    //   2 5
    //   1 4
    assert_eq!(gray_pixels(&f), [3, 6, 2, 5, 1, 4]);

    // Mirrored is a documented no-op.
    let mut f = gray_frame(3, 2, &stored);
    f.apply_display_transform(Mirrored);
    assert_eq!((f.width, f.height), (3, 2));
    assert_eq!(gray_pixels(&f), stored);
}

#[test]
fn display_matrix_decomposition_matches_av_display_rotation_set() {
    use crate::decoder::{display_transform_from_matrix, DisplayTransform::*};
    // Matrices as produced by av_display_rotation_set(angle)
    // (16.16 fixed point, 1<<30 at [8]); verified against ffmpeg CLI
    // autorotation: set(90) presents rotated 90° clockwise.
    let identity = [65536, 0, 0, 0, 65536, 0, 0, 0, 1 << 30];
    assert_eq!(display_transform_from_matrix(&identity), Some(Rot0));
    let set90 = [0, 65536, 0, -65536, 0, 0, 0, 0, 1 << 30];
    assert_eq!(display_transform_from_matrix(&set90), Some(Clockwise90));
    let set180 = [-65536, 0, 0, 0, -65536, 0, 0, 0, 1 << 30];
    assert_eq!(display_transform_from_matrix(&set180), Some(Rot180));
    let set270 = [0, -65536, 0, 65536, 0, 0, 0, 0, 1 << 30];
    assert_eq!(display_transform_from_matrix(&set270), Some(Clockwise270));
    // Horizontal mirror (det < 0) is reported, not silently rotated.
    let mirrored = [-65536, 0, 0, 0, 65536, 0, 0, 0, 1 << 30];
    assert_eq!(display_transform_from_matrix(&mirrored), Some(Mirrored));
    // Singular matrix -> None.
    assert_eq!(display_transform_from_matrix(&[0; 9]), None);
}

#[test]
fn legacy_rotate_tag_parsing() {
    use crate::decoder::{display_transform_from_rotate_tag, DisplayTransform::*};
    assert_eq!(display_transform_from_rotate_tag("90"), Some(Clockwise90));
    assert_eq!(display_transform_from_rotate_tag("180"), Some(Rot180));
    assert_eq!(display_transform_from_rotate_tag("270"), Some(Clockwise270));
    assert_eq!(display_transform_from_rotate_tag("-90"), Some(Clockwise270));
    assert_eq!(display_transform_from_rotate_tag("0"), Some(Rot0));
    assert_eq!(display_transform_from_rotate_tag(" 90 "), Some(Clockwise90));
    assert_eq!(display_transform_from_rotate_tag("sideways"), None);
    assert_eq!(display_transform_from_rotate_tag(""), None);
}

// ─── cfg(ffmpeg) fixture tests ─────────────────────────────────────────────
//
// Fixtures live in engine/tests/fixtures (tiny 64x48 clips):
// - offset2s.mp4: testsrc2s remuxed with `-itsoffset 1.5 -c copy`
//   (stream start_time 1.5s, first frame pts 1.5s).
// - protat90.mp4: quadrant pattern + MP4 tkhd display matrix patched
//   to av_display_rotation_set(90) (host ffmpeg 8.1 CLI treats
//   -display_rotation as an input option that bakes rotation, so the
//   tkhd matrix was patched directly; ffprobe reports rotation=-90,
//   and CLI autorotate presents it 90° CW — the Task B ground truth).
// - h10.mp4: testsrc encoded yuv420p10le (Task D).

#[cfg(feature = "ffmpeg")]
fn fixture_path(name: &str) -> String {
    format!("{}/tests/fixtures/{}", env!("CARGO_MANIFEST_DIR"), name)
}

#[cfg(feature = "ffmpeg")]
#[test]
fn first_frame_timestamp_normalized_for_offset_container() {
    use crate::decoder::software::SoftwareDecoder;
    let mut decoder = SoftwareDecoder::new();
    decoder.open(&fixture_path("offset2s.mp4")).expect("open offset fixture");
    let info = decoder.get_video_info().expect("video info");
    assert!(
        (1900..=2100).contains(&info.duration_ms),
        "duration should stay ~2000ms, got {}",
        info.duration_ms
    );
    let frame = decoder.decode_frame_at(0).expect("decode at source 0");
    assert!(
        frame.timestamp_ms <= 100,
        "first presented frame should normalize to ~0ms, got {}",
        frame.timestamp_ms
    );
    // A mid-clip request lands on the frame actually presented then
    // (1000ms into content), not 500ms in (the old absolute-pts bug).
    let frame = decoder.decode_frame_at(1000).expect("decode at 1000ms");
    assert!(
        (950..=1100).contains(&frame.timestamp_ms),
        "frame at source 1000ms stamped {}, expected ~1000",
        frame.timestamp_ms
    );
    decoder.close();
}

#[cfg(feature = "ffmpeg")]
#[test]
fn hardware_decoder_first_frame_timestamp_normalized() {
    use crate::decoder::hardware::HardwareDecoder;
    let mut decoder = HardwareDecoder::new();
    decoder.open(&fixture_path("offset2s.mp4")).expect("open offset fixture");
    let frame = decoder.decode_frame_at(0).expect("decode at source 0");
    assert!(
        frame.timestamp_ms <= 100,
        "hardware decoder first frame stamped {}, expected ~0",
        frame.timestamp_ms
    );
    decoder.close();
}

#[cfg(feature = "ffmpeg")]
#[test]
fn rotated_fixture_reports_displayed_dims_and_upright_pixels() {
    use crate::decoder::software::SoftwareDecoder;
    let mut decoder = SoftwareDecoder::new();
    decoder.open(&fixture_path("protat90.mp4")).expect("open rotated fixture");
    let info = decoder.get_video_info().expect("video info");
    // Stored 64x48 presented 90° CW -> displayed 48x64.
    assert_eq!((info.width, info.height), (48, 64));
    let frame = decoder.decode_frame_at(0).expect("decode rotated frame");
    assert_eq!((frame.width, frame.height), (48, 64));
    let px = |x: u32, y: u32| -> [u8; 3] {
        let i = ((y * frame.width + x) * 4) as usize;
        [frame.data[i], frame.data[i + 1], frame.data[i + 2]]
    };
    // Stored quadrants TL=red TR=green BL=blue BR=white; after 90° CW
    // presentation (CLI-autorotate ground truth): TL=blue, TR=red,
    // BL=white, BR=green. Assert dominant channels (lossy YUV).
    let (w, h) = (frame.width, frame.height);
    let tl = px(4, 4);
    let tr = px(w - 5, 4);
    let bl = px(4, h - 5);
    let br = px(w - 5, h - 5);
    assert!(tl[2] > 120 && tl[0] < 100, "TL should be blue, got {tl:?}");
    assert!(tr[0] > 120 && tr[1] < 100, "TR should be red, got {tr:?}");
    assert!(bl[0] > 150 && bl[1] > 150 && bl[2] > 150, "BL should be white, got {bl:?}");
    assert!(br[1] > 120 && br[0] < 100, "BR should be green, got {br:?}");
    decoder.close();
}

#[cfg(feature = "ffmpeg")]
#[test]
fn ten_bit_source_decodes_without_green_corruption() {
    use crate::decoder::software::SoftwareDecoder;
    let mut decoder = SoftwareDecoder::new();
    decoder.open(&fixture_path("h10.mp4")).expect("open 10-bit fixture");
    let frame = decoder.decode_frame_at(0).expect("decode 10-bit frame");
    assert_eq!((frame.width, frame.height), (64, 48));
    // Not blank, and not the classic all-green 10-bit mishandle:
    // some pixels must have meaningful R and B energy.
    let (mut has_red, mut has_blue, mut varies) = (false, false, false);
    let mut prev = 0u8;
    for p in frame.data.chunks_exact(4) {
        if p[0] > 120 {
            has_red = true;
        }
        if p[2] > 120 {
            has_blue = true;
        }
        if p[0] != prev {
            varies = true;
        }
        prev = p[0];
    }
    assert!(varies, "10-bit frame decoded to a flat image");
    assert!(has_red && has_blue, "10-bit frame missing red/blue energy (green corruption?)");
    decoder.close();
}
