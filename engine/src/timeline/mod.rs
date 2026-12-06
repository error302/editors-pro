//! Timeline module - Core data model for the editing timeline
//!
//! The timeline is the heart of the editor. It contains tracks
//! (video, audio, text, effect) arranged vertically, and clips
//! arranged horizontally on each track representing segments of media.

pub mod advanced_trim;
pub mod clip;
pub mod command;
pub mod edit;
pub mod keyframe;
pub mod speed_curve;
pub mod track;

#[cfg(test)]
mod clip_tests;
#[cfg(test)]
mod command_tests;
#[cfg(test)]
mod track_tests;

use serde::{Deserialize, Serialize};
use std::collections::HashMap;

use clip::Clip;
use command::CommandHistory;
use track::Track;

/// Unique identifier for a timeline
pub type TimelineId = String;

/// The main timeline structure holding all tracks and providing
/// operations for editing, navigation, and rendering.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Timeline {
    pub id: TimelineId,
    pub tracks: Vec<Track>,
    pub duration_ms: u64,
    pub settings: TimelineSettings,
    #[serde(skip)]
    pub command_history: CommandHistory,
}

/// Settings that define the timeline's properties
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TimelineSettings {
    pub width: u32,
    pub height: u32,
    pub fps: f32,
    pub sample_rate: u32,
    pub background_color: String,
}

impl Default for TimelineSettings {
    fn default() -> Self {
        Self {
            width: 1920,
            height: 1080,
            fps: 30.0,
            sample_rate: 44100,
            background_color: "#000000".to_string(),
        }
    }
}

impl Timeline {
    /// Create a new empty timeline with default settings
    pub fn new() -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            tracks: Vec::new(),
            duration_ms: 0,
            settings: TimelineSettings::default(),
            command_history: CommandHistory::new(),
        }
    }

    /// Create a timeline with custom settings
    pub fn with_settings(settings: TimelineSettings) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            tracks: Vec::new(),
            duration_ms: 0,
            settings,
            command_history: CommandHistory::new(),
        }
    }

    /// Add a new track to the timeline
    pub fn add_track(&mut self, track_type: track::TrackType, name: Option<String>) -> &Track {
        let order_index = self.tracks.len() as u32;
        let track_name = name.unwrap_or_else(|| {
            let type_name = match track_type {
                track::TrackType::Video => "Video",
                track::TrackType::Audio => "Audio",
                track::TrackType::Text => "Text",
                track::TrackType::Effect => "Effect",
            };
            format!("{} {}", type_name, order_index + 1)
        });

        let track = Track::new(track_name, track_type, order_index);
        self.tracks.push(track);
        self.tracks.last().unwrap()
    }

    /// Remove a track by its ID
    pub fn remove_track(&mut self, track_id: &str) -> Option<Track> {
        if let Some(pos) = self.tracks.iter().position(|t| t.id == track_id) {
            let removed = self.tracks.remove(pos);
            // Re-order remaining tracks
            for (i, track) in self.tracks.iter_mut().enumerate() {
                track.order_index = i as u32;
            }
            self.recalculate_duration();
            Some(removed)
        } else {
            None
        }
    }

    /// Find a track by ID
    pub fn find_track(&self, track_id: &str) -> Option<&Track> {
        self.tracks.iter().find(|t| t.id == track_id)
    }

    /// Find a track mutably by ID
    pub fn find_track_mut(&mut self, track_id: &str) -> Option<&mut Track> {
        self.tracks.iter_mut().find(|t| t.id == track_id)
    }

    /// Find a clip across all tracks by its ID
    pub fn find_clip(&self, clip_id: &str) -> Option<(&Track, &Clip)> {
        for track in &self.tracks {
            if let Some(clip) = track.find_clip(clip_id) {
                return Some((track, clip));
            }
        }
        None
    }

    /// Find a clip mutably across all tracks
    pub fn find_clip_mut(&mut self, clip_id: &str) -> Option<&mut Clip> {
        for track in &mut self.tracks {
            if let Some(clip) = track.find_clip_mut(clip_id) {
                return Some(clip);
            }
        }
        None
    }

    /// Add a clip to a specific track
    pub fn add_clip_to_track(&mut self, track_id: &str, clip: Clip) -> Result<(), String> {
        if let Some(track) = self.find_track_mut(track_id) {
            track.add_clip(clip);
            self.recalculate_duration();
            Ok(())
        } else {
            Err(format!("Track {} not found", track_id))
        }
    }

    /// Remove a clip from any track
    pub fn remove_clip(&mut self, clip_id: &str) -> Option<Clip> {
        for track in &mut self.tracks {
            if let Some(clip) = track.remove_clip(clip_id) {
                self.recalculate_duration();
                return Some(clip);
            }
        }
        None
    }

    /// Split a clip at the given timestamp
    pub fn split_clip(&mut self, clip_id: &str, time_ms: u64) -> Result<(Clip, Clip), String> {
        let [left, right]: [Clip; 2] = self.split_clip_many(clip_id, &[time_ms])?
            .try_into().map_err(|_| "Split did not produce two clips")?;
        Ok((left, right))
    }

    pub(crate) fn split_clip_many(&mut self, clip_id: &str, times_ms: &[u64]) -> Result<Vec<Clip>, String> {
        self.replace_clip_range(clip_id, None, times_ms)
    }

    pub(crate) fn replace_clip_range(
        &mut self,
        clip_id: &str,
        keep: Option<(u64, u64)>,
        times_ms: &[u64],
    ) -> Result<Vec<Clip>, String> {
        let (track, original) = self.find_clip(clip_id)
            .ok_or_else(|| format!("Clip {} not found", clip_id))?;
        if track.locked || original.is_edit_locked() {
            return Err("Track or clip is locked".into());
        }
        let track_id = track.id.clone();
        for clip in self.tracks.iter().flat_map(|t| &t.clips) { clip.checked_end_ms()?; }

        let end = original.checked_end_ms()?;
        let (keep_start, keep_end) = keep.unwrap_or((original.start_ms, end));
        if keep_start < original.start_ms || keep_end > end || keep_start >= keep_end {
            return Err("Choose a positive range within the reviewed clip".into());
        }
        let keep_in = keep_start == original.start_ms;
        let keep_out = keep_end == end;
        if times_ms.is_empty() && keep_in && keep_out {
            return Err("The proposed edit does not change the clip".into());
        }
        if times_ms.len() > 8 || times_ms.windows(2).any(|pair| pair[0] >= pair[1])
            || times_ms.iter().any(|time| *time <= keep_start || *time >= keep_end)
        {
            return Err("Choose up to eight increasing split times inside the retained range".into());
        }
        let speed = original.constant_speed_for_edit()?;
        original.trim_start_ms
            .checked_add(Clip::source_delta(original.duration_ms, speed)?)
            .and_then(|value| value.checked_add(original.trim_end_ms))
            .ok_or("Source trim overflow")?;

        // Source edges are measured from the original. Fractional-speed
        // rounding cannot accumulate across trims and cuts.
        let boundaries: Vec<_> = std::iter::once(keep_start)
            .chain(times_ms.iter().copied())
            .chain(std::iter::once(keep_end))
            .collect();
        let mut pieces = Vec::with_capacity(times_ms.len() + 1);
        for edge in boundaries.windows(2) {
            let mut piece = if times_ms.is_empty() {
                original.clone()
            } else {
                original.independent_copy()
            };
            piece.start_ms = edge[0];
            piece.duration_ms = edge[1] - edge[0];
            piece.trim_start_ms += Clip::source_delta(edge[0] - original.start_ms, speed)?;
            piece.trim_end_ms += Clip::source_delta(end - edge[1], speed)?;
            if edge[0] != original.start_ms {
                piece.transition_in = None;
            }
            if edge[1] != end {
                piece.transition_out = None;
            }
            pieces.push(piece);
        }
        let first = &pieces[0];
        let last = pieces.last().ok_or("Split did not produce a final clip")?;

        // Validate linked neighbors before publishing a replacement track.
        let mut candidate = track.clone();
        for neighbor in &mut candidate.clips {
            if neighbor.id == original.id { continue; }
            let locked = neighbor.is_edit_locked();
            for slot in [&mut neighbor.transition_in, &mut neighbor.transition_out] {
                let Some(link) = slot else { continue };
                if link.from_clip_id != original.id && link.to_clip_id != original.id { continue; }
                let detach = (link.from_clip_id == original.id && !keep_out)
                    || (link.to_clip_id == original.id && !keep_in);
                // A trim-only plan keeps the clip ID. A retained boundary
                // already points to the correct clip and needs no edit.
                if !detach && times_ms.is_empty() {
                    continue;
                }
                if locked {
                    return Err("A linked neighboring clip is locked".into());
                }
                if detach {
                    *slot = None;
                    continue;
                }
                if link.from_clip_id == original.id { link.from_clip_id = last.id.clone(); }
                if link.to_clip_id == original.id { link.to_clip_id = first.id.clone(); }
                if let Some(boundary) = [&first.transition_in, &last.transition_out]
                    .into_iter().flatten().find(|b| b.from_clip_id == link.from_clip_id && b.to_clip_id == link.to_clip_id) {
                    link.id = boundary.id.clone();
                }
            }
        }
        candidate.remove_clip(clip_id);
        for piece in &pieces {
            candidate.add_clip(piece.clone());
        }
        *self.find_track_mut(&track_id).ok_or("Track not found")? = candidate;
        self.recalculate_duration();

        Ok(pieces)
    }

    /// Recalculate the total timeline duration based on all clips
    pub fn recalculate_duration(&mut self) {
        let max_end = self.tracks.iter().flat_map(|t| {
            t.clips.iter().map(|c| c.start_ms + c.effective_duration())
        }).max();

        self.duration_ms = max_end.unwrap_or(0);
    }

    /// Get all clips at a specific timestamp (for rendering)
    pub fn get_clips_at_time(&self, time_ms: u64) -> Vec<(&Track, &Clip)> {
        self.tracks.iter()
            .filter(|t| t.visible)
            .flat_map(|track| {
                track.clips.iter()
                    .filter(move |clip| time_ms >= clip.start_ms && time_ms < clip.start_ms + clip.effective_duration())
                    .map(move |clip| (track, clip))
            })
            .collect()
    }

    /// Phase B.12: get the total duration in seconds.
    pub fn get_duration(&self) -> f64 {
        self.duration_ms as f64 / 1000.0
    }

    /// Phase B.12: find a clip at a given time (seconds).
    pub fn find_clip_at(&self, time_s: f64) -> Option<&Clip> {
        let time_ms = (time_s * 1000.0) as u64;
        self.tracks.iter()
            .flat_map(|t| t.clips.iter())
            .find(|c| time_ms >= c.start_ms && time_ms < c.start_ms + c.effective_duration())
    }

    /// Compatibility alias for find_clip_at
    pub fn find_clip_at_time(&self, time_s: f64) -> Option<&Clip> {
        self.find_clip_at(time_s)
    }

    /// Get tracks filtered by type
    pub fn tracks_of_type(&self, track_type: track::TrackType) -> Vec<&Track> {
        self.tracks.iter().filter(|t| t.track_type == track_type).collect()
    }

    /// Export the timeline state as a serializable format (for project saving)
    pub fn to_save_data(&self) -> TimelineSaveData {
        TimelineSaveData {
            id: self.id.clone(),
            tracks: self.tracks.clone(),
            duration_ms: self.duration_ms,
            settings: self.settings.clone(),
        }
    }
}

/// Serializable timeline data (without command history which is runtime-only)
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TimelineSaveData {
    pub id: TimelineId,
    pub tracks: Vec<Track>,
    pub duration_ms: u64,
    pub settings: TimelineSettings,
}

impl From<TimelineSaveData> for Timeline {
    fn from(data: TimelineSaveData) -> Self {
        Self {
            id: data.id,
            tracks: data.tracks,
            duration_ms: data.duration_ms,
            settings: data.settings,
            command_history: CommandHistory::new(),
        }
    }
}
