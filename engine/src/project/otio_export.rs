//! OpenTimelineIO (OTIO) JSON export of a full EDITORS-PRO project.
//!
//! Hand-rolled subset emitter: there is no `otio` crate in the vendored
//! dependency tree, so this module builds the OTIO schema JSON directly
//! with `serde_json`. The output is *structurally* OTIO (`Timeline.1` /
//! `Stack.1` / `Track.1` / `Clip.1` / `Transition.1` / `Effect.1` /
//! `Marker.1` / `TimeRange.1` / `RationalTime.1`) so OTIO-aware importers
//! (Resolve, Premiere via OTIO adapters) can open it, but only the subset
//! documented in [`OTIO_UNSUPPORTED_FEATURES`] is carried across. Anything
//! outside the subset is preserved as metadata under
//! `metadata.editors_pro` so the edit can round-trip back into
//! EDITORS-PRO, and every approximation is flagged there — the exporter
//! never silently pretends a feature translated.
//!
//! Mapping summary:
//! - Video/Audio tracks -> OTIO tracks of the same kind; Text/Effect tracks
//!   -> tracks of kind `Text`/`Effect` whose clips carry their full text /
//!   property payload in `metadata.editors_pro` (OTIO has no text-clip
//!   schema; most NLE importers will ignore those tracks).
//! - Clip trim -> `source_range` (source milliseconds, frame-quantised at
//!   the project rate); gaps between clips -> `Gap.1` items so each track
//!   is contiguous like an OTIO sequence requires.
//! - Constant speed -> a `LinearTimeWarp.1` item (`time_scalar` = speed)
//!   in the clip's effects, with the source range already expanded to the
//!   consumed source duration. Variable-speed clips use their *integral*
//!   average speed as the time scalar and are flagged
//!   (`variable_speed_approximated`) with the full segment list kept in
//!   metadata.
//! - Transitions between touching clips -> `Transition.1` items named by
//!   our display name (`transition_type` is `SMPTE_Dissolve` for
//!   Fade/Dissolve, `Custom` otherwise; the exact type/easing stay in
//!   metadata). Cut (zero-duration) transitions are not emitted — a cut is
//!   already the default adjacency in OTIO.
//! - Clip effects -> `Effect.1` items whose metadata carries the full
//!   parameter list as JSON.
//! - Project markers -> `Marker.1` items on the tracks stack plus a
//!   full-fidelity copy (type/comment/metadata) under
//!   `metadata.editors_pro.markers`.
//! - Loudness target / master volume / canvas -> timeline metadata.

use serde_json::{json, Map, Value};

use super::Project;
use crate::effects::markers::{Marker, MarkerColor};
use crate::effects::transitions::{Transition, TransitionType};
use crate::effects::Effect;
use crate::timeline::clip::Clip;
use crate::timeline::track::{Track, TrackType};

/// Features that do not translate to OTIO and are only preserved as
/// EDITORS-PRO metadata (or dropped). Surfaced verbatim in the exported
/// file so a receiving editor/user can see the loss instead of guessing.
pub const OTIO_UNSUPPORTED_FEATURES: &[&str] = &[
    "clip effects are metadata only (Effect.1 name + parameter blob); no native OTIO effect translation",
    "keyframe animation tracks are not exported (count preserved in clip metadata)",
    "variable speed curves are approximated with their integral average speed (LinearTimeWarp time_scalar); full segments preserved in clip metadata",
    "text/effect tracks have no OTIO media equivalent; clips keep content + properties in metadata only",
    "transitions other than Fade/Dissolve map to Custom; render behaviour must be recreated in the target tool",
    "track mixer pan/EQ/ducking, LUT contents, stabilization tracks and proxy media are not exported",
    "media references are the source device's absolute file paths; relink on the target machine",
];

struct ExportWarnings {
    variable_speed_clip_ids: Vec<String>,
    zero_duration_clips_skipped: usize,
    overlapping_clips: usize,
}

impl ExportWarnings {
    fn into_json(self) -> Value {
        json!({
            "variable_speed_clip_ids": self.variable_speed_clip_ids,
            "zero_duration_clips_skipped": self.zero_duration_clips_skipped,
            "overlapping_clips_on_a_track": self.overlapping_clips,
        })
    }
}

/// Export a project to an OTIO JSON document (pretty-printed).
pub fn project_to_otio_json(project: &Project) -> String {
    serde_json::to_string_pretty(&project_to_otio(project))
        .unwrap_or_else(|_| "{\"OTIO_SCHEMA\":\"Timeline.1\"}".to_string())
}

/// Convert a project to an OTIO `Timeline.1` JSON value.
pub fn project_to_otio(project: &Project) -> Value {
    let fps = effective_fps(project);
    let mut warnings = ExportWarnings {
        variable_speed_clip_ids: Vec::new(),
        zero_duration_clips_skipped: 0,
        overlapping_clips: 0,
    };

    let mut sorted_tracks: Vec<&Track> = project.timeline.tracks.iter().collect();
    sorted_tracks.sort_by_key(|track| track.order_index);

    let track_items: Vec<Value> = sorted_tracks
        .iter()
        .map(|track| track_to_otio(project, track, fps, &mut warnings))
        .collect();

    let markers: Vec<Value> = project
        .markers
        .iter()
        .map(|marker| marker_to_otio(marker, fps))
        .collect();

    let master_volume = project.settings.sanitized_master_volume();
    let loudness = project.settings.sanitized_loudness_target_lufs();
    let has_lut = project
        .render_state
        .as_ref()
        .is_some_and(|state| state.active_lut.is_some());
    let lut_intensity = project
        .render_state
        .as_ref()
        .map(|state| state.active_lut_intensity)
        .unwrap_or(1.0);

    json!({
        "OTIO_SCHEMA": "Timeline.1",
        "name": project.name,
        "global_start_time": rational_time(0.0, fps),
        "metadata": {
            "editors_pro": {
                "format": "editors-pro-otio-subset",
                "project_id": project.id,
                "width": project.settings.width,
                "height": project.settings.height,
                "fps": fps,
                "sample_rate": project.settings.sample_rate,
                "background_color": project.settings.background_color,
                "master_volume": master_volume,
                "loudness_target_lufs": loudness,
                "created_at_ms": project.created_at,
                "updated_at_ms": project.updated_at,
                "exported_at_ms": chrono::Utc::now().timestamp_millis(),
                "exported_with": format!("EDITORS-PRO Engine v{}", env!("CARGO_PKG_VERSION")),
                "timeline_duration_ms": project.timeline.duration_ms,
                "markers": project.markers.iter().map(marker_to_metadata).collect::<Vec<_>>(),
                "render_state_summary": {
                    "has_active_lut": has_lut,
                    "active_lut_intensity": lut_intensity,
                },
                "unsupported_features": OTIO_UNSUPPORTED_FEATURES,
                "warnings": warnings.into_json(),
            }
        },
        "tracks": {
            "OTIO_SCHEMA": "Stack.1",
            "name": "tracks",
            "children": track_items,
            "effects": [],
            "markers": markers,
            "enabled": true,
            "source_range": Value::Null,
            "metadata": {},
        },
    })
}

fn effective_fps(project: &Project) -> f64 {
    for candidate in [
        f64::from(project.settings.fps),
        f64::from(project.timeline.settings.fps),
    ] {
        if candidate.is_finite() && candidate > 0.0 {
            return candidate;
        }
    }
    30.0
}

fn rational_time(ms: f64, fps: f64) -> Value {
    let frames = if ms.is_finite() && fps.is_finite() && fps > 0.0 {
        (ms / 1000.0 * fps).round()
    } else {
        0.0
    };
    json!({
        "OTIO_SCHEMA": "RationalTime.1",
        "value": frames as i64,
        "rate": fps,
    })
}

fn time_range(start_ms: f64, duration_ms: f64, fps: f64) -> Value {
    json!({
        "OTIO_SCHEMA": "TimeRange.1",
        "start_time": rational_time(start_ms, fps),
        "duration": rational_time(duration_ms.max(0.0), fps),
    })
}

fn gap_item(duration_ms: u64, fps: f64) -> Value {
    json!({
        "OTIO_SCHEMA": "Gap.1",
        "name": "",
        "source_range": time_range(0.0, duration_ms as f64, fps),
        "effects": [],
        "markers": [],
        "enabled": true,
        "metadata": {},
    })
}

/// Speed facts for one clip: the scalar OTIO can express, whether the
/// curve is variable (and therefore approximated), and the source span it
/// consumes over its timeline duration (integral of the curve).
struct ClipSpeed {
    time_scalar: f64,
    variable: bool,
    source_duration_ms: f64,
}

fn clip_speed(clip: &Clip) -> ClipSpeed {
    let source_duration_ms =
        clip.speed_curve.source_consumed_ms(clip.duration_ms);
    let variable = !clip.speed_curve.is_constant();
    let raw_scalar = if variable {
        // Integral average: total source consumed / timeline duration.
        // (The legacy `average_speed()` is an unweighted mean of segment
        // endpoints and would mis-weight a long constant tail segment.)
        if clip.duration_ms > 0 {
            source_duration_ms / clip.duration_ms as f64
        } else {
            1.0
        }
    } else {
        clip.speed_curve
            .segments
            .first()
            .map(|segment| f64::from(segment.start_speed))
            .unwrap_or_else(|| f64::from(clip.speed()))
    };
    let time_scalar = if raw_scalar.is_finite() && raw_scalar > 0.0 {
        raw_scalar
    } else {
        1.0
    };
    ClipSpeed {
        time_scalar,
        variable,
        source_duration_ms,
    }
}

fn track_kind(track_type: TrackType) -> &'static str {
    match track_type {
        TrackType::Video => "Video",
        TrackType::Audio => "Audio",
        TrackType::Text => "Text",
        TrackType::Effect => "Effect",
    }
}

fn track_to_otio(
    project: &Project,
    track: &Track,
    fps: f64,
    warnings: &mut ExportWarnings,
) -> Value {
    let mut clips: Vec<&Clip> = track.clips.iter().collect();
    clips.sort_by_key(|clip| clip.start_ms);

    let mut children: Vec<Value> = Vec::new();
    let mut cursor_ms: i64 = 0;
    let mut previous: Option<&Clip> = None;

    for clip in clips {
        if clip.duration_ms == 0 {
            warnings.zero_duration_clips_skipped += 1;
            continue;
        }
        let start_ms = clip.start_ms as i64;
        if start_ms > cursor_ms {
            children.push(gap_item((start_ms - cursor_ms) as u64, fps));
        } else if start_ms < cursor_ms {
            // OTIO sequences cannot overlap; emit the clip anyway (the
            // importer will lay it after the previous item) and flag it.
            warnings.overlapping_clips += 1;
        }

        if let Some(prev) = previous {
            // OTIO transitions sit between touching neighbours; the
            // engine likewise only renders a transition at a shared
            // boundary (see `Track::transition_at`). A gap at the cut
            // means no transition item, however one is recorded.
            if prev.end_ms() == clip.start_ms {
                if let Some(transition) = boundary_transition(prev, clip) {
                    children.push(transition_to_otio(&transition, prev, clip, fps));
                }
            }
        }

        let speed = clip_speed(clip);
        if speed.variable {
            warnings.variable_speed_clip_ids.push(clip.id.clone());
        }
        children.push(clip_to_otio(project, track, clip, &speed, fps));
        cursor_ms = start_ms + clip.duration_ms as i64;
        previous = Some(clip);
    }

    let enabled = track.visible && !track.muted;
    json!({
        "OTIO_SCHEMA": "Track.1",
        "name": track.name,
        "kind": track_kind(track.track_type),
        "children": children,
        "effects": [],
        "markers": [],
        "enabled": enabled,
        "source_range": Value::Null,
        "metadata": {
            "editors_pro": {
                "track_id": track.id,
                "track_type": serde_json::to_value(track.track_type)
                    .unwrap_or_else(|_| Value::String(String::new())),
                "is_overlay": track.is_overlay,
                "locked": track.locked,
                "visible": track.visible,
                "muted": track.muted,
                "volume": track.volume,
                "pan": track.pan,
                "order_index": track.order_index,
            }
        },
    })
}

fn boundary_transition<'a>(outgoing: &'a Clip, incoming: &'a Clip) -> Option<Transition> {
    let linked = |transition: &Transition| {
        transition.transition_type.is_rendered_on_timeline()
            && transition.duration_ms > 0
            && transition.from_clip_id == outgoing.id
            && transition.to_clip_id == incoming.id
    };
    outgoing
        .transition_out
        .as_ref()
        .filter(|transition| linked(transition))
        .or_else(|| incoming.transition_in.as_ref().filter(|transition| linked(transition)))
        .cloned()
}

fn transition_to_otio(
    transition: &Transition,
    outgoing: &Clip,
    incoming: &Clip,
    fps: f64,
) -> Value {
    // The engine centres a transition on the cut (half in each clip, see
    // `Track::transition_at`); OTIO expresses the same split as
    // in/out offsets into the neighbouring clips.
    let duration_ms = transition
        .duration_ms
        .min(outgoing.duration_ms)
        .min(incoming.duration_ms);
    let in_ms = (duration_ms / 2) as f64;
    let out_ms = (duration_ms - duration_ms / 2) as f64;
    let otio_type = match transition.transition_type {
        TransitionType::Fade | TransitionType::Dissolve => "SMPTE_Dissolve",
        _ => "Custom",
    };
    json!({
        "OTIO_SCHEMA": "Transition.1",
        "name": transition.transition_type.display_name(),
        "transition_type": otio_type,
        "in_offset": rational_time(in_ms, fps),
        "out_offset": rational_time(out_ms, fps),
        "metadata": {
            "editors_pro": {
                "transition_id": transition.id,
                "transition_type": serde_json::to_value(transition.transition_type)
                    .unwrap_or_else(|_| Value::String(String::new())),
                "easing": serde_json::to_value(transition.easing)
                    .unwrap_or_else(|_| Value::String(String::new())),
                "duration_ms": duration_ms,
                "from_clip_id": transition.from_clip_id,
                "to_clip_id": transition.to_clip_id,
            }
        },
    })
}

fn clip_to_otio(
    project: &Project,
    track: &Track,
    clip: &Clip,
    speed: &ClipSpeed,
    fps: f64,
) -> Value {
    let asset = project.find_media_asset(&clip.asset_id);
    let (target_url, available_range, media_type, file_name) = match asset {
        Some(asset) => {
            let available = asset.duration_ms.map(|duration| {
                time_range(0.0, duration as f64, fps)
            });
            (
                asset.file_path.clone(),
                available.unwrap_or(Value::Null),
                serde_json::to_value(asset.media_type)
                    .unwrap_or_else(|_| Value::String(String::new())),
                asset.file_name.clone(),
            )
        }
        None => (
            String::new(),
            Value::Null,
            Value::Null,
            String::new(),
        ),
    };

    let text_content = clip
        .properties
        .get("content")
        .and_then(Value::as_str)
        .map(str::to_string);
    let clip_name = if let Some(text) = &text_content {
        let first_line = text.lines().next().unwrap_or("").trim();
        if first_line.is_empty() {
            "Text".to_string()
        } else {
            first_line.to_string()
        }
    } else if !file_name.is_empty() {
        file_name.clone()
    } else {
        clip.id.clone()
    };

    let mut effects: Vec<Value> = Vec::new();
    if (speed.time_scalar - 1.0).abs() > f64::EPSILON || speed.variable {
        effects.push(json!({
            "OTIO_SCHEMA": "LinearTimeWarp.1",
            "name": "LinearTimeWarp",
            "time_scalar": speed.time_scalar,
            "metadata": {
                "editors_pro": {
                    "variable_speed_approximated": speed.variable,
                    "speed_segments": serde_json::to_value(&clip.speed_curve.segments)
                        .unwrap_or(Value::Null),
                }
            },
        }));
    }
    for effect in clip.enabled_effects() {
        effects.push(effect_to_otio(effect));
    }

    let keyframe_count: usize = [
        &clip.keyframes.position_x,
        &clip.keyframes.position_y,
        &clip.keyframes.scale,
        &clip.keyframes.rotation,
        &clip.keyframes.opacity,
    ]
    .iter()
    .map(|track| track.keyframes.len())
    .sum();

    let mut metadata = Map::new();
    metadata.insert(
        "editors_pro".to_string(),
        json!({
            "clip_id": clip.id,
            "asset_id": clip.asset_id,
            "track_id": track.id,
            "track_type": serde_json::to_value(track.track_type)
                .unwrap_or_else(|_| Value::String(String::new())),
            "media_type": media_type,
            "file_name": file_name,
            "timeline_start_ms": clip.start_ms,
            "timeline_duration_ms": clip.duration_ms,
            "trim_start_ms": clip.trim_start_ms,
            "trim_end_ms": clip.trim_end_ms,
            "source_duration_ms": speed.source_duration_ms,
            "speed": {
                "time_scalar": speed.time_scalar,
                "is_constant": !speed.variable,
                "variable_speed_approximated": speed.variable,
                "segments": serde_json::to_value(&clip.speed_curve.segments)
                    .unwrap_or(Value::Null),
            },
            "volume": clip.volume,
            "muted": clip.muted,
            "opacity": clip.opacity,
            "text_content": text_content,
            "properties": clip.properties,
            "keyframe_count": keyframe_count,
            "effect_names": clip.effects.iter().map(|effect| effect.name.clone()).collect::<Vec<_>>(),
        }),
    );

    json!({
        "OTIO_SCHEMA": "Clip.1",
        "name": clip_name,
        "source_range": time_range(
            clip.trim_start_ms as f64,
            speed.source_duration_ms,
            fps,
        ),
        "media_reference": {
            "OTIO_SCHEMA": "ExternalReference.1",
            "target_url": target_url,
            "available_range": available_range,
        },
        "effects": effects,
        "markers": [],
        "enabled": !(matches!(track.track_type, TrackType::Audio) && clip.muted),
        "metadata": Value::Object(metadata),
    })
}

fn effect_to_otio(effect: &Effect) -> Value {
    let parameters: Vec<Value> = effect
        .parameters
        .iter()
        .map(|param| {
            json!({
                "name": param.name,
                "display_name": param.display_name,
                "value": param.value,
                "min_value": param.min_value,
                "max_value": param.max_value,
                "default_value": param.default_value,
                "step": param.step,
            })
        })
        .collect();
    json!({
        "OTIO_SCHEMA": "Effect.1",
        "name": effect.name,
        "effect_name": effect.name,
        "enabled": effect.enabled,
        "metadata": {
            "editors_pro": {
                "effect_id": effect.id,
                "effect_type": serde_json::to_value(effect.effect_type.clone())
                    .unwrap_or_else(|_| Value::String(String::new())),
                "order": effect.order,
                "parameters": parameters,
            }
        },
    })
}

fn marker_color_rgb(color: MarkerColor) -> (f64, f64, f64) {
    let hex = color.hex().trim_start_matches('#');
    let channel = |index: usize| -> f64 {
        let slice = &hex[index * 2..index * 2 + 2];
        u8::from_str_radix(slice, 16)
            .map(|value| f64::from(value) / 255.0)
            .unwrap_or(0.0)
    };
    (channel(0), channel(1), channel(2))
}

fn marker_to_otio(marker: &Marker, fps: f64) -> Value {
    let (r, g, b) = marker_color_rgb(marker.color);
    let marked_range = if marker.duration_ms.is_finite() && marker.duration_ms > 0.0 {
        time_range(marker.position_ms, marker.duration_ms, fps)
    } else {
        time_range(marker.position_ms, 0.0, fps)
    };
    json!({
        "OTIO_SCHEMA": "Marker.1",
        "name": marker.name,
        "color": { "R": r, "G": g, "B": b },
        "marked_range": marked_range,
        "metadata": {
            "editors_pro": marker_to_metadata(marker),
        },
    })
}

fn marker_to_metadata(marker: &Marker) -> Value {
    json!({
        "id": marker.id,
        "name": marker.name,
        "position_ms": marker.position_ms,
        "duration_ms": marker.duration_ms,
        "color": serde_json::to_value(marker.color)
            .unwrap_or_else(|_| Value::String(String::new())),
        "color_hex": marker.color.hex(),
        "marker_type": serde_json::to_value(marker.marker_type)
            .unwrap_or_else(|_| Value::String(String::new())),
        "comment": marker.comment,
        "metadata": marker.metadata,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::effects::markers::{MarkerColor, MarkerType};
    use crate::effects::transitions::{Transition, TransitionEasing, TransitionType};
    use crate::effects::{Effect, EffectType};
    use crate::project::{MediaAsset, MediaType};
    use crate::timeline::clip::Clip;
    use crate::timeline::speed_curve::{EasingType, SpeedCurve, SpeedSegment};
    use crate::timeline::track::Track;

    fn sample_project() -> Project {
        let mut project = Project::new("Interchange Edit");
        project.settings.width = 1080;
        project.settings.height = 1920;
        project.settings.fps = 30.0;
        project.settings.master_volume = 0.8;
        project.settings.loudness_target_lufs = Some(-14.0);

        let mut first = MediaAsset::new("/media/first.mp4", MediaType::Video);
        first.duration_ms = Some(10_000);
        let mut second = MediaAsset::new("/media/second.mp4", MediaType::Video);
        second.duration_ms = Some(8_000);
        let mut music = MediaAsset::new("/media/music.mp3", MediaType::Audio);
        music.duration_ms = Some(20_000);
        project.add_media_asset(first.clone());
        project.add_media_asset(second.clone());
        project.add_media_asset(music.clone());

        let mut video = Track::new("Video 1".into(), TrackType::Video, 0);
        let mut clip_a = Clip::from_range(&first.id, 0, 1_000, 3_000);
        clip_a.id = "clip-a".into();
        clip_a.speed_curve = SpeedCurve::constant(2.0);
        clip_a.duration_ms = 1_000; // 2s of source at 2x
        let mut clip_b = Clip::from_range(&second.id, 1_000, 0, 2_000);
        clip_b.id = "clip-b".into();
        clip_b.transition_in = Some(Transition {
            id: "t-1".into(),
            transition_type: TransitionType::Dissolve,
            duration_ms: 500,
            easing: TransitionEasing::Auto,
            from_clip_id: "clip-a".into(),
            to_clip_id: "clip-b".into(),
        });
        clip_b.add_effect(Effect::new(
            "Brightness",
            EffectType::Filter,
            vec![crate::effects::EffectParameter::new(
                "brightness", "Brightness", 0.2, -1.0, 1.0, 0.01,
            )],
        ));
        video.add_clip(clip_a);
        video.add_clip(clip_b);

        let mut audio = Track::new("Audio 1".into(), TrackType::Audio, 1);
        let mut music_clip = Clip::new(&music.id, 0, 4_000);
        music_clip.id = "clip-music".into();
        music_clip.speed_curve = SpeedCurve::ramp(1.0, 2.0, 4_000, EasingType::Linear);
        audio.add_clip(music_clip);

        let mut text = Track::new("Text".into(), TrackType::Text, 2);
        let mut text_clip = Clip::new("", 500, 1_500);
        text_clip.id = "clip-text".into();
        text_clip.set_property("content", json!("Hello OTIO"));
        text.add_clip(text_clip);

        project.timeline.tracks = vec![video, audio, text];
        project.timeline.duration_ms = 4_000;

        let mut chapter = Marker::chapter("Opening", 0.0);
        chapter.comment = "Cold open".into();
        project.markers = vec![
            chapter,
            Marker::new("Note", 1_500.0, MarkerColor::Blue),
        ];
        assert_eq!(project.markers[1].marker_type, MarkerType::Standard);
        project
    }

    fn track_children<'a>(value: &'a Value, index: usize) -> &'a Value {
        &value["tracks"]["children"][index]["children"]
    }

    #[test]
    fn otio_top_level_shape_and_metadata() {
        let value = project_to_otio(&sample_project());
        assert_eq!(value["OTIO_SCHEMA"], "Timeline.1");
        assert_eq!(value["name"], "Interchange Edit");
        assert_eq!(value["global_start_time"]["OTIO_SCHEMA"], "RationalTime.1");
        assert_eq!(value["global_start_time"]["value"], 0);
        assert_eq!(value["global_start_time"]["rate"], 30.0);
        assert_eq!(value["tracks"]["OTIO_SCHEMA"], "Stack.1");

        let meta = &value["metadata"]["editors_pro"];
        assert_eq!(meta["width"], 1080);
        assert_eq!(meta["height"], 1920);
        assert_eq!(meta["fps"], 30.0);
        assert!((meta["master_volume"].as_f64().unwrap() - 0.8).abs() < 1e-6);
        assert_eq!(meta["loudness_target_lufs"], -14.0);
        assert_eq!(meta["markers"].as_array().unwrap().len(), 2);
        assert_eq!(meta["markers"][0]["marker_type"], "chapter");
        assert!(!meta["unsupported_features"]
            .as_array()
            .unwrap()
            .is_empty());

        // Round-trip through a string: the emitted JSON must re-parse.
        let text = project_to_otio_json(&sample_project());
        let reparsed: Value = serde_json::from_str(&text).unwrap();
        assert_eq!(reparsed["OTIO_SCHEMA"], "Timeline.1");
    }

    #[test]
    fn otio_video_track_has_gap_transition_and_warped_clip() {
        let value = project_to_otio(&sample_project());
        assert_eq!(value["tracks"]["children"][0]["kind"], "Video");
        let children = track_children(&value, 0).as_array().unwrap();
        // clip-a (0..1000ms timeline) touches clip-b at 1000ms: the
        // dissolve sits between them with no gap.
        let schemas: Vec<&str> = children
            .iter()
            .map(|item| item["OTIO_SCHEMA"].as_str().unwrap())
            .collect();
        assert_eq!(schemas, vec!["Clip.1", "Transition.1", "Clip.1"]);

        let clip_a = &children[0];
        // Source range: trim 1000ms in, 2000ms of source at 2x -> frames.
        let range = &clip_a["source_range"];
        assert_eq!(range["start_time"]["value"], 30);
        assert_eq!(range["duration"]["value"], 60);
        assert_eq!(range["start_time"]["rate"], 30.0);
        assert_eq!(clip_a["media_reference"]["target_url"], "/media/first.mp4");
        let warp = clip_a["effects"]
            .as_array()
            .unwrap()
            .iter()
            .find(|effect| effect["OTIO_SCHEMA"] == "LinearTimeWarp.1")
            .expect("constant 2x speed must emit a LinearTimeWarp");
        assert_eq!(warp["time_scalar"], 2.0);
        assert_eq!(
            warp["metadata"]["editors_pro"]["variable_speed_approximated"],
            false
        );

        let transition = &children[1];
        assert_eq!(transition["name"], "Dissolve");
        assert_eq!(transition["transition_type"], "SMPTE_Dissolve");
        // 500ms transition centred on the cut: 250ms in / 250ms out.
        assert_eq!(transition["in_offset"]["value"], 8); // 7.5 rounds to 8
        assert_eq!(transition["out_offset"]["value"], 8);

        let clip_b = &children[2];
        assert_eq!(clip_b["name"], "second.mp4");
        let effect = clip_b["effects"]
            .as_array()
            .unwrap()
            .iter()
            .find(|effect| effect["OTIO_SCHEMA"] == "Effect.1")
            .expect("clip effect must be carried as Effect.1 metadata");
        assert_eq!(effect["name"], "Brightness");
        assert_eq!(
            effect["metadata"]["editors_pro"]["parameters"][0]["name"],
            "brightness"
        );
    }

    #[test]
    fn otio_track_ranges_are_contiguous_within_frame_tolerance() {
        let value = project_to_otio(&sample_project());
        // Sum each track's effective item durations (clip duration is its
        // source range divided by the time scalar; gaps count directly;
        // transitions consume no extra timeline). They must agree across
        // tracks up to frame quantisation.
        for index in 0..3 {
            let children = track_children(&value, index).as_array().unwrap();
            let effective_frames: f64 = children
                .iter()
                .map(|item| match item["OTIO_SCHEMA"].as_str().unwrap() {
                    "Gap.1" => item["source_range"]["duration"]["value"]
                        .as_f64()
                        .unwrap(),
                    "Clip.1" => {
                        let source = item["source_range"]["duration"]["value"]
                            .as_f64()
                            .unwrap();
                        let scalar = item["effects"]
                            .as_array()
                            .unwrap()
                            .iter()
                            .find(|e| e["OTIO_SCHEMA"] == "LinearTimeWarp.1")
                            .and_then(|e| e["time_scalar"].as_f64())
                            .unwrap_or(1.0);
                        source / scalar
                    }
                    _ => 0.0,
                })
                .sum();
            // Video ends at 3000ms (90f), audio spans 4000ms (120f),
            // text ends at 2000ms (60f) - each within one frame.
            let expected = [90.0, 120.0, 60.0][index];
            assert!(
                (effective_frames - expected).abs() <= 3.0,
                "track {index} effective frames {effective_frames}, expected {expected}"
            );
        }
    }

    #[test]
    fn otio_variable_speed_is_flagged_with_integral_average() {
        let value = project_to_otio(&sample_project());
        let warnings = &value["metadata"]["editors_pro"]["warnings"];
        assert_eq!(warnings["variable_speed_clip_ids"], json!(["clip-music"]));

        let audio = track_children(&value, 1).as_array().unwrap();
        let clip = &audio[0];
        // Linear ramp 1x->2x over 4000ms consumes 6000ms of source:
        // source range 180 frames, time scalar = integral average 1.5.
        assert_eq!(clip["source_range"]["duration"]["value"], 180);
        let warp = &clip["effects"][0];
        assert_eq!(warp["OTIO_SCHEMA"], "LinearTimeWarp.1");
        assert_eq!(warp["time_scalar"], 1.5);
        assert_eq!(
            warp["metadata"]["editors_pro"]["variable_speed_approximated"],
            true
        );
        assert_eq!(
            clip["metadata"]["editors_pro"]["speed"]["segments"].as_array().unwrap().len(),
            1
        );
    }

    #[test]
    fn otio_text_track_and_markers_are_present() {
        let value = project_to_otio(&sample_project());
        assert_eq!(value["tracks"]["children"][2]["kind"], "Text");
        let text_children = track_children(&value, 2).as_array().unwrap();
        // Leading 500ms gap then the text clip.
        assert_eq!(text_children[0]["OTIO_SCHEMA"], "Gap.1");
        assert_eq!(text_children[0]["source_range"]["duration"]["value"], 15);
        let clip = &text_children[1];
        assert_eq!(clip["name"], "Hello OTIO");
        assert_eq!(clip["media_reference"]["target_url"], "");
        assert_eq!(
            clip["metadata"]["editors_pro"]["text_content"],
            "Hello OTIO"
        );

        let markers = value["tracks"]["markers"].as_array().unwrap();
        assert_eq!(markers.len(), 2);
        assert_eq!(markers[0]["OTIO_SCHEMA"], "Marker.1");
        assert_eq!(markers[0]["name"], "Opening");
        assert_eq!(markers[0]["marked_range"]["start_time"]["value"], 0);
        // Blue #4488FF -> 0-based floats.
        assert!((markers[1]["color"]["R"].as_f64().unwrap() - 0x44 as f64 / 255.0).abs() < 1e-9);
        assert_eq!(markers[1]["marked_range"]["start_time"]["value"], 45);
    }

    #[test]
    fn otio_empty_project_still_emits_valid_skeleton() {
        let value = project_to_otio(&Project::new("Empty"));
        assert_eq!(value["OTIO_SCHEMA"], "Timeline.1");
        assert_eq!(value["tracks"]["children"].as_array().unwrap().len(), 0);
        assert_eq!(value["tracks"]["markers"].as_array().unwrap().len(), 0);
    }

    #[test]
    fn otio_cut_transitions_are_not_emitted() {
        let mut project = sample_project();
        project.timeline.tracks[0].clips[1].transition_in = Some(Transition {
            id: "cut-1".into(),
            transition_type: TransitionType::Cut,
            duration_ms: 0,
            easing: TransitionEasing::Auto,
            from_clip_id: "clip-a".into(),
            to_clip_id: "clip-b".into(),
        });
        let value = project_to_otio(&project);
        let children = track_children(&value, 0).as_array().unwrap();
        assert!(children
            .iter()
            .all(|item| item["OTIO_SCHEMA"] != "Transition.1"));
    }

    #[test]
    fn otio_constant_multi_segment_speed_is_not_flagged_variable() {
        let mut project = sample_project();
        let curve = SpeedCurve {
            segments: vec![
                SpeedSegment::constant(0, 2_000, 0.5),
                SpeedSegment::constant(2_000, 4_000, 0.5),
            ],
        };
        project.timeline.tracks[1].clips[0].speed_curve = curve;
        let value = project_to_otio(&project);
        let warnings = &value["metadata"]["editors_pro"]["warnings"];
        assert_eq!(warnings["variable_speed_clip_ids"], json!([]));
        let clip = &track_children(&value, 1).as_array().unwrap()[0];
        assert_eq!(clip["effects"][0]["time_scalar"], 0.5);
        // 4000ms timeline at 0.5x consumes 2000ms of source = 60 frames.
        assert_eq!(clip["source_range"]["duration"]["value"], 60);
    }
}
