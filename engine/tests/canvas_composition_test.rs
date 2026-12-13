use editors_pro_engine::api::EditorsProEngine;
use editors_pro_engine::effects::transitions::{Transition, TransitionEasing};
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
        let frame = engine.get_frame(1_000).unwrap();
        let pixel = |(x, y): (usize, usize)| {
            let offset = (y * 16 + x) * 4;
            &frame.data[offset..offset + 4]
        };
        assert_eq!(pixel(revealed), &[0, 0, 255, 255], "{name} revealed");
        assert_eq!(pixel(covered), &[255, 0, 0, 255], "{name} covered");
        assert_eq!(engine.get_timeline_duration(), 2_000);
    }
    let catalog: Vec<String> = engine.get_transition_catalog().into_iter()
        .map(|info| info.name).collect();
    for name in ["Circle Wipe", "Diagonal Wipe", "Clock Wipe"] {
        assert!(catalog.iter().any(|entry| entry == name),
            "transition catalog must list {name}: {catalog:?}");
    }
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
