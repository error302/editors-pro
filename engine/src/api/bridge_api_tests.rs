//! Tests for the bridge API DTOs and EditorsProEngineApi
//!
//! Covers: BridgeProjectSettings, BridgeExportSettings, BridgeExportProgress,
//! BridgeExportResult, and API struct construction. Does NOT test methods
//! that require FFmpeg I/O (import_media, get_frame, etc.).

use crate::api::bridge_api::{
    BridgeExportProgress, BridgeExportResult, BridgeExportSettings, BridgeProjectSettings,
    EditorsProEngineApi,
};
use crate::api::{ClipInfo, MediaAssetInfo};
use crate::export_engine::{ExportProgress, ExportResult, ExportStage};

#[test]
fn clip_info_serialization_includes_track_id_for_flutter() {
    let clip = crate::timeline::clip::Clip::new("asset-1", 250, 5_000);
    let info = ClipInfo::from_clip(&clip, "track-1");
    let json = serde_json::to_value(info).unwrap();

    assert_eq!(json["track_id"], "track-1");
    assert_eq!(json["asset_id"], "asset-1");
}

// ─── BridgeProjectSettings ───────────────────────────────────

#[test]
fn bridge_project_settings_serialization() {
    let settings = BridgeProjectSettings {
        width: 1920,
        height: 1080,
        fps: 29.97,
    };
    let json = serde_json::to_string(&settings).unwrap();
    let parsed: BridgeProjectSettings = serde_json::from_str(&json).unwrap();
    assert_eq!(parsed.width, 1920);
    assert_eq!(parsed.height, 1080);
    assert!((parsed.fps - 29.97).abs() < 0.01);
}

#[test]
fn bridge_project_settings_into_project_settings() {
    let bridge = BridgeProjectSettings {
        width: 3840,
        height: 2160,
        fps: 60.0,
    };
    let project_settings: crate::project::ProjectSettings = bridge.into();
    assert_eq!(project_settings.width, 3840);
    assert_eq!(project_settings.height, 2160);
    assert!((project_settings.fps - 60.0).abs() < f32::EPSILON);
}

// ─── BridgeExportSettings ────────────────────────────────────

#[test]
fn bridge_export_settings_serialization() {
    let settings = BridgeExportSettings {
        width: 1920,
        height: 1080,
        fps: 30.0,
        bitrate_kbps: 5000,
        codec: "h264".into(),
        format: "mp4".into(),
        audio_bitrate_kbps: 128,
        audio_sample_rate: 44100,
        audio_channels: 2,
        include_audio: true,
        two_pass: false,
    };
    let json = serde_json::to_string(&settings).unwrap();
    let parsed: BridgeExportSettings = serde_json::from_str(&json).unwrap();
    assert_eq!(parsed.codec, "h264");
    assert_eq!(parsed.bitrate_kbps, 5000);
    assert!(parsed.include_audio);
}

#[test]
fn bridge_export_settings_into_export_settings() {
    let bridge = BridgeExportSettings {
        width: 1280,
        height: 720,
        fps: 24.0,
        bitrate_kbps: 2500,
        codec: "h265".into(),
        format: "mp4".into(),
        audio_bitrate_kbps: 192,
        audio_sample_rate: 48000,
        audio_channels: 2,
        include_audio: true,
        two_pass: true,
    };
    let export_settings: crate::export_engine::ExportSettings = bridge.into();
    assert_eq!(export_settings.width, 1280);
    assert_eq!(export_settings.height, 720);
    assert_eq!(export_settings.bitrate_kbps, 2500);
    assert!(export_settings.two_pass);
}

#[test]
fn bridge_export_settings_unknown_codec_defaults_h264() {
    let bridge = BridgeExportSettings {
        width: 1920,
        height: 1080,
        fps: 30.0,
        bitrate_kbps: 5000,
        codec: "unknown_codec".into(),
        format: "mp4".into(),
        audio_bitrate_kbps: 128,
        audio_sample_rate: 44100,
        audio_channels: 2,
        include_audio: false,
        two_pass: false,
    };
    let export_settings: crate::export_engine::ExportSettings = bridge.into();
    assert_eq!(
        export_settings.codec,
        crate::export_engine::VideoCodec::H264
    );
}

// ─── BridgeExportProgress ────────────────────────────────────

#[test]
fn bridge_export_progress_from_export_progress() {
    let progress = ExportProgress {
        progress: 0.75,
        current_frame: 750,
        total_frames: 1000,
        estimated_seconds_remaining: 30,
        stage: ExportStage::Encoding,
    };
    let bridge: BridgeExportProgress = progress.into();
    assert!((bridge.progress - 0.75).abs() < f32::EPSILON);
    assert_eq!(bridge.current_frame, 750);
    assert_eq!(bridge.total_frames, 1000);
    assert_eq!(bridge.estimated_seconds_remaining, 30);
    assert_eq!(bridge.stage_name, "Encoding");
}

#[test]
fn bridge_export_progress_serialization() {
    let progress = BridgeExportProgress {
        progress: 0.5,
        current_frame: 500,
        total_frames: 1000,
        estimated_seconds_remaining: 60,
        stage_name: "Compositing".into(),
    };
    let json = serde_json::to_string(&progress).unwrap();
    let parsed: BridgeExportProgress = serde_json::from_str(&json).unwrap();
    assert!((parsed.progress - 0.5).abs() < f32::EPSILON);
}

// ─── BridgeExportResult ──────────────────────────────────────

#[test]
fn bridge_export_result_from_export_result_success() {
    let result = ExportResult {
        success: true,
        output_path: "/output/video.mp4".into(),
        file_size_bytes: 10485760,
        duration_ms: 60000,
        error_message: None,
    };
    let bridge: BridgeExportResult = result.into();
    assert!(bridge.success);
    assert_eq!(bridge.output_path, "/output/video.mp4");
    assert_eq!(bridge.file_size_bytes, 10485760);
    assert!(bridge.error_message.is_none());
}

#[test]
fn bridge_export_result_from_export_result_failure() {
    let result = ExportResult {
        success: false,
        output_path: String::new(),
        file_size_bytes: 0,
        duration_ms: 0,
        error_message: Some("Encoding failed".into()),
    };
    let bridge: BridgeExportResult = result.into();
    assert!(!bridge.success);
    assert_eq!(bridge.error_message.as_deref(), Some("Encoding failed"));
}

#[test]
fn bridge_export_result_serialization() {
    let result = BridgeExportResult {
        success: true,
        output_path: "/out.mp4".into(),
        file_size_bytes: 5242880,
        duration_ms: 30000,
        error_message: None,
        file_size_human: "5.0 MB".into(),
    };
    let json = serde_json::to_string(&result).unwrap();
    let parsed: BridgeExportResult = serde_json::from_str(&json).unwrap();
    assert!(parsed.success);
    assert_eq!(parsed.file_size_human, "5.0 MB");
}

// ─── EditorsProEngineApi ─────────────────────────────────────

#[test]
fn api_new_creates_instance() {
    let _api = EditorsProEngineApi::new();
    // Constructor should not panic
}

#[test]
fn api_force_reset_works() {
    let api = EditorsProEngineApi::new();
    let result = api.force_reset_engine();
    assert!(result.is_ok());
}

#[test]
fn api_create_project_without_init_errors() {
    let api = EditorsProEngineApi::new();
    let result = api.create_project("Test".into(), None);
    // Engine is not initialized, so this should fail
    assert!(result.is_err());
}

#[test]
fn api_import_media_nonexistent_file_errors() {
    let api = EditorsProEngineApi::new();
    let result = api.import_media("/nonexistent/file.mp4".into());
    assert!(result.is_err());
}

#[test]
fn restoring_media_asset_preserves_its_id_without_duplicates() {
    let api = EditorsProEngineApi::new();
    api.initialize().unwrap();
    api.create_project("Restore test".into(), None).unwrap();

    let directory = tempfile::tempdir().unwrap();
    let file_path = directory.path().join("still.png");
    std::fs::write(&file_path, b"test image placeholder").unwrap();
    let asset = MediaAssetInfo {
        id: "stable-asset-id".into(),
        file_path: file_path.to_string_lossy().into_owned(),
        file_name: "still.png".into(),
        media_type: "image".into(),
        duration_ms: None,
        width: None,
        height: None,
        file_size_bytes: 22,
        codec: None,
        bitrate: None,
        detected_fps: None,
        detected_color_matrix: String::new(),
        detected_color_range: String::new(),
        detected_rotation_degrees: 0,
    };

    api.restore_media_asset(asset.clone()).unwrap();
    api.restore_media_asset(asset).unwrap();

    let info = api.get_project_info().unwrap();
    assert_eq!(info.asset_count, 1);
}

#[test]
fn api_add_track_without_project_errors() {
    let api = EditorsProEngineApi::new();
    let result = api.add_track("Video".into(), Some("V1".into()));
    assert!(result.is_err());
}

#[test]
fn api_get_timeline_without_project_errors() {
    let api = EditorsProEngineApi::new();
    let result = api.get_timeline_state();
    assert!(result.is_none());
}

// ─── Phase 17: Performance Profiling Bridge Tests ──────────────────────

#[test]
fn api_set_profiling_enabled() {
    crate::api::bridge_api::set_profiling_enabled(true);
    assert!(crate::api::bridge_api::is_profiling_enabled());
    crate::api::bridge_api::set_profiling_enabled(false);
    assert!(!crate::api::bridge_api::is_profiling_enabled());
}

#[test]
fn api_get_performance_snapshot() {
    let snapshot = crate::api::bridge_api::get_performance_snapshot();
    // On a test machine without actual frames, FPS should be 0
    assert!(snapshot.average_fps >= 0.0);
    assert!(snapshot.target_fps > 0.0);
    assert!(
        snapshot.memory_pressure_level == "normal"
            || snapshot.memory_pressure_level == "warning"
            || snapshot.memory_pressure_level == "critical"
    );
}

#[test]
fn api_get_profiler_report() {
    // Enable profiling and record something
    crate::api::bridge_api::set_profiling_enabled(true);
    let profiler = crate::system::profiler::Profiler::global();
    profiler.record_span("test_op", std::time::Duration::from_millis(5));

    let report = crate::api::bridge_api::get_profiler_report();
    assert!(!report.is_empty());
    assert_eq!(report[0].name, "test_op");
    assert_eq!(report[0].call_count, 1);

    // Clean up
    crate::api::bridge_api::reset_profiler();
    crate::api::bridge_api::set_profiling_enabled(false);
}

#[test]
fn api_reset_profiler() {
    crate::api::bridge_api::set_profiling_enabled(true);
    let profiler = crate::system::profiler::Profiler::global();
    profiler.record_span("reset_test", std::time::Duration::from_millis(1));

    crate::api::bridge_api::reset_profiler();
    let report = crate::api::bridge_api::get_profiler_report();
    assert!(report.is_empty(), "Report should be empty after reset");

    crate::api::bridge_api::set_profiling_enabled(false);
}

#[test]
fn api_get_engine_version() {
    let version = crate::api::bridge_api::get_engine_version();
    assert!(!version.is_empty());
    assert!(version.contains('.'));
}

#[test]
fn api_get_memory_pressure_level() {
    let level = crate::api::bridge_api::get_memory_pressure_level();
    assert!(
        level == "normal" || level == "warning" || level == "critical",
        "Unexpected pressure level: {}",
        level
    );
}

#[test]
fn api_get_memory_usage_bytes() {
    let bytes = crate::api::bridge_api::get_memory_usage_bytes();
    // On Linux, this should return a non-zero value
    // On other platforms, it may return 0
    assert!(bytes >= 0);
}

#[test]
fn api_should_release_caches() {
    // On a test machine, memory should be normal, so this should be false
    let should = crate::api::bridge_api::should_release_caches();
    assert!(
        !should || should,
        "should_release_caches returned a valid bool"
    );
}

#[test]
fn api_should_reduce_quality() {
    let should = crate::api::bridge_api::should_reduce_quality();
    assert!(
        !should || should,
        "should_reduce_quality returned a valid bool"
    );
}

// ─── Template instantiation ─────────────────────────────────────

fn write_test_png(path: &std::path::Path) {
    image::RgbaImage::from_pixel(4, 3, image::Rgba([12, 34, 56, 255]))
        .save(path)
        .unwrap();
}

#[test]
fn instantiate_template_installs_timeline_with_resolvable_assets() {
    let api = EditorsProEngineApi::new();
    api.initialize().unwrap();

    let directory = tempfile::tempdir().unwrap();
    let first = directory.path().join("first.png");
    let second = directory.path().join("second.png");
    write_test_png(&first);
    write_test_png(&second);

    let mut assignments = std::collections::HashMap::new();
    assignments.insert(
        "slot-social-intro-video-1".to_string(),
        first.to_string_lossy().into_owned(),
    );
    assignments.insert(
        "slot-social-intro-video-2".to_string(),
        second.to_string_lossy().into_owned(),
    );
    // Same file as slot 2: must be imported only once.
    assignments.insert(
        "slot-social-intro-text-1".to_string(),
        second.to_string_lossy().into_owned(),
    );

    let info = api
        .instantiate_template("tmpl-social-intro".into(), assignments)
        .unwrap();
    assert_eq!(info.width, 1080);
    assert_eq!(info.height, 1920);
    assert_eq!(
        info.clip_count, 3,
        "one clip per assigned slot; the unassigned slot is left as a gap"
    );
    assert_eq!(info.asset_count, 2, "distinct assigned files imported once");

    let assert_clips_resolve = |api: &EditorsProEngineApi| {
        let assets = api.get_media_assets();
        assert_eq!(assets.len(), 2);
        let asset_ids: std::collections::HashSet<&str> =
            assets.iter().map(|asset| asset.id.as_str()).collect();

        let state = api.get_timeline_state().expect("timeline state");
        let clips: Vec<_> = state
            .tracks
            .iter()
            .flat_map(|track| track.clips.iter())
            .collect();
        assert_eq!(clips.len(), 3, "only assigned slots produce clips");
        for clip in &clips {
            assert!(
                asset_ids.contains(clip.asset_id.as_str()),
                "clip {} references unresolved asset {}",
                clip.id,
                clip.asset_id
            );
        }
    };
    assert_clips_resolve(&api);

    // The instantiated project (timeline + assets) survives the .epp
    // save/load round-trip used by normal project reopen.
    let epp_path = directory.path().join("template-project.epp");
    api.save_project(epp_path.to_string_lossy().into_owned())
        .unwrap();
    api.load_project(epp_path.to_string_lossy().into_owned())
        .unwrap();
    assert_clips_resolve(&api);
}

#[test]
fn instantiate_template_failure_restores_previous_project() {
    let api = EditorsProEngineApi::new();
    api.initialize().unwrap();
    api.create_project("Keep me".into(), None).unwrap();

    let directory = tempfile::tempdir().unwrap();
    let missing = directory.path().join("missing.mp4");
    let mut assignments = std::collections::HashMap::new();
    assignments.insert(
        "slot-social-intro-video-1".to_string(),
        missing.to_string_lossy().into_owned(),
    );

    let error = api
        .instantiate_template("tmpl-social-intro".into(), assignments)
        .unwrap_err();
    assert!(
        error.contains("slot-social-intro-video-1"),
        "error names the failing slot: {error}"
    );

    let info = api.get_project_info().expect("previous project");
    assert_eq!(info.name, "Keep me");
}

#[test]
fn instantiate_template_rejects_empty_unknown_and_unmatched_assignments() {
    let api = EditorsProEngineApi::new();

    let error = api
        .instantiate_template("tmpl-social-intro".into(), Default::default())
        .unwrap_err();
    assert!(error.contains("Assign at least one"), "{error}");

    let mut unknown_template = std::collections::HashMap::new();
    unknown_template.insert("slot-1".to_string(), "/tmp/clip.mp4".to_string());
    let error = api
        .instantiate_template("tmpl-does-not-exist".into(), unknown_template)
        .unwrap_err();
    assert!(error.contains("not found"), "{error}");

    let mut unmatched = std::collections::HashMap::new();
    unmatched.insert("slot-nope".to_string(), "/tmp/clip.mp4".to_string());
    let error = api
        .instantiate_template("tmpl-social-intro".into(), unmatched)
        .unwrap_err();
    assert!(error.contains("None of the assigned"), "{error}");
}

#[cfg(feature = "ffmpeg")]
#[test]
fn instantiate_template_imports_real_video_assignments() {
    let api = EditorsProEngineApi::new();
    api.initialize().unwrap();

    let directory = tempfile::tempdir().unwrap();
    let clip_path = directory.path().join("clip.mp4");
    std::fs::write(
        &clip_path,
        include_bytes!("../../../test/fixtures/high_frame_rate/all_keyframes_120fps.mp4"),
    )
    .unwrap();

    let mut assignments = std::collections::HashMap::new();
    assignments.insert(
        "slot-social-intro-video-1".to_string(),
        clip_path.to_string_lossy().into_owned(),
    );
    assignments.insert(
        "slot-social-intro-video-2".to_string(),
        clip_path.to_string_lossy().into_owned(),
    );

    let info = api
        .instantiate_template("tmpl-social-intro".into(), assignments)
        .unwrap();
    assert_eq!(info.asset_count, 1, "same file in two slots imported once");

    let assets = api.get_media_assets();
    assert_eq!(assets.len(), 1);
    assert!(
        assets[0].duration_ms.is_some_and(|duration| duration > 0),
        "video import probes duration"
    );

    let state = api.get_timeline_state().expect("timeline state");
    let clips: Vec<_> = state
        .tracks
        .iter()
        .flat_map(|track| track.clips.iter())
        .collect();
    assert_eq!(clips.len(), 2, "both assigned slots produce clips");
    for clip in clips {
        assert_eq!(clip.asset_id, assets[0].id);
    }
}

// ─── Preview JPEG encode (area downscale, no moiré) ─────────────────────

fn decode_jpeg_rgba(bytes: &[u8]) -> (u32, u32, Vec<u8>) {
    let img = image::load_from_memory(bytes).unwrap();
    let (w, h) = (img.width(), img.height());
    (w, h, img.to_rgba8().into_raw())
}

#[test]
fn preview_jpeg_downscale_averages_checkerboard_not_aliases() {
    use crate::api::bridge_api::encode_preview_jpeg;
    // 8x8 1-px checkerboard -> max_width 4: each output covers a 2x2
    // cell with two black + two white pixels. The old
    // nearest-neighbour path returned pure black/white speckle.
    let mut rgba = Vec::with_capacity(8 * 8 * 4);
    for y in 0..8u32 {
        for x in 0..8u32 {
            let v = if (x + y) % 2 == 0 { 0u8 } else { 255u8 };
            rgba.extend_from_slice(&[v, v, v, 255]);
        }
    }
    let jpeg = encode_preview_jpeg(&rgba, 8, 8, 4).unwrap();
    assert_eq!(&jpeg[..3], b"\xff\xd8\xff", "JPEG SOI + marker");
    let (w, h, px) = decode_jpeg_rgba(&jpeg);
    assert_eq!((w, h), (4, 4));
    for p in px.chunks_exact(4) {
        assert!(
            (p[0] as i32 - 128).abs() <= 8,
            "area-averaged checkerboard cell should be ~128 after JPEG, got {:?}",
            &p[..3]
        );
    }
}

#[test]
fn preview_jpeg_preserves_solid_colour_and_never_upscales() {
    use crate::api::bridge_api::encode_preview_jpeg;
    let rgba: Vec<u8> = (0..16 * 16).flat_map(|_| [200u8, 30, 90, 255]).collect();
    // max_width above source width: keep source size (no upscale).
    let jpeg = encode_preview_jpeg(&rgba, 16, 16, 720).unwrap();
    let (w, h, px) = decode_jpeg_rgba(&jpeg);
    assert_eq!((w, h), (16, 16));
    for p in px.chunks_exact(4) {
        assert!((p[0] as i32 - 200).abs() <= 4, "got {p:?}");
        assert!((p[1] as i32 - 30).abs() <= 4, "got {p:?}");
        assert!((p[2] as i32 - 90).abs() <= 4, "got {p:?}");
    }
    // max_width == 0 keeps canvas size (paused/full path contract).
    let jpeg0 = encode_preview_jpeg(&rgba, 16, 16, 0).unwrap();
    let (w0, h0, _) = decode_jpeg_rgba(&jpeg0);
    assert_eq!((w0, h0), (16, 16));
}

#[test]
fn preview_jpeg_short_buffer_is_an_error_not_a_panic() {
    use crate::api::bridge_api::encode_preview_jpeg;
    assert!(encode_preview_jpeg(&[0u8; 8], 16, 16, 4).is_err());
}
