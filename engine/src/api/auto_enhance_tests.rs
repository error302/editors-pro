//! Tests for one-tap auto-enhancements at the engine level:
//! loudness normalization in the shared mix path (gain exactness,
//! Off = bit-identical, true-peak cap) and persistence of the
//! loudness target in project settings / .epp files.
//!
//! The pure color-match / auto-balance derivations are tested in
//! `analysis::auto_enhance`; here the color methods are exercised
//! through the engine entry points only for error honesty (missing
//! clip, same-clip match) since composed-frame rendering needs
//! decodable media.

use super::*;
use crate::audio::mixer::AudioBuffer;
use crate::project::ProjectSettings;
use crate::timeline::track::TrackType;

/// Build an engine with one audio clip whose decoded samples are
/// injected straight into the audio cache (no media file decoding).
fn engine_with_audio(samples: Vec<f32>, duration_ms: u64) -> EditorsProEngine {
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("loudness test", None).unwrap();

    let asset_id = "loudness-test-asset".to_string();
    // Direct asset record (no decode will happen: samples come from
    // the injected audio cache below, so the path is never opened).
    engine.project.as_mut().unwrap().media_assets.push(
        crate::project::MediaAsset {
            id: asset_id.clone(),
            file_path: "fixture.mp4".to_string(),
            file_name: "fixture.mp4".to_string(),
            media_type: crate::project::MediaType::Audio,
            duration_ms: Some(duration_ms),
            width: None,
            height: None,
            file_size_bytes: 0,
            codec: None,
            bitrate: None,
            import_date: 0,
            thumbnail_path: None,
            detected_fps: None,
            detected_color_matrix: String::new(),
            detected_color_range: String::new(),
            detected_rotation_degrees: 0,
        },
    );

    let track_id = engine
        .project
        .as_ref()
        .unwrap()
        .timeline()
        .tracks
        .iter()
        .find(|t| t.track_type == TrackType::Audio)
        .unwrap()
        .id
        .clone();
    engine.add_clip(&track_id, &asset_id, 0, duration_ms).unwrap();

    let mut buffer = AudioBuffer::new(44100, 2, duration_ms);
    buffer.samples = samples;
    engine.audio_cache.insert(asset_id, buffer);
    engine
}

fn constant_samples(amplitude: f32, duration_ms: u64) -> Vec<f32> {
    let frames = (44100 * duration_ms / 1000) as usize;
    vec![amplitude; frames * 2]
}

fn middle_sample(samples: &[f32]) -> f32 {
    let mid_frame = samples.len() / 4;
    samples[mid_frame * 2]
}

#[test]
fn loudness_target_gains_quiet_mix_up_by_clamped_12db() {
    let duration_ms = 1000;
    let mut engine = engine_with_audio(constant_samples(0.05, duration_ms), duration_ms);

    let off = engine.mix_audio_at_time(0, duration_ms).unwrap().samples;
    let off_mid = middle_sample(&off);
    assert!(off_mid.abs() > 0.01, "fixture mix must be audible, got {off_mid}");

    engine.set_loudness_target_lufs(Some(-14.0)).unwrap();
    let measurement = engine.measure_timeline_loudness().unwrap();
    // tanh(0.05) ≈ 0.04996 constant → LUFS ≈ −26.7 (−0.18 dB more
    // from the 30 ms cut-edge fades in the measured pass).
    assert!(
        (measurement.integrated_lufs - (-26.7)).abs() < 0.6,
        "measured {} LUFS",
        measurement.integrated_lufs
    );
    assert!(
        (measurement.gain_db - 12.0).abs() < 0.05,
        "desired +12.7 dB must clamp to +12, got {}",
        measurement.gain_db
    );

    let normalized = engine.mix_audio_at_time(0, duration_ms).unwrap().samples;
    let ratio = middle_sample(&normalized) / off_mid;
    let expected = 10.0f32.powf(12.0 / 20.0);
    assert!(
        (ratio - expected).abs() / expected < 0.02,
        "gain ratio {ratio} vs expected {expected}"
    );
}

#[test]
fn loudness_off_is_bit_identical() {
    let duration_ms = 1000;
    let mut engine = engine_with_audio(constant_samples(0.05, duration_ms), duration_ms);

    let off_before = engine.mix_audio_at_time(0, duration_ms).unwrap().samples;

    engine.set_loudness_target_lufs(Some(-14.0)).unwrap();
    let normalized = engine.mix_audio_at_time(0, duration_ms).unwrap().samples;
    assert_ne!(normalized, off_before, "normalized mix must differ");

    engine.set_loudness_target_lufs(None).unwrap();
    let off_after = engine.mix_audio_at_time(0, duration_ms).unwrap().samples;
    assert_eq!(
        off_after, off_before,
        "Off must reproduce the unnormalized mix bit-for-bit"
    );
}

#[test]
fn loudness_gain_respects_peak_ceiling_in_mix() {
    let duration_ms = 1000;
    // Quiet body (0.05) with 0.8 spikes every 100th frame: loudness
    // alone wants a large gain up, the −1.5 dBFS ceiling must cap it.
    let frames = (44100 * duration_ms / 1000) as usize;
    let mut samples = vec![0.05f32; frames * 2];
    for frame in (0..frames).step_by(100) {
        samples[frame * 2] = 0.8;
        samples[frame * 2 + 1] = 0.8;
    }
    let mut engine = engine_with_audio(samples, duration_ms);

    let off = engine.mix_audio_at_time(0, duration_ms).unwrap().samples;
    let off_peak = off.iter().fold(0.0f32, |a, &b| a.max(b.abs()));

    engine.set_loudness_target_lufs(Some(-14.0)).unwrap();
    let measurement = engine.measure_timeline_loudness().unwrap();
    let normalized = engine.mix_audio_at_time(0, duration_ms).unwrap().samples;
    let norm_peak = normalized.iter().fold(0.0f32, |a, &b| a.max(b.abs()));

    let ceiling = 10.0f32.powf(-1.5 / 20.0);
    assert!(
        norm_peak <= ceiling + 1e-4,
        "peak {norm_peak} must stay under −1.5 dBFS ({ceiling})"
    );
    assert!(norm_peak > off_peak, "gain must still move up toward target");
    // The cap bound the gain: final LUFS remains well below −14.
    let final_lufs = measurement.integrated_lufs + measurement.gain_db;
    assert!(
        final_lufs < -16.0,
        "peak-capped program must not reach −14 LUFS, landed {final_lufs} (gain {})",
        measurement.gain_db
    );
}

#[test]
fn loudness_target_setter_validates_and_getter_sanitizes() {
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("loudness validation", None).unwrap();

    assert_eq!(engine.get_loudness_target_lufs(), None);
    assert!(engine.set_loudness_target_lufs(Some(-50.0)).is_err());
    assert!(engine.set_loudness_target_lufs(Some(0.0)).is_err());
    assert!(engine.set_loudness_target_lufs(Some(f32::NAN)).is_err());
    engine.set_loudness_target_lufs(Some(-14.0)).unwrap();
    assert_eq!(engine.get_loudness_target_lufs(), Some(-14.0));

    // ProjectInfo exposes the same sanitized value to the bridge.
    let info = engine.get_project_info().unwrap();
    assert_eq!(info.loudness_target_lufs, Some(-14.0));
    let json = serde_json::to_value(&info).unwrap();
    assert_eq!(json["loudness_target_lufs"], -14.0);
}

#[test]
fn loudness_target_legacy_json_defaults_to_off() {
    // A .epp-era settings object without the field at all.
    let legacy = r##"{
        "width": 1920, "height": 1080, "fps": 30.0, "sample_rate": 44100,
        "background_color": "#000000", "auto_save_interval_ms": 30000,
        "proxy_enabled": true, "proxy_quality": "half", "master_volume": 0.5
    }"##;
    let settings: ProjectSettings = serde_json::from_str(legacy).unwrap();
    assert_eq!(settings.loudness_target_lufs, None);
    assert_eq!(settings.sanitized_loudness_target_lufs(), None);

    // A corrupt stored value reads as Off rather than NaN gain.
    let mut corrupt = settings.clone();
    corrupt.loudness_target_lufs = Some(f32::INFINITY);
    assert_eq!(corrupt.sanitized_loudness_target_lufs(), None);
    // An out-of-window finite value clamps into the supported range.
    corrupt.loudness_target_lufs = Some(-99.0);
    assert_eq!(corrupt.sanitized_loudness_target_lufs(), Some(-40.0));
}

#[test]
fn loudness_target_round_trips_through_epp() {
    let mut settings = ProjectSettings::default();
    settings.loudness_target_lufs = Some(-23.0);
    let project = crate::project::Project::with_settings("epp loudness", settings);

    let path = std::env::temp_dir().join(format!(
        "editors_pro_loudness_{}.epp",
        std::process::id()
    ));
    let _ = std::fs::remove_file(&path);
    project.save_as_epp(&path).unwrap();
    let loaded = crate::project::Project::load_from_epp(&path).unwrap();
    let _ = std::fs::remove_file(&path);

    assert_eq!(loaded.settings.loudness_target_lufs, Some(-23.0));
    assert_eq!(loaded.settings.sanitized_loudness_target_lufs(), Some(-23.0));
}

#[test]
fn color_match_and_auto_balance_reject_missing_or_same_clip() {
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("auto enhance errors", None).unwrap();

    assert!(engine.match_clip_color("nope-ref", "nope-tgt", 0).is_err());
    assert!(engine.match_clip_color("same", "same", 0).is_err());
    assert!(engine.auto_balance_clip("nope", 0).is_err());
}
