//! Format-coverage audit fixtures (videographer import formats).
//!
//! Small generated fixtures under `tests/fixtures/format/`, produced
//! with the FFmpeg CLI from `testsrc2` patterns (provenance in
//! `tests/fixtures/format/README.md`): ProRes 422, DNxHR SQ, HEVC
//! Main10 (709 and BT.2020-tagged), AV1, VP9, full-range BT.601 MP4,
//! VFR MP4, rotation-tagged MP4 and an H.264 baseline.
//!
//! Each must probe (dimensions/duration/codec), decode a non-blank
//! frame through the hardware decoder used by preview/export, and
//! transcode to a proxy through the proxy generator.
#![cfg(feature = "ffmpeg")]

use editors_pro_engine::decoder::hardware::HardwareDecoder;
use editors_pro_engine::proxy::generator::generate_proxy;
use editors_pro_engine::proxy::ProxyQuality;
use std::path::{Path, PathBuf};

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/format")
        .join(name)
}

fn frame_is_not_blank(data: &[u8]) -> bool {
    // testsrc2 frames are colourful noise-free patterns: many distinct
    // byte values, not a constant fill.
    let mut seen = [false; 256];
    for &b in data.iter().step_by(37) {
        seen[b as usize] = true;
    }
    seen.iter().filter(|&&s| s).count() > 8
}

#[test]
fn all_format_fixtures_probe_and_decode() {
    let cases: &[(&str, &str)] = &[
        ("baseline_h264.mp4", "h264"),
        ("prores422.mov", "prores"),
        ("dnxhr.mov", "dnxhd"),
        ("hevc_main10.mp4", "hevc"),
        ("bt2020_hevc.mp4", "hevc"),
        ("av1.webm", "av1"),
        ("vp9.webm", "vp9"),
        ("gaming_bt601_full.mp4", "h264"),
        ("vfr.mp4", "h264"),
        ("rotation.mp4", "h264"),
    ];
    for (name, expected_codec) in cases {
        let path = fixture(name);
        assert!(path.exists(), "missing fixture {name}");
        let mut decoder = HardwareDecoder::new();
        decoder
            .open(path.to_str().unwrap())
            .unwrap_or_else(|e| panic!("{name}: probe/open failed: {e}"));
        let info = decoder
            .get_video_info()
            .unwrap_or_else(|| panic!("{name}: no video info after open"))
            .clone();
        assert_eq!(info.codec_name, *expected_codec, "{name}: codec");
        assert!(info.width > 0 && info.height > 0, "{name}: dims {:?}", info);
        assert!(info.duration_ms > 0, "{name}: duration {:?}", info);
        assert!(info.fps > 0.0, "{name}: fps {:?}", info);
        for &ts in &[0u64, 300, 700] {
            let frame = decoder
                .decode_frame_at(ts)
                .unwrap_or_else(|e| panic!("{name}: decode at {ts}ms failed: {e}"));
            assert_eq!(
                (frame.width, frame.height),
                (info.width, info.height),
                "{name}@{ts}: frame dims"
            );
            assert!(
                frame_is_not_blank(&frame.data),
                "{name}@{ts}: decoded frame looks blank"
            );
        }
        decoder.close();
        println!(
            "{name}: PROBE+DECODE ok {}x{} {:.2}fps {}ms codec={}",
            info.width, info.height, info.fps, info.duration_ms, info.codec_name
        );
    }
}

#[test]
fn all_format_fixtures_transcode_to_proxy() {
    let cache = tempfile::tempdir().unwrap();
    let cache_path = cache.path().to_path_buf();
    for name in [
        "baseline_h264.mp4",
        "prores422.mov",
        "dnxhr.mov",
        "hevc_main10.mp4",
        "bt2020_hevc.mp4",
        "av1.webm",
        "vp9.webm",
        "gaming_bt601_full.mp4",
        "vfr.mp4",
        "rotation.mp4",
    ] {
        let path = fixture(name);
        let metadata = generate_proxy(
            path.to_str().unwrap(),
            &format!("audit-{name}"),
            ProxyQuality::P480,
            cache_path.to_str().unwrap(),
        )
        .unwrap_or_else(|e| panic!("{name}: proxy generation failed: {e}"));
        assert!(
            Path::new(&metadata.proxy_path).exists() && metadata.file_size_bytes > 0,
            "{name}: proxy missing"
        );
        // The proxy itself must decode through the preview path.
        let mut decoder = HardwareDecoder::new();
        decoder.open(&metadata.proxy_path).unwrap();
        let frame = decoder.decode_frame_at(100).unwrap();
        assert!(frame_is_not_blank(&frame.data), "{name}: proxy frame blank");
        decoder.close();
        println!("{name}: PROXY ok -> {} ({} bytes)", metadata.proxy_path, metadata.file_size_bytes);
    }
}

/// Per-clip interpretation overrides honoured in the decoder:
/// forcing BT.601 over the BT.2020 tag must shift pixels, and a
/// manual rotation must replace (not add to) the container display
/// transform.
#[test]
fn interpret_overrides_change_decode() {
    use editors_pro_engine::decoder::color_scaler::{
        ColorMatrixOverride, FootageInterpretation, RotationOverride,
    };

    // BT.2020-tagged HEVC: Auto decodes with 2020 coefficients;
    // forcing 601 reinterprets the same codes and shifts colour.
    let path = fixture("bt2020_hevc.mp4");
    let mut decoder = HardwareDecoder::new();
    decoder.open(path.to_str().unwrap()).unwrap();
    let auto = decoder.decode_frame_at(300).unwrap();
    decoder.set_interpretation(FootageInterpretation {
        color_matrix: ColorMatrixOverride::Bt601,
        ..Default::default()
    });
    let forced = decoder.decode_frame_at(300).unwrap();
    assert_eq!((auto.width, auto.height), (forced.width, forced.height));
    let drift: u64 = auto
        .data
        .iter()
        .zip(&forced.data)
        .map(|(a, b)| a.abs_diff(*b) as u64)
        .sum();
    let mean_drift = drift / (auto.data.len() as u64).max(1);
    assert!(
        mean_drift > 2,
        "601 override over 2020 tag barely moved pixels (mean drift {mean_drift})"
    );
    decoder.close();
    println!("bt2020 override: mean channel drift {mean_drift}");

    // Rotation-tagged MP4 (stored 320x240, displaymatrix 90 CW):
    // Auto presents rotated (240x320); manual 0 keeps stored dims.
    let path = fixture("rotation.mp4");
    let mut decoder = HardwareDecoder::new();
    decoder.open(path.to_str().unwrap()).unwrap();
    let info = decoder.get_video_info().unwrap().clone();
    assert_eq!(
        (info.width, info.height),
        (240, 320),
        "rotation fixture should report displayed dims, got {}x{}",
        info.width,
        info.height
    );
    let auto = decoder.decode_frame_at(300).unwrap();
    assert_eq!((auto.width, auto.height), (240, 320));
    decoder.set_interpretation(FootageInterpretation {
        rotation: RotationOverride::Deg0,
        ..Default::default()
    });
    let manual = decoder.decode_frame_at(300).unwrap();
    assert_eq!(
        (manual.width, manual.height),
        (320, 240),
        "manual rotation 0 must win over container displaymatrix"
    );
    decoder.close();
    println!("rotation override: auto 240x320, manual-0 320x240 OK");
}
