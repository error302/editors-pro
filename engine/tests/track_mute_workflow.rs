//! Track mute is its own flag, independent of visibility: the Mixer
//! mute button must silence a track without hiding it (and vice versa).

use editors_pro_engine::api::EditorsProEngine;
use editors_pro_engine::project::ProjectSettings;
use editors_pro_engine::timeline::command::{Command, SetTrackLockedCommand, SetTrackMutedCommand};
use editors_pro_engine::timeline::track::{Track, TrackType};
use editors_pro_engine::timeline::Timeline;

fn engine() -> EditorsProEngine {
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine
}

#[test]
fn set_track_muted_command_toggles_without_touching_visibility_and_undoes() {
    let mut timeline = Timeline::new();
    let mut track = Track::new("Audio".into(), TrackType::Audio, 0);
    let track_id = track.id.clone();
    timeline.tracks.push(track);
    track = timeline.tracks[0].clone();
    assert!(track.visible && !track.muted);

    let mut command = SetTrackMutedCommand::new(track_id.clone(), true);
    command.execute(&mut timeline).unwrap();
    assert!(timeline.tracks[0].muted);
    assert!(timeline.tracks[0].visible, "mute must not hide the track");

    command.undo(&mut timeline).unwrap();
    assert!(!timeline.tracks[0].muted);
    assert!(timeline.tracks[0].visible);
}

#[test]
fn engine_set_track_muted_roundtrips_through_timeline_state() {
    let mut editing = engine();
    editing
        .create_project(
            "Mute check",
            Some(ProjectSettings {
                width: 32,
                height: 48,
                ..Default::default()
            }),
        )
        .unwrap();
    let audio = editing.add_track(TrackType::Audio, None).unwrap();

    editing.set_track_muted(&audio.id, true).unwrap();
    let state = editing.get_timeline_state().unwrap();
    let track = state.tracks.iter().find(|t| t.id == audio.id).unwrap();
    assert!(track.muted);
    assert!(track.visible, "muted track stays visible");

    editing.set_track_muted(&audio.id, false).unwrap();
    let state = editing.get_timeline_state().unwrap();
    let track = state.tracks.iter().find(|t| t.id == audio.id).unwrap();
    assert!(!track.muted);
}

#[test]
fn set_track_locked_command_toggles_and_undoes() {
    let mut timeline = Timeline::new();
    let mut track = Track::new("Video".into(), TrackType::Video, 0);
    let track_id = track.id.clone();
    timeline.tracks.push(track);
    track = timeline.tracks[0].clone();
    assert!(!track.locked);

    let mut command = SetTrackLockedCommand::new(track_id.clone(), true);
    command.execute(&mut timeline).unwrap();
    assert!(timeline.tracks[0].locked);
    assert!(timeline.tracks[0].visible, "lock must not affect visibility");

    command.undo(&mut timeline).unwrap();
    assert!(!timeline.tracks[0].locked);
}

#[test]
fn engine_set_track_locked_roundtrips_through_timeline_state() {
    let mut editing = engine();
    editing
        .create_project(
            "Lock check",
            Some(ProjectSettings {
                width: 32,
                height: 48,
                ..Default::default()
            }),
        )
        .unwrap();
    let video = editing.add_track(TrackType::Video, None).unwrap();

    editing.set_track_locked(&video.id, true).unwrap();
    let state = editing.get_timeline_state().unwrap();
    let track = state.tracks.iter().find(|t| t.id == video.id).unwrap();
    assert!(track.locked);

    editing.set_track_locked(&video.id, false).unwrap();
    let state = editing.get_timeline_state().unwrap();
    let track = state.tracks.iter().find(|t| t.id == video.id).unwrap();
    assert!(!track.locked);
}
