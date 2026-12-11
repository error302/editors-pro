//! Constant-speed changes must retime the clip (same source range,
//! scaled timeline duration) and ripple later clips on the track.

use editors_pro_engine::timeline::clip::Clip;
use editors_pro_engine::timeline::command::{Command, SetSpeedCurveCommand};
use editors_pro_engine::timeline::speed_curve::SpeedCurve;
use editors_pro_engine::timeline::track::{Track, TrackType};
use editors_pro_engine::timeline::Timeline;

fn three_clip_timeline() -> (Timeline, String, String, String) {
    let first = Clip::new("first", 0, 5_000);
    let first_id = first.id.clone();
    let second = Clip::new("second", 5_000, 1_000);
    let second_id = second.id.clone();
    let third = Clip::new("third", 6_000, 1_000);
    let third_id = third.id.clone();

    let mut timeline = Timeline::new();
    let mut track = Track::new("Video".into(), TrackType::Video, 0);
    track.add_clip(first);
    track.add_clip(second);
    track.add_clip(third);
    timeline.tracks.push(track);
    timeline.recalculate_duration();
    (timeline, first_id, second_id, third_id)
}

fn clip<'a>(timeline: &'a Timeline, id: &str) -> &'a Clip {
    timeline
        .tracks
        .iter()
        .flat_map(|t| &t.clips)
        .find(|c| c.id == id)
        .unwrap()
}

#[test]
fn half_speed_doubles_duration_and_ripples_later_clips() {
    let (mut timeline, first_id, second_id, third_id) = three_clip_timeline();
    let mut command = SetSpeedCurveCommand::new(first_id.clone(), SpeedCurve::constant(0.5));
    command.execute(&mut timeline).unwrap();

    assert_eq!(clip(&timeline, &first_id).duration_ms, 10_000);
    assert!((clip(&timeline, &first_id).speed() - 0.5).abs() < 0.001);
    assert_eq!(clip(&timeline, &second_id).start_ms, 10_000);
    assert_eq!(clip(&timeline, &third_id).start_ms, 11_000);
    assert_eq!(timeline.duration_ms, 12_000);
}

#[test]
fn speed_change_undo_restores_duration_curve_and_starts() {
    let (mut timeline, first_id, second_id, third_id) = three_clip_timeline();
    let mut command = SetSpeedCurveCommand::new(first_id.clone(), SpeedCurve::constant(0.5));
    command.execute(&mut timeline).unwrap();
    command.undo(&mut timeline).unwrap();

    assert_eq!(clip(&timeline, &first_id).duration_ms, 5_000);
    assert!((clip(&timeline, &first_id).speed() - 1.0).abs() < 0.001);
    assert_eq!(clip(&timeline, &second_id).start_ms, 5_000);
    assert_eq!(clip(&timeline, &third_id).start_ms, 6_000);
    assert_eq!(timeline.duration_ms, 7_000);

    // Redo path: execute again with the stored curve.
    command.execute(&mut timeline).unwrap();
    assert_eq!(clip(&timeline, &first_id).duration_ms, 10_000);
    assert_eq!(clip(&timeline, &second_id).start_ms, 10_000);
}

#[test]
fn double_speed_halves_duration_and_pulls_later_clips_back() {
    let (mut timeline, first_id, second_id, _) = three_clip_timeline();
    let mut command = SetSpeedCurveCommand::new(first_id.clone(), SpeedCurve::constant(2.0));
    command.execute(&mut timeline).unwrap();

    assert_eq!(clip(&timeline, &first_id).duration_ms, 2_500);
    assert_eq!(clip(&timeline, &second_id).start_ms, 2_500);
}

#[test]
fn sequential_speed_changes_preserve_source_range() {
    // 1x (5000ms timeline/source) → 0.5x (10000ms) → 0.25x must end at
    // 20000ms timeline still covering the same 5000ms of source.
    let (mut timeline, first_id, _, _) = three_clip_timeline();
    SetSpeedCurveCommand::new(first_id.clone(), SpeedCurve::constant(0.5))
        .execute(&mut timeline)
        .unwrap();
    SetSpeedCurveCommand::new(first_id.clone(), SpeedCurve::constant(0.25))
        .execute(&mut timeline)
        .unwrap();

    let first = clip(&timeline, &first_id);
    assert_eq!(first.duration_ms, 20_000);
    assert!((first.source_duration_ms() as f64 - 5_000.0).abs() < 1.0);
}

#[test]
fn invalid_speed_is_rejected_without_mutation() {
    let (mut timeline, first_id, second_id, _) = three_clip_timeline();
    let mut command = SetSpeedCurveCommand::new(first_id.clone(), SpeedCurve::constant(0.0));
    assert!(command.execute(&mut timeline).is_err());

    assert_eq!(clip(&timeline, &first_id).duration_ms, 5_000);
    assert_eq!(clip(&timeline, &second_id).start_ms, 5_000);
}

#[test]
fn locked_track_rejects_speed_change() {
    let (mut timeline, first_id, _, _) = three_clip_timeline();
    timeline.tracks[0].locked = true;
    let mut command = SetSpeedCurveCommand::new(first_id.clone(), SpeedCurve::constant(0.5));
    assert!(command.execute(&mut timeline).is_err());
    assert_eq!(clip(&timeline, &first_id).duration_ms, 5_000);
}
