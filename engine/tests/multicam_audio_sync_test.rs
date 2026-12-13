//! Engine-level multicam audio-sync tests: estimate sign, the
//! one-undo-step track shift, honest refusals (silence / unrelated
//! audio), and frame-blend toggle persistence through .epp save/load.
//! Audio is injected with `set_audio_samples` (the audio_channel_test
//! pattern), so no real media files are decoded.

use editors_pro_engine::{
    api::{EditorsProEngine, MediaAssetInfo},
    timeline::{speed_curve::SpeedCurve, track::TrackType},
};

const SR: u32 = 8000;

/// Deterministic broadband noise in [-1, 1).
fn noise(len: usize, mut state: u64) -> Vec<f32> {
    (0..len)
        .map(|_| {
            state = state
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            (((state >> 33) as f32) / (1u64 << 31) as f32) - 1.0
        })
        .collect()
}

struct Fixture {
    engine: EditorsProEngine,
    ref_track: String,
    tgt_track: String,
    ref_clip: String,
}

/// Two video angle tracks at timeline 0. Angle B's audio is the base
/// programme advanced by `advance_ms` (or replaced wholesale when
/// `target_samples` is given): its content sits `advance_ms` earlier
/// in its file, so aligning it needs a +advance timeline shift.
fn setup(advance_ms: usize, target_samples: Option<Vec<f32>>) -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let dir = dir.path().to_path_buf();
    // Leak the tempdir handle intentionally: the files must live for
    // the whole test; the OS reclaims them with the temp profile.
    std::mem::forget(dir.clone());
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("Multicam sync test", None).unwrap();
    let ref_track = engine.add_track(TrackType::Video, Some("Cam A".into())).unwrap().id;
    let tgt_track = engine.add_track(TrackType::Video, Some("Cam B".into())).unwrap().id;
    for (id, file) in [("angle-a", "a.wav"), ("angle-b", "b.wav")] {
        let path = dir.join(file);
        std::fs::File::create(&path).unwrap();
        engine
            .restore_media_asset(MediaAssetInfo {
                id: id.into(),
                file_path: path.to_str().unwrap().into(),
                file_name: file.into(),
                media_type: "Video".into(),
                duration_ms: Some(40_000),
                width: None,
                height: None,
                file_size_bytes: 0,
                codec: None,
                bitrate: None,
                detected_fps: None,
                detected_color_matrix: String::new(),
                detected_color_range: String::new(),
                detected_rotation_degrees: 0,
            })
            .unwrap();
    }
    let base = noise((40 * SR) as usize, 4242);
    let advance = advance_ms * SR as usize / 1000;
    // Advanced: target[src] = base[src + advance] (zeros at the tail).
    let mut target = base[advance..].to_vec();
    target.resize(base.len(), 0.0);
    engine.set_audio_samples("angle-a", base, SR, 1);
    engine.set_audio_samples("angle-b", target_samples.unwrap_or(target), SR, 1);
    let ref_clip = engine.add_clip(&ref_track, "angle-a", 0, 30_000).unwrap().id;
    engine.add_clip(&tgt_track, "angle-b", 0, 30_000).unwrap();
    // Second clip on the target track: the shift must move it too,
    // in the same single undo step.
    engine.add_clip(&tgt_track, "angle-b", 30_000, 10_000).unwrap();
    Fixture { engine, ref_track, tgt_track, ref_clip }
}

fn clip_starts(engine: &mut EditorsProEngine, track_id: &str) -> Vec<u64> {
    engine
        .get_timeline_state()
        .unwrap()
        .tracks
        .into_iter()
        .find(|t| t.id == track_id)
        .unwrap()
        .clips
        .iter()
        .map(|c| c.start_ms)
        .collect()
}

#[test]
fn estimate_sign_shift_and_single_undo() {
    let mut f = setup(1240, None);
    let estimate = f
        .engine
        .estimate_multicam_audio_sync(&f.ref_track.clone(), &f.tgt_track.clone())
        .unwrap();
    println!(
        "multicam estimate: offset_ms={:.2} shift_ms={} confidence={:.4}",
        estimate.offset_ms, estimate.shift_ms, estimate.confidence
    );
    // B's copy of each moment carries a timestamp 1240 ms EARLIER
    // than A's (module convention), so B must move 1240 ms later.
    assert!((estimate.offset_ms + 1240.0).abs() < 3.0, "offset {}", estimate.offset_ms);
    assert!((estimate.shift_ms - 1240).abs() <= 3, "shift {}", estimate.shift_ms);
    assert!(estimate.confidence > 0.9, "confidence {}", estimate.confidence);
    // Analysis only: nothing moved yet.
    assert_eq!(clip_starts(&mut f.engine, &f.tgt_track.clone()), vec![0, 30_000]);

    f.engine.shift_track_clips(&f.tgt_track.clone(), estimate.shift_ms).unwrap();
    let starts = clip_starts(&mut f.engine, &f.tgt_track.clone());
    assert!((starts[0] as i64 - 1240).abs() <= 3, "starts {starts:?}");
    assert!((starts[1] as i64 - 31_240).abs() <= 3, "starts {starts:?}");

    // One undo restores BOTH clips (single history entry).
    f.engine.undo().unwrap();
    assert_eq!(clip_starts(&mut f.engine, &f.tgt_track.clone()), vec![0, 30_000]);
    f.engine.redo().unwrap();
    let starts = clip_starts(&mut f.engine, &f.tgt_track.clone());
    assert!((starts[0] as i64 - 1240).abs() <= 3, "starts after redo {starts:?}");
}

#[test]
fn silence_is_an_honest_refusal_not_a_guess() {
    let mut f = setup(0, Some(vec![0.0; (40 * SR) as usize]));
    let error = f
        .engine
        .estimate_multicam_audio_sync(&f.ref_track.clone(), &f.tgt_track.clone())
        .unwrap_err();
    println!("silence refusal: {error}");
    assert!(error.contains("silence"), "error: {error}");
    assert_eq!(clip_starts(&mut f.engine, &f.tgt_track.clone()), vec![0, 30_000]);
}

#[test]
fn unrelated_audio_is_refused() {
    let unrelated = noise((40 * SR) as usize, 999);
    let mut f = setup(0, Some(unrelated));
    let error = f
        .engine
        .estimate_multicam_audio_sync(&f.ref_track.clone(), &f.tgt_track.clone())
        .unwrap_err();
    println!("unrelated refusal: {error}");
    assert!(error.contains("refused"), "error: {error}");
    assert_eq!(clip_starts(&mut f.engine, &f.tgt_track.clone()), vec![0, 30_000]);
}

#[test]
fn frame_blend_toggle_persists_through_epp_and_undoes() {
    let mut f = setup(0, None);
    let clip_id = f.ref_clip.clone();
    f.engine
        .set_clip_speed_curve(&clip_id, SpeedCurve::constant(0.5))
        .unwrap();
    f.engine.set_clip_frame_blend_slowmo(&clip_id, true).unwrap();
    // Undo returns it to off (single history entry).
    f.engine.undo().unwrap();
    let state = f.engine.get_timeline_state().unwrap();
    let clip = state.tracks.iter().flat_map(|t| &t.clips).find(|c| c.id == clip_id).unwrap();
    assert!(!clip.frame_blend_slowmo);
    f.engine.redo().unwrap();

    let dir = tempfile::tempdir().unwrap();
    let project = dir.path().join("blend.epp");
    f.engine.save_project(project.to_str().unwrap()).unwrap();
    f.engine.load_project(project.to_str().unwrap()).unwrap();
    let state = f.engine.get_timeline_state().unwrap();
    let clip = state.tracks.iter().flat_map(|t| &t.clips).find(|c| c.id == clip_id).unwrap();
    assert!(clip.frame_blend_slowmo, "blend toggle must survive save/load");
    println!("epp round-trip: frame_blend_slowmo={}", clip.frame_blend_slowmo);
}
