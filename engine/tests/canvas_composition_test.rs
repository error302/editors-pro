use editors_pro_engine::api::EditorsProEngine;
use editors_pro_engine::effects::transitions::{Transition, TransitionEasing, TransitionType};
use editors_pro_engine::project::{Project, ProjectSettings};
use editors_pro_engine::timeline::track::TrackType;
use image::{Rgba, RgbaImage};

fn settings(width: u32, height: u32) -> ProjectSettings {
    ProjectSettings { width, height, ..ProjectSettings::default() }
}

fn two_clip_project(
    width: u32,
    height: u32,
    second_start: u64,
) -> (tempfile::TempDir, EditorsProEngine, String, String) {
    two_plate_project(
        width,
        height,
        second_start,
        RgbaImage::from_pixel(16, 16, Rgba([255, 0, 0, 255])),
        RgbaImage::from_pixel(16, 16, Rgba([0, 0, 255, 255])),
    )
}

fn two_plate_project(
    width: u32,
    height: u32,
    second_start: u64,
    outgoing: RgbaImage,
    incoming: RgbaImage,
) -> (tempfile::TempDir, EditorsProEngine, String, String) {
    let directory = tempfile::tempdir().unwrap();
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("Cut test", Some(settings(width, height))).unwrap();
    let track = engine.add_track(TrackType::Video, Some("Video".into())).unwrap();
    let add_plate = |engine: &mut EditorsProEngine, name, plate: RgbaImage, start| {
        let source = directory.path().join(name);
        plate.save(&source).unwrap();
        let asset = engine.import_media(source.to_str().unwrap()).unwrap();
        engine.add_clip(&track.id, &asset.id, start, 1_000).unwrap().id
    };
    let left = add_plate(&mut engine, "outgoing.png", outgoing, 0);
    let right = add_plate(&mut engine, "incoming.png", incoming, second_start);
    (directory, engine, left, right)
}

fn striped_slide_project(width: u32, height: u32)
    -> (tempfile::TempDir, EditorsProEngine, String, String)
{
    let outgoing = RgbaImage::from_fn(width, height, |x, _| {
        Rgba(if x < width / 2 { [255, 0, 0, 255] } else { [0, 255, 0, 255] })
    });
    let incoming = RgbaImage::from_fn(width, height, |x, _| {
        Rgba(if x < width / 2 { [0, 0, 255, 255] } else { [255, 255, 0, 255] })
    });
    two_plate_project(width, height, 1_000, outgoing, incoming)
}

fn horizontal_stripe_project(width: u32, height: u32)
    -> (tempfile::TempDir, EditorsProEngine, String, String)
{
    let outgoing = RgbaImage::from_fn(width, height, |_, y| {
        Rgba(if y < height / 2 { [255, 0, 0, 255] } else { [0, 255, 0, 255] })
    });
    let incoming = RgbaImage::from_fn(width, height, |_, y| {
        Rgba(if y < height / 2 { [0, 0, 255, 255] } else { [255, 255, 0, 255] })
    });
    two_plate_project(width, height, 1_000, outgoing, incoming)
}

#[test]
fn audition_matches_animated_insert_and_undo() {
    let (_dir, mut engine, clip, _) = striped_slide_project(64, 64);
    let before = engine.get_frame(800).unwrap().data.clone();
    let preview = engine.render_effect_preview(&clip, "", "Drift Left", 0.6, 800).unwrap();
    assert_ne!(preview.data, before);
    assert_eq!(engine.get_frame(800).unwrap().data, before);
    engine.add_effect_with_amount(&clip, "Drift Left", Some(0.6)).unwrap();
    assert_eq!(engine.get_frame(800).unwrap().data, preview.data);
    assert_ne!(engine.get_frame(200).unwrap().data, preview.data);
    engine.undo().unwrap();
    assert_eq!(engine.get_frame(800).unwrap().data, before);
}

#[test]
fn replace_source_keeps_timing_and_renders_the_new_asset_after_reopen() {
    let (directory, mut engine, left, right) = two_clip_project(64, 64, 1000);
    let project = engine.get_timeline_state().unwrap();
    let blue = project.tracks.iter().flat_map(|track| &track.clips)
        .find(|clip| clip.id == right).unwrap().asset_id.clone();
    let baseline = engine.get_frame(250).unwrap().data.clone();
    engine.replace_clip_source(&left, &blue).unwrap();
    let changed = engine.get_frame(250).unwrap().data.clone();
    assert_ne!(baseline, changed);
    assert_eq!(&changed[..4], &[0, 0, 255, 255]);
    assert_eq!(engine.get_timeline_duration(), 2000);

    engine.undo().unwrap();
    assert_eq!(engine.get_frame(250).unwrap().data, baseline);
    engine.redo().unwrap();
    assert_eq!(engine.get_frame(250).unwrap().data, changed);
    let saved = directory.path().join("replacement.epp");
    engine.save_project(saved.to_str().unwrap()).unwrap();
    engine.load_project(saved.to_str().unwrap()).unwrap();
    assert_eq!(engine.get_frame(250).unwrap().data, changed);
}

#[test]
fn source_replacement_rejects_short_or_locked_media_edits() {
    use editors_pro_engine::api::MediaAssetInfo;

    let (directory, mut engine, left, right) = two_clip_project(64, 64, 1_000);
    let state = engine.get_timeline_state().unwrap();
    let replacement = state.tracks.iter().flat_map(|track| &track.clips)
        .find(|item| item.id == right).unwrap().asset_id.clone();
    let fake_video = directory.path().join("short.mp4");
    std::fs::File::create(&fake_video).unwrap();
    engine.restore_media_asset(MediaAssetInfo {
        id: "short-video".into(),
        file_path: fake_video.to_str().unwrap().into(),
        file_name: "short.mp4".into(),
        media_type: "Video".into(),
        duration_ms: Some(750),
        width: Some(64),
        height: Some(64),
        file_size_bytes: 0,
        codec: None,
        bitrate: None,
        detected_fps: None,
        detected_color_matrix: String::new(),
        detected_color_range: String::new(),
        detected_rotation_degrees: 0,
    }).unwrap();
    let original = engine.get_frame(250).unwrap().data.clone();
    let error = engine.replace_clip_source(&left, "short-video").unwrap_err();
    assert!(error.contains("too short"), "{error}");
    assert_eq!(engine.get_frame(250).unwrap().data, original);

    let path = directory.path().join("locked.epp");
    engine.save_project(path.to_str().unwrap()).unwrap();
    let mut project = Project::load_from_epp(&path).unwrap();
    let track_id = project.timeline.find_clip(&left).unwrap().0.id.clone();
    project.timeline.find_track_mut(&track_id).unwrap().locked = true;
    project.save_as_epp(&path).unwrap();
    engine.load_project(path.to_str().unwrap()).unwrap();
    let error = engine.replace_clip_source(&left, &replacement).unwrap_err();
    assert!(error.contains("Unlock"), "{error}");
    assert!(!engine.can_undo());
    assert_eq!(engine.get_frame(250).unwrap().data, original);
}

#[test]
fn overlays_compose_at_the_playhead_and_survive_history_and_reopen() {
    let (directory, mut engine, _, _) = two_clip_project(64, 64, 1_000);
    let before = engine.get_timeline_state().unwrap();
    let original_tracks: Vec<_> = before.tracks.iter().map(|track| &track.id).collect();
    assert!(engine.add_overlay("missing", 300).is_err());
    assert_eq!(engine.get_timeline_state().unwrap().tracks.len(), original_tracks.len());

    let add = |engine: &mut EditorsProEngine, name, color| {
        let source = directory.path().join(name);
        RgbaImage::from_pixel(16, 16, Rgba(color)).save(&source).unwrap();
        let asset = engine.import_media(source.to_str().unwrap()).unwrap();
        engine.add_overlay(&asset.id, 300).unwrap()
    };
    let first = add(&mut engine, "green.png", [0, 255, 0, 255]);
    let second = add(&mut engine, "yellow.png", [255, 255, 0, 255]);
    let pixels = |engine: &mut EditorsProEngine, at| {
        let frame = engine.get_frame(at).unwrap();
        [48, 16, 32].map(|x| {
            let offset = (48 * 64 + x) * 4;
            <[u8; 4]>::try_from(&frame.data[offset..offset + 4]).unwrap()
        })
    };
    let red = [255, 0, 0, 255];
    let green = [0, 255, 0, 255];
    let yellow = [255, 255, 0, 255];
    assert_eq!(pixels(&mut engine, 200), [red, red, red]);
    assert_eq!(pixels(&mut engine, 350), [green, yellow, red]);
    let timeline = engine.get_timeline_state().unwrap();
    assert_eq!(timeline.tracks[0].id, second.track_id);
    assert_eq!(timeline.tracks[1].id, first.track_id);
    assert_eq!(timeline.tracks[2..].iter().map(|track| &track.id).collect::<Vec<_>>(), original_tracks);
    assert!(timeline.tracks[..2].iter().all(|track| track.is_overlay));
    assert!(timeline.tracks[2..].iter().all(|track| !track.is_overlay));
    engine.undo().unwrap();
    assert_eq!(pixels(&mut engine, 350), [green, red, red]);
    assert_eq!(engine.get_timeline_state().unwrap().tracks.len(), original_tracks.len() + 1);
    engine.redo().unwrap();
    let path = directory.path().join("overlays.epp");
    engine.save_project(path.to_str().unwrap()).unwrap();
    engine.load_project(path.to_str().unwrap()).unwrap();
    assert_eq!(pixels(&mut engine, 350), [green, yellow, red]);
    let reopened = engine.get_timeline_state().unwrap();
    assert!(reopened.tracks[0].is_overlay);
    assert_eq!(reopened.tracks[0].clips[0].id, second.id);

    assert_eq!(engine.get_overlay_layout(&first.id, 350).unwrap().position_x, 0.25);
    assert!(engine.set_overlay_layout(&first.id, 350, "opacity", 1.1).is_err());
    engine.set_overlay_layout(&first.id, 350, "opacity", 0.5).unwrap();
    assert_eq!(pixels(&mut engine, 350), [[128, 127, 0, 255], yellow, red]);
    engine.undo().unwrap();
    assert_eq!(pixels(&mut engine, 350), [green, yellow, red]);
    engine.redo().unwrap();
    assert_eq!(pixels(&mut engine, 350), [[128, 127, 0, 255], yellow, red]);

    // Position was seeded at 300 ms. A static adjustment replaces it and Undo restores it.
    engine.set_overlay_layout(&first.id, 450, "position_x", 0.0).unwrap();
    assert_eq!(engine.get_overlay_layout(&first.id, 350).unwrap().position_x, 0.0);
    engine.undo().unwrap();
    assert_eq!(engine.get_overlay_layout(&first.id, 450).unwrap().position_x, 0.25);
    engine.redo().unwrap();
    assert_eq!(engine.get_overlay_layout(&first.id, 450).unwrap().position_x, 0.0);

    // A third edit between animated points leaves both endpoints intact.
    engine.add_keyframe(&first.id, "position_x", 800, 16.0,
        editors_pro_engine::timeline::speed_curve::EasingType::Linear).unwrap();
    engine.set_overlay_layout(&first.id, 600, "position_x", 0.5).unwrap();
    assert_eq!(engine.get_overlay_layout(&first.id, 300).unwrap().position_x, 0.0);
    assert_eq!(engine.get_overlay_layout(&first.id, 600).unwrap().position_x, 0.5);
    assert_eq!(engine.get_overlay_layout(&first.id, 800).unwrap().position_x, 0.25);
    engine.save_project(path.to_str().unwrap()).unwrap();
    engine.load_project(path.to_str().unwrap()).unwrap();
    assert_eq!(engine.get_overlay_layout(&first.id, 600).unwrap().position_x, 0.5);
    assert_eq!(engine.get_overlay_layout(&first.id, 600).unwrap().opacity, 0.5);
}

#[test]
fn horizontal_slides_translate_both_layers_and_survive_history_and_reopen() {
    let (directory, mut engine, left, _) = striped_slide_project(16, 16);
    let sample = |engine: &mut EditorsProEngine, time| {
        let frame = engine.get_frame(time).unwrap();
        [4, 12].map(|x| {
            let offset = (8 * 16 + x) * 4;
            <[u8; 4]>::try_from(&frame.data[offset..offset + 4]).unwrap()
        })
    };
    let red = [255, 0, 0, 255];
    let green = [0, 255, 0, 255];
    let blue = [0, 0, 255, 255];
    let yellow = [255, 255, 0, 255];
    let path = directory.path().join("slide.epp");
    for (name, midpoint) in [
        ("Slide Left", [green, blue]),
        ("Slide Right", [yellow, red]),
    ] {
        engine.add_transition(&left, name, 500, "out").unwrap();
        assert_eq!(sample(&mut engine, 750), [red, green]);
        assert_eq!(sample(&mut engine, 1_000), midpoint, "{name}");
        assert_eq!(sample(&mut engine, 1_250), [blue, yellow]);
        engine.undo().unwrap();
        assert_eq!(sample(&mut engine, 1_000), [blue, yellow]);
        engine.redo().unwrap();
        engine.save_project(path.to_str().unwrap()).unwrap();
        engine.load_project(path.to_str().unwrap()).unwrap();
        assert_eq!(sample(&mut engine, 1_000), midpoint, "{name}");
        assert_eq!(engine.get_timeline_duration(), 2_000);
        engine.remove_transition(&left, "out").unwrap();
    }
}

#[cfg(feature = "ffmpeg")]
#[test]
fn exported_slide_translates_both_source_frames() {
    use editors_pro_engine::decoder::software::SoftwareDecoder;
    use editors_pro_engine::export_engine::ExportSettings;

    let (directory, mut engine, left, _) = striped_slide_project(640, 360);
    engine.add_transition(&left, "Slide Left", 500, "out").unwrap();
    let output = directory.path().join("slide.mp4");
    let mut settings = ExportSettings::hd_720p();
    settings.width = 640;
    settings.height = 360;
    settings.include_audio = false;
    let result = engine.export_video(output.to_str().unwrap(), settings, &|_| {}).unwrap();
    assert!(result.success, "{result:?}");
    let mut decoder = SoftwareDecoder::new();
    decoder.open(output.to_str().unwrap()).unwrap();
    while let Some(frame) = decoder.decode_next_frame().unwrap() {
        if frame.timestamp_ms == 1_000 {
            for (x, channel) in [(160, 1), (480, 2)] {
                let offset = (180 * 640 + x) * 4;
                let pixel = &frame.data[offset..offset + 3];
                assert!(pixel[channel] > 230 && pixel.iter().enumerate().all(
                    |(index, &value)| index == channel || value < 20
                ), "{pixel:?}");
            }
            return;
        }
    }
    panic!("No decoded frame at the cut");
}

#[test]
fn engine_split_returns_left_and_right_from_the_requested_track() {
    let (_directory, mut engine, left, _) = two_clip_project(16, 16, 1_000);
    let (first, second) = engine.split_clip(&left, 450).unwrap();
    assert_eq!((first.start_ms, first.duration_ms), (0, 450));
    assert_eq!((second.start_ms, second.duration_ms), (450, 550));
    assert_eq!(first.track_id, second.track_id);
    assert_eq!(first.asset_id, second.asset_id);
    assert_ne!(first.id, second.id);
    assert_eq!(engine.get_timeline_duration(), 2_000);
    engine.undo().unwrap();
    engine.redo().unwrap();
    assert_eq!(engine.get_timeline_duration(), 2_000);
}

#[test]
fn transition_blends_preview_and_survives_history_and_reopen() {
    let (directory, mut engine, left, right) = two_clip_project(16, 16, 1_000);
    engine.add_transition(&right, "Fade", 500, "in").unwrap();
    assert_eq!(&engine.get_frame(750).unwrap().data[..4], &[255, 0, 0, 255]);
    assert_eq!(&engine.get_frame(875).unwrap().data[..4], &[191, 0, 64, 255]);
    assert_eq!(&engine.get_frame(1_000).unwrap().data[..4], &[128, 0, 128, 255]);
    assert_eq!(&engine.get_frame(1_250).unwrap().data[..4], &[0, 0, 255, 255]);
    engine.undo().unwrap();
    assert_eq!(&engine.get_frame(1_000).unwrap().data[..4], &[0, 0, 255, 255]);
    engine.redo().unwrap();
    assert_eq!(&engine.get_frame(1_000).unwrap().data[..4], &[128, 0, 128, 255]);
    engine.add_transition(&left, "Dissolve", 500, "out").unwrap();
    let path = directory.path().join("transitions.epp");
    engine.save_project(path.to_str().unwrap()).unwrap();
    engine.load_project(path.to_str().unwrap()).unwrap();
    assert_eq!(&engine.get_frame(875).unwrap().data[..4], &[215, 0, 40, 255]);
    engine.remove_transition(&right, "in").unwrap();
    assert_eq!(&engine.get_frame(875).unwrap().data[..4], &[255, 0, 0, 255]);
    engine.undo().unwrap();
    assert_eq!(&engine.get_frame(875).unwrap().data[..4], &[215, 0, 40, 255]);
    assert_eq!(engine.get_timeline_duration(), 2_000);
}

#[test]
fn transition_easing_changes_motion_and_round_trips() {
    let (directory, mut engine, left, right) = two_clip_project(16, 16, 1_000);
    let path = directory.path().join("easing.epp");
    for (easing, expected) in [
        (TransitionEasing::Linear, [191, 0, 64, 255]),
        (TransitionEasing::EaseIn, [251, 0, 4, 255]),
        (TransitionEasing::EaseOut, [108, 0, 147, 255]),
        (TransitionEasing::EaseInOut, [239, 0, 16, 255]),
    ] {
        let added = engine.add_transition_with_easing(&left, "Fade", 500, "out", easing).unwrap();
        assert_eq!(added.easing, easing);
        assert_eq!(&engine.get_frame(875).unwrap().data[..4], &expected);
        engine.save_project(path.to_str().unwrap()).unwrap();
        engine.load_project(path.to_str().unwrap()).unwrap();
        assert_eq!(engine.get_clip_transition(&right, "in").unwrap().easing, easing);
        assert_eq!(&engine.get_frame(875).unwrap().data[..4], &expected);
        engine.remove_transition(&right, "in").unwrap();
        engine.undo().unwrap();
        assert_eq!(engine.get_clip_transition(&right, "in").unwrap().easing, easing);
    }
}

#[test]
fn old_transition_data_keeps_its_default_curve() {
    let previous = serde_json::json!({
        "id": "saved",
        "transition_type": "dissolve",
        "duration_ms": 500,
        "from_clip_id": "outgoing",
        "to_clip_id": "incoming"
    });
    let transition: Transition = serde_json::from_value(previous).unwrap();
    assert_eq!(transition.easing, TransitionEasing::Auto);
    assert_eq!(transition.blend_at_progress(0.25), 0.15625);
}

#[test]
fn transitions_require_a_supported_effect_and_touching_clips() {
    let (_directory, mut engine, left, _) = two_clip_project(16, 16, 1_100);
    assert!(engine.add_transition(&left, "Fade", 500, "out").is_err());
    let (_directory, mut engine, left, _) = two_clip_project(16, 16, 1_000);
    assert!(engine.add_transition(&left, "Unknown", 500, "out").is_err());
}

#[test]
fn directional_wipes_reveal_the_expected_part_of_the_canvas() {
    let (directory, mut engine, left, _) = two_clip_project(16, 16, 1_000);
    let path = directory.path().join("wipe.epp");
    for (name, revealed, covered) in [
        ("Wipe Left", (2, 8), (13, 8)),
        ("Wipe Right", (13, 8), (2, 8)),
        ("Wipe Up", (8, 2), (8, 13)),
        ("Wipe Down", (8, 13), (8, 2)),
    ] {
        engine.add_transition(&left, name, 500, "out").unwrap();
        engine.save_project(path.to_str().unwrap()).unwrap();
        engine.load_project(path.to_str().unwrap()).unwrap();
        let frame = engine.get_frame(1_000).unwrap();
        let pixel = |(x, y): (usize, usize)| {
            let offset = (y * 16 + x) * 4;
            &frame.data[offset..offset + 4]
        };
        assert_eq!(pixel(revealed), &[0, 0, 255, 255], "{name}");
        assert_eq!(pixel(covered), &[255, 0, 0, 255], "{name}");
        assert_eq!(engine.get_timeline_duration(), 2_000);
    }
}

#[test]
fn spatial_mask_wipes_reveal_expected_regions_and_survive_reopen() {
    let (directory, mut engine, left, _) = two_clip_project(16, 16, 1_000);
    let path = directory.path().join("mask_wipes.epp");
    for (name, revealed, covered) in [
        ("Circle Wipe", (8, 8), (0, 0)),
        ("Diagonal Wipe", (0, 0), (15, 15)),
        ("Clock Wipe", (8, 0), (7, 15)),
        ("Barn Doors", (8, 0), (0, 8)),
        ("Letterbox", (0, 8), (8, 0)),
        ("Diamond", (8, 8), (0, 0)),
        ("Blinds", (0, 0), (0, 1)),
        ("Cross Iris", (0, 8), (0, 0)),
        ("Checkerboard", (0, 0), (2, 0)),
    ] {
        engine.add_transition(&left, name, 500, "out").unwrap();
        engine.save_project(path.to_str().unwrap()).unwrap();
        engine.load_project(path.to_str().unwrap()).unwrap();
        // Transition-window endpoints are pure outgoing / incoming.
        assert_eq!(&engine.get_frame(750).unwrap().data[..4], &[255, 0, 0, 255],
            "{name} start must be pure outgoing");
        assert_eq!(&engine.get_frame(1_250).unwrap().data[..4], &[0, 0, 255, 255],
            "{name} end must be pure incoming");
        let frame = engine.get_frame(1_000).unwrap();
        let pixel = |(x, y): (usize, usize)| {
            let offset = (y * 16 + x) * 4;
            &frame.data[offset..offset + 4]
        };
        assert_eq!(pixel(revealed), &[0, 0, 255, 255], "{name} revealed");
        assert_eq!(pixel(covered), &[255, 0, 0, 255], "{name} covered");
        assert_eq!(engine.get_timeline_duration(), 2_000);
    }
    let catalog = engine.get_transition_catalog();
    // Every type except Cut is catalogued, each with a usable icon id.
    assert_eq!(catalog.len(), 32, "catalog: {:?}", catalog.iter().map(|c| &c.name).collect::<Vec<_>>());
    let icons: Vec<&str> = catalog.iter().map(|info| info.icon.as_str()).collect();
    let mut deduped = icons.clone();
    deduped.sort_unstable();
    deduped.dedup();
    assert_eq!(deduped.len(), icons.len(), "catalog icons must be unique: {icons:?}");
    for name in [
        "Spin Reverse", "Split Close", "Split Open", "Mosaic", "Dip White",
        "Dip Black", "Cover Down", "Cover Up", "Cover Right", "Cover Left",
        "Slide Down", "Slide Up", "Barn Doors", "Letterbox", "Diamond",
        "Blinds", "Checkerboard", "Cross Iris",
        "Circle Wipe", "Diagonal Wipe", "Clock Wipe",
    ] {
        assert!(catalog.iter().any(|entry| entry.name == name && !entry.icon.is_empty()),
            "transition catalog must list {name} with an icon: {catalog:?}");
    }
}

#[test]
fn codex_transition_serde_and_lossy_names_roundtrip() {
    for (kind, snake) in [
        (TransitionType::SpinReverse, "spin_reverse"),
        (TransitionType::SplitClose, "split_close"),
        (TransitionType::SplitOpen, "split_open"),
        (TransitionType::Mosaic, "mosaic"),
        (TransitionType::DipWhite, "dip_white"),
        (TransitionType::DipBlack, "dip_black"),
        (TransitionType::CoverDown, "cover_down"),
        (TransitionType::CoverUp, "cover_up"),
        (TransitionType::CoverRight, "cover_right"),
        (TransitionType::CoverLeft, "cover_left"),
        (TransitionType::SlideDown, "slide_down"),
        (TransitionType::SlideUp, "slide_up"),
        (TransitionType::BarnDoors, "barn_doors"),
        (TransitionType::Letterbox, "letterbox"),
        (TransitionType::Diamond, "diamond"),
        (TransitionType::Blinds, "blinds"),
        (TransitionType::Checkerboard, "checkerboard"),
        (TransitionType::CrossIris, "cross_iris"),
    ] {
        // The persisted (.epp) spelling is the snake_case icon id.
        assert_eq!(serde_json::to_string(&kind).unwrap(), format!("\"{snake}\""));
        let decoded: TransitionType =
            serde_json::from_str(&format!("\"{snake}\"")).unwrap();
        assert_eq!(decoded, kind, "{snake} serde round-trip");
        assert_eq!(kind.icon(), snake);
        assert_eq!(TransitionType::from_str_lossy(kind.display_name()), Some(kind));
        assert!(kind.default_duration_ms() > 0, "{snake} default duration");
        assert!(kind.is_rendered_on_timeline(), "{snake} must render on the timeline");
    }
}

#[test]
fn frame_transform_transitions_reveal_expected_regions_and_survive_reopen() {
    let (directory, mut engine, left, right) = two_clip_project(16, 16, 1_000);
    let path = directory.path().join("frame_transforms.epp");
    for (name, revealed, covered) in [
        ("Cover Down", (8, 2), (8, 13)),
        ("Cover Up", (8, 13), (8, 2)),
        ("Cover Left", (13, 8), (2, 8)),
        ("Cover Right", (2, 8), (13, 8)),
        ("Slide Down", (8, 2), (8, 13)),
        ("Slide Up", (8, 13), (8, 2)),
        ("Split Open", (8, 8), (0, 8)),
        ("Split Close", (0, 8), (8, 8)),
    ] {
        engine.add_transition(&left, name, 500, "out").unwrap();
        engine.save_project(path.to_str().unwrap()).unwrap();
        engine.load_project(path.to_str().unwrap()).unwrap();
        assert_eq!(
            engine.get_clip_transition(&right, "in").unwrap().transition_type,
            name.replace(' ', ""),
            "{name} must survive .epp reopen as the same variant"
        );
        assert_eq!(&engine.get_frame(750).unwrap().data[..4], &[255, 0, 0, 255],
            "{name} start must be pure outgoing");
        assert_eq!(&engine.get_frame(1_250).unwrap().data[..4], &[0, 0, 255, 255],
            "{name} end must be pure incoming");
        let frame = engine.get_frame(1_000).unwrap();
        let pixel = |(x, y): (usize, usize)| {
            let offset = (y * 16 + x) * 4;
            &frame.data[offset..offset + 4]
        };
        assert_eq!(pixel(revealed), &[0, 0, 255, 255], "{name} revealed at midpoint");
        assert_eq!(pixel(covered), &[255, 0, 0, 255], "{name} covered at midpoint");
        assert_eq!(engine.get_timeline_duration(), 2_000);
    }
}

#[test]
fn dip_transitions_darkens_to_fill_at_midpoint_and_survive_reopen() {
    let (directory, mut engine, left, right) = two_clip_project(16, 16, 1_000);
    let path = directory.path().join("dips.epp");
    for (name, fill, quarter, three_quarter) in [
        ("Dip Black", [0, 0, 0, 255], [175, 0, 0, 255], [0, 0, 175, 255]),
        ("Dip White", [255, 255, 255, 255], [255, 80, 80, 255], [80, 80, 255, 255]),
    ] {
        engine.add_transition(&left, name, 500, "out").unwrap();
        engine.save_project(path.to_str().unwrap()).unwrap();
        engine.load_project(path.to_str().unwrap()).unwrap();
        assert_eq!(
            engine.get_clip_transition(&right, "in").unwrap().transition_type,
            name.replace(' ', ""),
            "{name} must survive .epp reopen"
        );
        assert_eq!(&engine.get_frame(750).unwrap().data[..4], &[255, 0, 0, 255],
            "{name} start must be pure outgoing");
        assert_eq!(&engine.get_frame(1_250).unwrap().data[..4], &[0, 0, 255, 255],
            "{name} end must be pure incoming");
        assert_eq!(&engine.get_frame(875).unwrap().data[..4], &quarter,
            "{name} quarter point still mostly outgoing, dipped toward fill");
        assert_eq!(&engine.get_frame(1_125).unwrap().data[..4], &three_quarter,
            "{name} three-quarter point mostly incoming, dipped toward fill");
        let mid = engine.get_frame(1_000).unwrap();
        assert!(
            mid.data.chunks_exact(4).all(|pixel| pixel == fill),
            "{name} midpoint must be the full dip fill, first pixel {:?}",
            &mid.data[..4]
        );
    }
}

#[test]
fn vertical_slides_move_outgoing_and_covers_keep_it_static() {
    let (_directory, mut engine, left, _) = horizontal_stripe_project(16, 16);
    let red = [255, 0, 0, 255];
    let green = [0, 255, 0, 255];
    let blue = [0, 0, 255, 255];
    let yellow = [255, 255, 0, 255];
    // Samples at (8,0), (8,7), (8,8), (8,15) at the transition midpoint.
    // Horizontal stripes: outgoing top red / bottom green, incoming top
    // blue / bottom yellow. Slides shift the outgoing frame (so its far
    // half appears on the near side); covers leave it static.
    for (name, expected) in [
        ("Slide Down", vec![yellow, yellow, red, red]),
        ("Slide Up", vec![green, green, blue, blue]),
        ("Cover Down", vec![yellow, yellow, green, green]),
        ("Cover Up", vec![red, red, blue, blue]),
    ] {
        engine.add_transition(&left, name, 500, "out").unwrap();
        assert_eq!(&engine.get_frame(750).unwrap().data[..4], &red, "{name} start");
        assert_eq!(&engine.get_frame(1_250).unwrap().data[..4], &blue, "{name} end");
        let frame = engine.get_frame(1_000).unwrap();
        for (y, want) in [0usize, 7, 8, 15].into_iter().zip(expected) {
            let offset = (y * 16 + 8) * 4;
            assert_eq!(&frame.data[offset..offset + 4], &want,
                "{name} midpoint pixel (8,{y})");
        }
    }
}

#[test]
fn horizontal_covers_and_splits_move_expected_halves() {
    let (_directory, mut engine, left, _) = striped_slide_project(16, 16);
    let red = [255, 0, 0, 255];
    let green = [0, 255, 0, 255];
    let blue = [0, 0, 255, 255];
    let yellow = [255, 255, 0, 255];
    // Vertical stripes: outgoing left red / right green, incoming left
    // blue / right yellow. Samples at y=8.
    for (name, samples) in [
        ("Cover Left", vec![((4, 8), red), ((12, 8), blue)]),
        ("Cover Right", vec![((4, 8), yellow), ((12, 8), green)]),
        ("Split Open", vec![((0, 8), red), ((4, 8), blue), ((8, 8), yellow), ((12, 8), green)]),
        ("Split Close", vec![((0, 8), blue), ((4, 8), red), ((8, 8), green), ((12, 8), yellow)]),
    ] {
        engine.add_transition(&left, name, 500, "out").unwrap();
        let endpoints = |engine: &mut EditorsProEngine, time| {
            let frame = engine.get_frame(time).unwrap();
            [4, 12].map(|x| {
                let offset = (8 * 16 + x) * 4;
                <[u8; 4]>::try_from(&frame.data[offset..offset + 4]).unwrap()
            })
        };
        assert_eq!(endpoints(&mut engine, 750), [red, green], "{name} start pure outgoing");
        assert_eq!(endpoints(&mut engine, 1_250), [blue, yellow], "{name} end pure incoming");
        let frame = engine.get_frame(1_000).unwrap();
        for ((x, y), want) in samples {
            let offset = (y * 16 + x) * 4;
            assert_eq!(&frame.data[offset..offset + 4], &want,
                "{name} midpoint pixel ({x},{y})");
        }
    }
}

#[test]
fn spin_reverse_rotates_opposite_to_spin_and_endpoints_are_pure() {
    let (_directory, mut engine, left, _) = striped_slide_project(16, 16);
    let sample = |engine: &mut EditorsProEngine, time: u64, x: usize, y: usize| {
        let frame = engine.get_frame(time).unwrap();
        let offset = (y * 16 + x) * 4;
        <[u8; 4]>::try_from(&frame.data[offset..offset + 4]).unwrap()
    };
    let red = [255, 0, 0, 255];
    let green = [0, 255, 0, 255];
    let blue = [0, 0, 255, 255];
    let yellow = [255, 255, 0, 255];
    engine.add_transition(&left, "Spin Reverse", 500, "out").unwrap();
    assert_eq!(sample(&mut engine, 750, 4, 8), red);
    assert_eq!(sample(&mut engine, 750, 12, 8), green);
    assert_eq!(sample(&mut engine, 1_250, 4, 8), blue);
    assert_eq!(sample(&mut engine, 1_250, 12, 8), yellow);
    // A -0.45 rad pulse rotation samples the right-hand stripes at
    // (7,0) (olive mix), where a plain dissolve — or a forward spin —
    // would still show the left-hand red/blue mix. The mirror pixel
    // (8,15) samples the left-hand stripes (purple mix).
    assert_eq!(sample(&mut engine, 1_000, 7, 0), [128, 255, 0, 255],
        "spin-reverse midpoint (7,0) must come from the rotated right stripes");
    assert_eq!(sample(&mut engine, 1_000, 8, 15), [128, 0, 128, 255],
        "spin-reverse midpoint (8,15) must come from the rotated left stripes");
}

#[test]
fn mosaic_pixelates_at_midpoint_instead_of_dissolving() {
    let outgoing = RgbaImage::from_fn(48, 48, |x, _| Rgba([(x * 5) as u8, 10, 20, 255]));
    let incoming = RgbaImage::from_fn(48, 48, |x, _| Rgba([30, (x * 5) as u8, 40, 255]));
    let (_directory, mut engine, left, _) =
        two_plate_project(48, 48, 1_000, outgoing, incoming);
    engine.add_transition(&left, "Mosaic", 500, "out").unwrap();
    let pixel = |engine: &mut EditorsProEngine, time: u64, x: usize, y: usize| {
        let frame = engine.get_frame(time).unwrap();
        let offset = (y * 48 + x) * 4;
        <[u8; 4]>::try_from(&frame.data[offset..offset + 4]).unwrap()
    };
    assert_eq!(pixel(&mut engine, 750, 3, 0), [15, 10, 20, 255], "start pure outgoing");
    assert_eq!(pixel(&mut engine, 1_250, 3, 0), [30, 15, 40, 255], "end pure incoming");
    // Block size 3 at midpoint: x=0..2 all sample the block centre x=1,
    // blending a(1)=[5,10,20] with b(1)=[30,5,40]; x=3 samples centre 4.
    let block_a = pixel(&mut engine, 1_000, 0, 0);
    assert_eq!(block_a, [18, 8, 30, 255], "mosaic midpoint block 0");
    assert_eq!(pixel(&mut engine, 1_000, 1, 0), block_a);
    assert_eq!(pixel(&mut engine, 1_000, 2, 0), block_a);
    assert_eq!(pixel(&mut engine, 1_000, 3, 0), [25, 15, 30, 255],
        "mosaic midpoint block 1 must differ from block 0 (not a per-pixel dissolve)");
}

#[cfg(feature = "ffmpeg")]
#[test]
fn exported_wipe_reveals_two_distinct_regions_at_the_cut() {
    use editors_pro_engine::decoder::software::SoftwareDecoder;
    use editors_pro_engine::export_engine::ExportSettings;

    let (directory, mut engine, left, _) = two_clip_project(640, 360, 1_000);
    engine.add_transition(&left, "Wipe Left", 500, "out").unwrap();
    let output = directory.path().join("wipe.mp4");
    let mut settings = ExportSettings::hd_720p();
    settings.width = 640;
    settings.height = 360;
    settings.include_audio = false;
    let result = engine.export_video(output.to_str().unwrap(), settings, &|_| {}).unwrap();
    assert!(result.success, "{result:?}");
    let mut decoder = SoftwareDecoder::new();
    decoder.open(output.to_str().unwrap()).unwrap();
    let mut count = 0;
    while let Some(frame) = decoder.decode_next_frame().unwrap() {
        let expected = match frame.timestamp_ms {
            500 => [0, 0],
            1_000 => [2, 0],
            1_500 => [2, 2],
            _ => continue,
        };
        for (x, channel) in [240, 400].into_iter().zip(expected) {
            let offset = (180 * 640 + x) * 4;
            let pixel = &frame.data[offset..offset + 4];
            assert!(pixel[channel] > 230 && pixel[2 - channel] < 20, "{pixel:?}");
        }
        count += 1;
    }
    assert_eq!(count, 3);
}

#[cfg(feature = "ffmpeg")]
#[test]
fn exported_video_contains_transition_frames() {
    use editors_pro_engine::decoder::software::SoftwareDecoder;
    use editors_pro_engine::export_engine::ExportSettings;

    let (directory, mut engine, left, _) = two_clip_project(640, 360, 1_000);
    engine.add_transition(&left, "Fade", 500, "out").unwrap();
    let output = directory.path().join("fade.mp4");
    let mut settings = ExportSettings::hd_720p();
    settings.width = 640;
    settings.height = 360;
    settings.include_audio = false;
    let result = engine.export_video(output.to_str().unwrap(), settings, &|_| {}).unwrap();
    assert!(result.success, "{result:?}");
    let mut decoder = SoftwareDecoder::new();
    decoder.open(output.to_str().unwrap()).unwrap();
    let mut observed = Vec::new();
    while let Some(frame) = decoder.decode_next_frame().unwrap() {
        if [500, 1_000, 1_500].contains(&frame.timestamp_ms) {
            let center = ((frame.height / 2 * frame.width + frame.width / 2) * 4) as usize;
            observed.push((frame.timestamp_ms, frame.data[center..center + 4].to_vec()));
        }
    }
    assert_eq!(observed.len(), 3, "{observed:?}");
    for ((_, actual), expected) in observed.iter().zip([
        [255, 0, 0, 255], [128, 0, 128, 255], [0, 0, 255, 255],
    ]) {
        for (channel, expected) in actual.iter().zip(expected) {
            assert!((i16::from(*channel) - expected).abs() <= 15, "Decoded {observed:?}");
        }
    }
}

#[test]
fn empty_portrait_canvas_has_requested_size_and_opaque_background() {
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("Portrait", Some(settings(32, 48))).unwrap();
    let frame = engine.get_frame(300).unwrap();
    assert_eq!((frame.width, frame.height), (32, 48));
    assert!(frame.data.chunks_exact(4).all(|pixel| pixel == [0, 0, 0, 255]));
    assert_eq!(frame.timestamp_ms, 300);
}

#[test]
fn photographs_fit_the_project_canvas_without_stretching() {
    let directory = tempfile::tempdir().unwrap();
    let source = directory.path().join("wide.png");
    RgbaImage::from_pixel(8, 4, Rgba([200, 40, 20, 255])).save(&source).unwrap();
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("Square photo", Some(settings(32, 32))).unwrap();
    let track = engine.add_track(TrackType::Video, Some("Photo".into())).unwrap();
    let asset = engine.import_media(source.to_str().unwrap()).unwrap();
    engine.add_clip(&track.id, &asset.id, 0, 1_000).unwrap();
    let frame = engine.get_frame(500).unwrap();
    assert_eq!((frame.width, frame.height), (32, 32));
    assert_eq!(&frame.data[..4], &[0, 0, 0, 255]);
    let center = ((16 * 32 + 16) * 4) as usize;
    assert_eq!(&frame.data[center..center + 4], &[200, 40, 20, 255]);
}

#[test]
fn visible_video_tracks_blend_in_order_and_hidden_tracks_do_not_render() {
    let directory = tempfile::tempdir().unwrap();
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("Layers", Some(settings(16, 16))).unwrap();
    let mut track_ids = Vec::new();
    let mut clip_ids = Vec::new();
    for (name, color) in [("Base", [255, 0, 0, 255]), ("Top", [0, 0, 255, 255])] {
        let source = directory.path().join(format!("{name}.png"));
        RgbaImage::from_pixel(16, 16, Rgba(color)).save(&source).unwrap();
        let track = engine.add_track(TrackType::Video, Some(name.into())).unwrap();
        let asset = engine.import_media(source.to_str().unwrap()).unwrap();
        let clip = engine.add_clip(&track.id, &asset.id, 0, 1_000).unwrap();
        track_ids.push(track.id);
        clip_ids.push(clip.id);
    }
    let path = directory.path().join("layers.epp");
    engine.save_project(path.to_str().unwrap()).unwrap();
    let mut saved = Project::load_from_epp(&path).unwrap();
    for track in &mut saved.timeline.tracks {
        if track.id == track_ids[0] { track.order_index = 1; }
        if track.id == track_ids[1] { track.order_index = 0; track.clips[0].opacity = 0.5; }
    }
    saved.save_as_epp(&path).unwrap();
    engine.load_project(path.to_str().unwrap()).unwrap();
    let frame = engine.get_frame(500).unwrap();
    assert_eq!((frame.width, frame.height), (16, 16));
    assert!((i16::from(frame.data[0]) - 128).abs() <= 1);
    assert_eq!(frame.data[1], 0);
    assert!((i16::from(frame.data[2]) - 128).abs() <= 1);
    assert_eq!(frame.data[3], 255);

    saved.timeline.tracks.iter_mut().find(|track| track.id == track_ids[1]).unwrap().visible = false;
    saved.save_as_epp(&path).unwrap();
    engine.load_project(path.to_str().unwrap()).unwrap();
    assert_eq!(&engine.get_frame(500).unwrap().data[..4], &[255, 0, 0, 255]);
}

#[test]
fn timeline_scopes_measure_the_composited_frame_at_the_requested_time() {
    use editors_pro_engine::api::bridge_api::{BridgeProjectSettings, EditorsProEngineApi};
    let dir = tempfile::tempdir().unwrap();
    let api = EditorsProEngineApi::new();
    api.initialize().unwrap();
    api.create_project("Scopes".into(), Some(BridgeProjectSettings {
        width: 16, height: 16, fps: 30.0,
    })).unwrap();
    let track = api.add_track("Video".into(), None).unwrap();
    for (start, value) in [(0, 0u8), (1000, 255u8)] {
        let path = dir.path().join(format!("frame-{start}.png"));
        image::RgbaImage::from_pixel(16, 16, image::Rgba([value, value, value, 255]))
            .save(&path).unwrap();
        let asset = api.import_media(path.to_str().unwrap().into()).unwrap();
        api.add_clip(track.id.clone(), asset.id, start, 1000).unwrap();
    }
    for (time, bin) in [(999, 0), (1000, 255)] {
        let data = api.timeline_scopes(time).unwrap();
        assert_eq!(data.histogram.bins[bin], 256);
        assert_eq!(data.waveform.columns[0][bin], 16);
        assert_eq!(data.rgb_parade.red[0][bin], 16);
        assert_eq!(data.vectorscope.grid.iter().sum::<u32>(), 256);
    }
}

#[test]
fn compare_clip_effects_orders_bypass_first_and_reports_no_effect_and_missing_clip() {
    use editors_pro_engine::api::bridge_api::{BridgeProjectSettings, EditorsProEngineApi};
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("warm.png");
    RgbaImage::from_pixel(32, 32, Rgba([190, 80, 20, 255])).save(&path).unwrap();
    let api = EditorsProEngineApi::new();
    api.initialize().unwrap();
    api.create_project("Compare".into(), Some(BridgeProjectSettings {
        width: 32, height: 32, fps: 30.0,
    })).unwrap();
    let track = api.add_track("Video".into(), None).unwrap();
    let asset = api.import_media(path.to_str().unwrap().into()).unwrap();
    let clip = api.add_clip(track.id, asset.id, 0, 1000).unwrap();

    // No effects yet: both frames are the same render.
    let [plain_before, plain_after] = api.compare_clip_effects(&clip.id, 500).unwrap();
    assert_eq!(plain_before, plain_after, "no-effect compare must be identical");

    // Missing clip: an error, and the project render is untouched.
    let before_missing = api.get_frame_preview(500, 1600).unwrap();
    assert!(api.compare_clip_effects("missing-clip", 500).is_err());
    assert_eq!(api.get_frame_preview(500, 1600).unwrap(), before_missing);

    // Noir grayscales: frame[0] keeps the original colour, frame[1] is
    // grey, and each equals the corresponding single render. The
    // out-of-range time (2000) clamps into the clip.
    api.set_filter_look(clip.id.clone(), "noir".into(), 1.0, true).unwrap();
    let graded = api.get_frame_preview(999, 1600).unwrap();
    let [before, after] = api.compare_clip_effects(&clip.id, 2000).unwrap();
    assert_eq!(before, plain_before, "frame[0] must match the no-effect render");
    assert_eq!(after, graded, "frame[1] must match the effected render");
    let centre = |bytes: &[u8]| {
        let decoded = image::load_from_memory(bytes).unwrap().to_rgba8();
        let pixel = decoded.get_pixel(16, 16);
        let spread = pixel.0[..3].iter().max().unwrap() - pixel.0[..3].iter().min().unwrap();
        (pixel.0, spread)
    };
    let (before_pixel, before_spread) = centre(&before);
    let (after_pixel, after_spread) = centre(&after);
    assert!(before_spread > 80, "before frame keeps colour: {before_pixel:?}");
    assert!(after_spread <= 12, "after frame is greyed by noir: {after_pixel:?}");
    assert!(before_pixel[0] > before_pixel[2], "before is warm: {before_pixel:?}");

    // Undo removes the look; compare collapses back to identical frames.
    api.undo().unwrap();
    let [after_undo_before, after_undo_after] =
        api.compare_clip_effects(&clip.id, 500).unwrap();
    assert_eq!(after_undo_before, after_undo_after);
}
