//! Persistence & data-safety audit evidence: every field/variant added to
//! the .epp format since 820b66d2 must (a) round-trip new->save->load and
//! (b) load from a legacy file that lacks the field, with the documented
//! default. Unknown enum strings from newer files must degrade instead of
//! bricking the project. Corrupted files must fail honestly and leave the
//! open project untouched.

use editors_pro_engine::api::{EditorsProEngine, MediaAssetInfo};
use editors_pro_engine::effects::markers::{Marker, MarkerColor, MarkerType};
use editors_pro_engine::effects::stabilization::{MotionVector, StabilizationTrackData};
use editors_pro_engine::effects::{Effect, EffectType, Transition, TransitionType};
use editors_pro_engine::project::{Project, ProjectSettings};
use editors_pro_engine::timeline::clip::Clip;
use editors_pro_engine::timeline::command::{Command, SetSpeedCurveCommand};
use editors_pro_engine::timeline::keyframe::Keyframe;
use editors_pro_engine::timeline::speed_curve::{EasingType, SpeedCurve, SpeedSegment};
use editors_pro_engine::timeline::track::{Track, TrackType};
use image::{Rgba, RgbaImage};

fn engine() -> EditorsProEngine {
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine
}

/// A project exercising every post-820b66d2 persisted field/variant.
fn rich_project() -> (Project, StabilizationTrackData) {
    let mut settings = ProjectSettings::default();
    settings.master_volume = 0.4;
    settings.loudness_target_lufs = Some(-14.0);
    let mut project = Project::with_settings("Rich", settings);

    let stab = StabilizationTrackData::new(
        "clip-1".into(),
        "asset-1".into(),
        0,
        0,
        1.0,
        5000,
        100,
        64,
        64,
        vec![
            MotionVector { dx: 1.0, dy: 2.0 },
            MotionVector { dx: 0.5, dy: -1.0 },
        ],
        0.5,
        false,
    );

    let mut clip = Clip::new("asset-1", 0, 5000);
    let clip_id = clip.id.clone();
    clip.speed_curve = SpeedCurve {
        segments: vec![
            SpeedSegment::new(0, 2500, 1.0, 0.5, EasingType::EaseInOut),
            SpeedSegment::new(2500, 5000, 0.5, 2.0, EasingType::Linear),
        ],
    };
    clip.effects.push(Effect {
        id: "fx-stab".into(),
        name: "Stabilization".into(),
        effect_type: EffectType::Stabilization,
        enabled: true,
        order: 0,
        parameters: vec![],
        stabilization_track: Some(stab.clone()),
    });
    clip.properties
        .insert("text_type".into(), serde_json::json!("text_overlay"));
    clip.properties
        .insert("background_color".into(), serde_json::json!("#FFFF00"));
    clip.properties
        .insert("animation".into(), serde_json::json!("pop_in"));

    let mut clip2 = Clip::new("asset-1", 5000, 1000);
    clip2.transition_in = Some(Transition::new(
        TransitionType::BarnDoors,
        600,
        &clip_id,
        &clip2.id,
    ));

    let mut track = Track::new("Video 1".into(), TrackType::Video, 0);
    track.muted = true;
    track.locked = true;
    track.visible = false;
    track.volume = 0.5;
    track.pan = 0.3;
    track.add_clip(clip);
    track.add_clip(clip2);
    project.timeline.tracks.push(track);

    let mut sync = Marker::new("sync", 100.0, MarkerColor::Blue);
    sync.marker_type = MarkerType::Sync;
    sync.comment = "av sync".into();
    let mut edit = Marker::new("cut", 200.0, MarkerColor::Green);
    edit.marker_type = MarkerType::Edit;
    project.markers = vec![sync, edit];

    (project, stab)
}

#[test]
fn new_fields_round_trip_through_epp() {
    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let (project, stab) = rich_project();
    let path = directory.path().join("rich.epp");
    project.save_as_epp(&path).unwrap();

    let loaded = Project::load_from_epp(&path).unwrap();
    assert_eq!(loaded.settings.master_volume, 0.4);
    assert_eq!(loaded.settings.loudness_target_lufs, Some(-14.0));
    assert_eq!(loaded.settings.sanitized_loudness_target_lufs(), Some(-14.0));

    let track = &loaded.timeline.tracks[0];
    assert!(track.muted, "track mute must persist");
    assert!(track.locked, "track lock must persist");
    assert!(!track.visible);
    assert!((track.volume - 0.5).abs() < 1e-6);
    assert!((track.pan - 0.3).abs() < 1e-6);

    let clip = &track.clips[0];
    assert_eq!(clip.speed_curve.segments.len(), 2);
    assert_eq!(clip.speed_curve.segments[0].easing, EasingType::EaseInOut);
    assert!((clip.speed_curve.evaluate_speed_at(0) - 1.0).abs() < 1e-6);
    assert_eq!(
        clip.effects[0].stabilization_track,
        Some(stab),
        "stabilization track must round-trip inside the effect"
    );
    assert_eq!(clip.properties["background_color"], "#FFFF00");
    assert_eq!(clip.properties["animation"], "pop_in");
    assert_eq!(clip.properties["text_type"], "text_overlay");

    let transition = track.clips[1]
        .transition_in
        .as_ref()
        .expect("new transition variant must persist");
    assert_eq!(transition.transition_type, TransitionType::BarnDoors);

    assert_eq!(loaded.markers.len(), 2);
    assert_eq!(loaded.markers[0].marker_type, MarkerType::Sync);
    assert_eq!(loaded.markers[0].comment, "av sync");
    assert_eq!(loaded.markers[1].marker_type, MarkerType::Edit);
}

#[test]
fn legacy_file_without_new_fields_loads_with_documented_defaults() {
    let (project, _) = rich_project();
    let mut json = serde_json::to_value(&project).unwrap();
    let root = json.as_object_mut().unwrap();

    // Strip every field added after the legacy baseline.
    let settings = root["settings"].as_object_mut().unwrap();
    settings.remove("master_volume");
    settings.remove("loudness_target_lufs");
    root.remove("markers");
    root.remove("render_state");

    let tracks = root["timeline"]["tracks"].as_array_mut().unwrap();
    let track = tracks[0].as_object_mut().unwrap();
    for key in ["muted", "locked", "visible", "volume", "pan"] {
        track.remove(key);
    }
    let clips = track["clips"].as_array_mut().unwrap();
    // Unknown future enum strings must degrade, not brick the load.
    clips[1]["transition_in"]["transition_type"] =
        serde_json::json!("warp_drive_from_the_future");
    let clip = clips[0].as_object_mut().unwrap();
    clip.remove("speed_curve");
    let effect = &mut clip["effects"][0];
    effect.as_object_mut().unwrap().remove("stabilization_track");
    effect["effect_type"] = serde_json::json!("warp_drive_from_the_future");

    let loaded: Project = serde_json::from_value(json).unwrap();

    assert_eq!(loaded.settings.master_volume, 1.0, "legacy master defaults to full gain");
    assert_eq!(loaded.settings.loudness_target_lufs, None, "legacy loudness defaults to Off");
    assert!(loaded.markers.is_empty());
    assert!(loaded.render_state.is_none());

    let track = &loaded.timeline.tracks[0];
    assert!(!track.muted && !track.locked && track.visible);
    assert_eq!(track.volume, 1.0);
    assert_eq!(track.pan, 0.0);

    let clip = &track.clips[0];
    assert_eq!(clip.speed_curve.segments.len(), 1);
    assert!((clip.speed() - 1.0).abs() < 1e-6, "legacy clip plays at 1x");
    assert!(clip.effects[0].stabilization_track.is_none());
    assert_eq!(
        clip.effects[0].effect_type,
        EffectType::Filter,
        "unknown future effect type degrades to Filter (skipped with a warning)"
    );
    assert_eq!(
        track.clips[1]
            .transition_in
            .as_ref()
            .unwrap()
            .transition_type,
        TransitionType::Cut,
        "unknown future transition degrades to Cut"
    );
}

#[test]
fn unknown_future_enum_strings_degrade_instead_of_bricking_the_load() {
    use editors_pro_engine::project::{MediaType, ProxyQuality};

    let curve: SpeedCurve = serde_json::from_value(serde_json::json!({
        "segments": [{ "start_ms": 0, "end_ms": 1000, "start_speed": 1.0,
                       "end_speed": 2.0, "easing": "warp_drive" }]
    }))
    .unwrap();
    assert_eq!(curve.segments[0].easing, EasingType::Linear);

    let quality: ProxyQuality =
        serde_json::from_value(serde_json::json!("warp_drive")).unwrap();
    assert_eq!(quality, ProxyQuality::Half);

    let media: MediaType =
        serde_json::from_value(serde_json::json!("warp_drive")).unwrap();
    assert_eq!(media, MediaType::Video);

    let track_type: TrackType =
        serde_json::from_value(serde_json::json!("warp_drive")).unwrap();
    assert_eq!(track_type, TrackType::Video);
}

#[test]
fn unknown_future_marker_type_degrades_to_custom() {
    let mut marker = Marker::new("future", 42.0, MarkerColor::Red);
    marker.marker_type = MarkerType::Sync;
    let mut json = serde_json::to_value(&marker).unwrap();
    json["marker_type"] = serde_json::json!("warp_drive_from_the_future");
    let loaded: Marker = serde_json::from_value(json).unwrap();
    assert_eq!(loaded.marker_type, MarkerType::Custom);
    assert_eq!(loaded.name, "future", "the marker itself must survive");
}

#[test]
fn markers_persist_between_sessions_and_never_leak_across_projects() {
    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let path = directory.path().join("markers.epp");
    let mut editing = engine();
    editing.create_project("Markers A", None).unwrap();
    editing.add_marker(
        "sync point".into(),
        100.0,
        MarkerColor::Blue,
        MarkerType::Sync,
        "align audio".into(),
    );
    editing.save_project(path.to_str().unwrap()).unwrap();

    editing.create_project("Markers B", None).unwrap();
    assert!(
        editing.get_markers().is_empty(),
        "markers from project A must not leak into project B"
    );

    editing.load_project(path.to_str().unwrap()).unwrap();
    let markers = editing.get_markers();
    assert_eq!(markers.len(), 1);
    assert_eq!(markers[0].marker_type, MarkerType::Sync);
    assert_eq!(markers[0].comment, "align audio");
}

#[test]
fn text_extras_survive_an_epp_round_trip() {
    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let path = directory.path().join("text.epp");
    let mut editing = engine();
    editing.create_project("Text extras epp", None).unwrap();
    let track = editing.add_track(TrackType::Text, None).unwrap();
    let clip = editing
        .add_text_clip(&track.id, "Caption", "Inter", 36.0, "#FFFFFF", 0.5, 0.85, 0, 1000)
        .unwrap();
    editing
        .set_text_extras(
            &clip.id,
            r##"{"background_color":"#FFFF00","background_opacity":0.9,"outline_color":"#000000","outline_width":2,"animation":"pop_in","animation_duration_ms":350}"##,
        )
        .unwrap();
    editing.save_project(path.to_str().unwrap()).unwrap();

    let mut reopened = engine();
    reopened.load_project(path.to_str().unwrap()).unwrap();
    let state = reopened.get_timeline_state().unwrap();
    let text_clip = state
        .tracks
        .iter()
        .flat_map(|t| t.clips.iter())
        .find(|c| c.id == clip.id)
        .expect("text clip must survive the round trip");
    assert_eq!(text_clip.properties["background_color"], "#FFFF00");
    assert_eq!(text_clip.properties["outline_color"], "#000000");
    assert_eq!(text_clip.properties["animation"], "pop_in");
    assert_eq!(
        text_clip.properties["animation_duration_ms"].as_f64(),
        Some(350.0)
    );
}

#[test]
fn speed_ripple_failure_leaves_timeline_untouched() {
    // Later clip carries a keyframe so far in the future that shifting it
    // by the ripple delta overflows. The retime must be rejected whole:
    // no retimed target clip, no partially shifted followers, no undo debt.
    let first = Clip::new("first", 0, 5_000);
    let first_id = first.id.clone();
    let mut second = Clip::new("second", 5_000, 1_000);
    second
        .add_keyframe("opacity", Keyframe::linear(u64::MAX - 100, 1.0))
        .unwrap();

    let mut timeline = editors_pro_engine::timeline::Timeline::new();
    let mut track = Track::new("Video".into(), TrackType::Video, 0);
    track.add_clip(first);
    track.add_clip(second);
    timeline.tracks.push(track);
    timeline.recalculate_duration();

    let before = serde_json::to_value(&timeline).unwrap();
    let mut command =
        SetSpeedCurveCommand::new(first_id.clone(), SpeedCurve::constant(0.5));
    assert!(
        command.execute(&mut timeline).is_err(),
        "overflowing ripple must reject the retime"
    );
    assert_eq!(
        serde_json::to_value(&timeline).unwrap(),
        before,
        "failed retime must not partially mutate the timeline"
    );
}

#[test]
fn source_replacement_under_stable_id_invalidates_cached_frames() {
    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let red = directory.path().join("source.png");
    RgbaImage::from_pixel(16, 16, Rgba([255, 0, 0, 255]))
        .save(&red)
        .unwrap();

    let mut editing = engine();
    editing
        .create_project(
            "Replace me",
            Some(ProjectSettings {
                width: 32,
                height: 48,
                ..Default::default()
            }),
        )
        .unwrap();
    let track = editing.add_track(TrackType::Video, None).unwrap();
    let asset = editing.import_media(red.to_str().unwrap()).unwrap();
    editing.add_clip(&track.id, &asset.id, 0, 1000).unwrap();
    let has_color = |data: &[u8], color: [u8; 4]| {
        data.chunks_exact(4).any(|pixel| pixel == color)
    };
    let frame = editing.get_frame(250).unwrap();
    assert!(
        has_color(&frame.data, [255, 0, 0, 255]),
        "precondition: red frame decoded and cached"
    );

    // Replace the source bytes at the SAME path under the same stable ID
    // (the missing-media relink / same-path swap case).
    RgbaImage::from_pixel(24, 24, Rgba([0, 0, 255, 255]))
        .save(&red)
        .unwrap();
    editing
        .restore_media_asset(MediaAssetInfo {
            id: asset.id.clone(),
            file_path: red.to_str().unwrap().into(),
            file_name: "source.png".into(),
            media_type: "image".into(),
            duration_ms: None,
            width: Some(24),
            height: Some(24),
            file_size_bytes: std::fs::metadata(&red).unwrap().len(),
            codec: None,
            bitrate: None,
            detected_fps: None,
            detected_color_matrix: String::new(),
            detected_color_range: String::new(),
            detected_rotation_degrees: 0,
        })
        .unwrap();
    let frame = editing.get_frame(250).unwrap();
    assert!(
        has_color(&frame.data, [0, 0, 255, 255]) && !has_color(&frame.data, [255, 0, 0, 255]),
        "same-path replacement must not serve the stale cached frame"
    );

    // Relink to a different file under the same stable ID.
    let green = directory.path().join("replacement.png");
    RgbaImage::from_pixel(16, 16, Rgba([0, 200, 0, 255]))
        .save(&green)
        .unwrap();
    editing
        .restore_media_asset(MediaAssetInfo {
            id: asset.id.clone(),
            file_path: green.to_str().unwrap().into(),
            file_name: "replacement.png".into(),
            media_type: "image".into(),
            duration_ms: None,
            width: Some(16),
            height: Some(16),
            file_size_bytes: std::fs::metadata(&green).unwrap().len(),
            codec: None,
            bitrate: None,
            detected_fps: None,
            detected_color_matrix: String::new(),
            detected_color_range: String::new(),
            detected_rotation_degrees: 0,
        })
        .unwrap();
    let frame = editing.get_frame(250).unwrap();
    assert!(
        has_color(&frame.data, [0, 200, 0, 255]) && !has_color(&frame.data, [0, 0, 255, 255]),
        "relinked source must render the new file, not the old one"
    );
}

#[test]
fn truncated_epp_load_fails_and_preserves_the_open_project() {
    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let path = directory.path().join("truncated.epp");
    let (project, _) = rich_project();
    project.save_as_epp(&path).unwrap();
    let bytes = std::fs::read(&path).unwrap();
    std::fs::write(&path, &bytes[..bytes.len() / 2]).unwrap();

    let mut editing = engine();
    editing.create_project("Open project", None).unwrap();
    let before_id = editing.get_project_info().unwrap().id;
    assert!(editing.load_project(path.to_str().unwrap()).is_err());
    assert_eq!(
        editing.get_project_info().unwrap().id,
        before_id,
        "a failed load must leave the open project untouched"
    );
}

/// "Interpret footage" overrides: forced values round-trip through
/// .epp; a legacy project JSON without the field loads as Auto.
#[test]
fn interpret_overrides_round_trip_through_epp_and_legacy_loads_auto() {
    use editors_pro_engine::decoder::color_scaler::{
        ColorMatrixOverride, ColorRangeOverride, FootageInterpretation,
        RotationOverride,
    };

    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let mut project = Project::with_settings("Interpret", ProjectSettings::default());
    let mut clip = Clip::new("asset-1", 0, 5000);
    clip.interpret = FootageInterpretation {
        color_matrix: ColorMatrixOverride::Bt601,
        color_range: ColorRangeOverride::Full,
        rotation: RotationOverride::Deg90,
        fps: Some(59.94),
    };
    let mut track = Track::new("Video 1".into(), TrackType::Video, 0);
    track.add_clip(clip);
    project.timeline.tracks.push(track);

    let path = directory.path().join("interpret.epp");
    project.save_as_epp(&path).unwrap();
    let loaded = Project::load_from_epp(&path).unwrap();
    let interpret = loaded.timeline.tracks[0].clips[0].interpret;
    assert_eq!(interpret.color_matrix, ColorMatrixOverride::Bt601);
    assert_eq!(interpret.color_range, ColorRangeOverride::Full);
    assert_eq!(interpret.rotation, RotationOverride::Deg90);
    assert_eq!(interpret.fps, Some(59.94));

    // Legacy: strip the field from the project JSON → Auto.
    let mut json = serde_json::to_value(&project).unwrap();
    json["timeline"]["tracks"][0]["clips"][0]
        .as_object_mut()
        .unwrap()
        .remove("interpret");
    let legacy: Project = serde_json::from_value(json).unwrap();
    assert!(legacy.timeline.tracks[0].clips[0].interpret.is_auto());
}

/// Engine write-through: set_clip_interpretation lands as one undo
/// step, rejects bad fps and non-video clips, and the timeline DTO
/// carries the override back to Dart.
#[test]
fn set_clip_interpretation_applies_and_undoes() {
    use editors_pro_engine::decoder::color_scaler::{
        ColorMatrixOverride, FootageInterpretation, RotationOverride,
    };

    let directory = tempfile::tempdir().unwrap();
    let source = directory.path().join("clip.mp4");
    std::fs::write(&source, b"placeholder").unwrap();

    let mut engine = engine();
    engine.create_project("Interpret workflow", None).unwrap();
    engine
        .restore_media_asset(MediaAssetInfo {
            id: "video-1".into(),
            file_path: source.to_str().unwrap().into(),
            file_name: "clip.mp4".into(),
            media_type: "Video".into(),
            duration_ms: Some(10_000),
            width: Some(320),
            height: Some(240),
            file_size_bytes: 11,
            codec: None,
            bitrate: None,
            detected_fps: Some(30.0),
            detected_color_matrix: "709".into(),
            detected_color_range: "limited".into(),
            detected_rotation_degrees: 0,
        })
        .unwrap();
    let state = engine.get_timeline_state().unwrap();
    let video_track = state.tracks[0].id.clone();
    let clip = engine.add_clip(&video_track, "video-1", 0, 5000).unwrap();

    let forced = FootageInterpretation {
        color_matrix: ColorMatrixOverride::Bt2020,
        rotation: RotationOverride::Deg180,
        fps: Some(24.0),
        ..Default::default()
    };
    engine.set_clip_interpretation(&clip.id, forced).unwrap();
    let state = engine.get_timeline_state().unwrap();
    assert_eq!(state.tracks[0].clips[0].interpret, forced);

    // Re-applying the same value is a no-op success; bad fps fails.
    engine.set_clip_interpretation(&clip.id, forced).unwrap();
    let bad = FootageInterpretation {
        fps: Some(0.0),
        ..Default::default()
    };
    assert!(engine.set_clip_interpretation(&clip.id, bad).is_err());

    engine.undo().unwrap();
    let state = engine.get_timeline_state().unwrap();
    assert!(
        state.tracks[0].clips[0].interpret.is_auto(),
        "undo must restore the previous (Auto) interpretation"
    );
}
