//! Track model - A single horizontal lane on the timeline
//!
//! Each track holds clips of a specific type (video, audio, text, effect)
//! and provides operations for managing clips within the track.

use serde::{Deserialize, Serialize};

use super::clip::Clip;
use crate::effects::transitions::Transition;

/// The type of media a track can contain
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TrackType {
    Audio,
    Text,
    Effect,
    /// Unknown/newer track types deserialize as `Video` instead of
    /// failing the load. Must stay last for serde's `other` fallback.
    #[serde(other)]
    Video,
}

impl std::fmt::Display for TrackType {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            TrackType::Video => write!(f, "Video"),
            TrackType::Audio => write!(f, "Audio"),
            TrackType::Text => write!(f, "Text"),
            TrackType::Effect => write!(f, "Effect"),
        }
    }
}

/// A single track on the timeline containing clips of the same type
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Track {
    /// Unique track identifier
    pub id: String,
    /// Human-readable track name
    pub name: String,
    /// What type of media this track holds
    pub track_type: TrackType,
    /// Video track created by the Overlay action rather than base media import.
    #[serde(default)]
    pub is_overlay: bool,
    /// Clips arranged on this track in temporal order
    pub clips: Vec<Clip>,
    /// Whether the track is locked (prevents editing). `#[serde(default)]`
    /// keeps .epp files saved before lock/mute existed loading with the
    /// documented defaults (unlocked, visible, unmuted, unity gain, centre).
    #[serde(default)]
    pub locked: bool,
    /// Whether the track is visible/audible
    #[serde(default = "default_true")]
    pub visible: bool,
    /// Whether the track is muted
    #[serde(default)]
    pub muted: bool,
    /// Track volume level (0.0 to 2.0, 1.0 = normal)
    #[serde(default = "default_track_volume")]
    pub volume: f32,
    /// Track pan (-1.0 to 1.0, 0.0 = center)
    #[serde(default)]
    pub pan: f32,
    /// Vertical order on the timeline (0 = topmost)
    pub order_index: u32,
}

fn default_true() -> bool {
    true
}

fn default_track_volume() -> f32 {
    1.0
}

impl Track {
    /// Create a new empty track
    pub fn new(name: String, track_type: TrackType, order_index: u32) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            name,
            track_type,
            is_overlay: false,
            clips: Vec::new(),
            locked: false,
            visible: true,
            muted: false,
            volume: 1.0,
            pan: 0.0,
            order_index,
        }
    }

    /// Add a clip to this track, inserting it in temporal order
    pub fn add_clip(&mut self, clip: Clip) {
        // Find the correct position to maintain temporal order
        let insert_pos = self.clips.iter().position(|c| c.start_ms > clip.start_ms)
            .unwrap_or(self.clips.len());
        self.clips.insert(insert_pos, clip);
        log::info!("Added clip to track '{}' at position {}", self.name, insert_pos);
    }

    /// Remove a clip by its ID
    pub fn remove_clip(&mut self, clip_id: &str) -> Option<Clip> {
        if let Some(pos) = self.clips.iter().position(|c| c.id == clip_id) {
            Some(self.clips.remove(pos))
        } else {
            None
        }
    }

    /// Reorder clips by their start_ms (fix temporal ordering)
    pub fn reorder_clips(&mut self) {
        self.clips.sort_by_key(|c| c.start_ms);
    }

    /// Find a clip by its ID
    pub fn find_clip(&self, clip_id: &str) -> Option<&Clip> {
        self.clips.iter().find(|c| c.id == clip_id)
    }

    /// Find a clip mutably by its ID
    pub fn find_clip_mut(&mut self, clip_id: &str) -> Option<&mut Clip> {
        self.clips.iter_mut().find(|c| c.id == clip_id)
    }

    /// Get the total duration of all clips on this track
    pub fn total_duration_ms(&self) -> u64 {
        self.clips.iter().map(|c| c.start_ms + c.effective_duration()).max().unwrap_or(0)
    }

    /// Check if there would be an overlap if a clip is placed at the given position
    pub fn would_overlap(&self, clip_id: &str, new_start_ms: u64, new_duration_ms: u64) -> bool {
        let new_end = new_start_ms + new_duration_ms;
        self.clips.iter()
            .filter(|c| c.id != clip_id) // Exclude the clip being moved
            .any(|c| {
                let clip_end = c.start_ms + c.effective_duration();
                new_start_ms < clip_end && new_end > c.start_ms
            })
    }

    /// Get all clips that overlap with the given time range
    pub fn clips_in_range(&self, start_ms: u64, end_ms: u64) -> Vec<&Clip> {
        self.clips.iter()
            .filter(|c| {
                let clip_end = c.start_ms + c.effective_duration();
                start_ms < clip_end && end_ms > c.start_ms
            })
            .collect()
    }

    /// Only touching clips on one video track share a transition boundary.
    fn video_boundaries(&self) -> impl Iterator<Item = (&Clip, &Clip)> {
        self.clips.windows(2).filter_map(|pair| {
            let (outgoing, incoming) = (&pair[0], &pair[1]);
            (self.track_type == TrackType::Video
                && outgoing.effective_duration() > 0
                && incoming.effective_duration() > 0
                && outgoing.end_ms() == incoming.start_ms)
                .then_some((outgoing, incoming))
        })
    }

    pub(crate) fn transition_boundary(&self, clip_id: &str, direction: &str) -> Option<(&Clip, &Clip)> {
        self.video_boundaries().find(|(outgoing, incoming)| match direction {
            "in" => incoming.id == clip_id,
            "out" => outgoing.id == clip_id,
            _ => false,
        })
    }

    pub(crate) fn transition_at(&self, time_ms: u64) -> Option<(&Clip, &Clip, &Transition, f32)> {
        self.video_boundaries().find_map(|(outgoing, incoming)| {
            let valid = |transition: &&Transition| {
                transition.transition_type.is_rendered_on_timeline()
                    && transition.from_clip_id == outgoing.id
                    && transition.to_clip_id == incoming.id
            };
            let transition = outgoing.transition_out.as_ref().filter(valid)
                .or_else(|| incoming.transition_in.as_ref().filter(valid))?;
            // Each cut can use at most half of either clip, even with a
            // transition on the other end of a short clip.
            let duration = transition.duration_ms
                .min(outgoing.effective_duration())
                .min(incoming.effective_duration());
            let start = incoming.start_ms - duration / 2;
            let end = start + duration;
            if !(start..end).contains(&time_ms) { return None; }
            let progress = (time_ms - start) as f32 / duration as f32;
            Some((outgoing, incoming, transition, progress))
        })
    }

    /// Set the track volume, clamping to valid range
    pub fn set_volume(&mut self, volume: f32) {
        self.volume = volume.clamp(0.0, 2.0);
    }

    /// Toggle the track lock state
    pub fn toggle_lock(&mut self) {
        self.locked = !self.locked;
    }

    /// Toggle the track visibility
    pub fn toggle_visibility(&mut self) {
        self.visible = !self.visible;
    }
}
