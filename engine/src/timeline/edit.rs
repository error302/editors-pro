//! Atomic clip edits. Candidate track state is validated completely before
//! publication; history stores tracks, never a recursively cloned Timeline.

use super::clip::Clip;
use super::command::{Command, CommandResult};
use super::track::Track;
use super::Timeline;

#[derive(Debug, Clone, Copy)]
pub enum ClipEditOperation {
    Duplicate,
    RippleDelete,
    TrimIn { time_ms: u64 },
    TrimOut { time_ms: u64 },
    RippleTrimOut { time_ms: u64 },
    Slip { source_start_ms: u64, source_duration_ms: u64 },
}

/// Change one clip's contribution to the audio mix in one history entry.
/// The tuple is `(volume, muted, pitch_lock)`.
#[derive(Debug)]
pub struct ClipAudioCommand {
    pub clip_id: String,
    pub before: (f32, bool, bool),
    pub after: (f32, bool, bool),
}

impl ClipAudioCommand {
    fn apply(&self, timeline: &mut Timeline, value: (f32, bool, bool)) -> Result<CommandResult, String> {
        let clip = timeline.find_clip_mut(&self.clip_id).ok_or("Clip not found")?;
        (clip.volume, clip.muted, clip.pitch_lock) = value;
        Ok(CommandResult {
            success: true,
            message: "Clip audio updated".into(),
            affected_clip_ids: vec![self.clip_id.clone()],
        })
    }
}

impl Command for ClipAudioCommand {
    fn execute(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        self.apply(timeline, self.after)
    }

    fn undo(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        self.apply(timeline, self.before)
    }

    fn description(&self) -> String {
        "Change clip audio".into()
    }
}

/// Toggle frame-blend slow motion on one clip in one history entry.
#[derive(Debug)]
pub struct ClipFrameBlendCommand {
    pub clip_id: String,
    pub before: bool,
    pub after: bool,
}

impl ClipFrameBlendCommand {
    fn apply(&self, timeline: &mut Timeline, value: bool) -> Result<CommandResult, String> {
        let clip = timeline.find_clip_mut(&self.clip_id).ok_or("Clip not found")?;
        clip.frame_blend_slowmo = value;
        Ok(CommandResult {
            success: true,
            message: "Slow-motion frame blend updated".into(),
            affected_clip_ids: vec![self.clip_id.clone()],
        })
    }
}

impl Command for ClipFrameBlendCommand {
    fn execute(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        self.apply(timeline, self.after)
    }

    fn undo(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        self.apply(timeline, self.before)
    }

    fn description(&self) -> String {
        "Toggle slow-motion frame blend".into()
    }
}

/// Replace a clip's source without changing its timeline placement or edits.
#[derive(Debug)]
pub struct ReplaceClipSourceCommand {
    pub clip_id: String,
    pub asset_id: String,
    pub source_duration_ms: Option<u64>,
    pub source_start_ms: u64,
    pub previous: Option<(String, u64, u64)>,
}

impl Command for ReplaceClipSourceCommand {
    fn execute(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        let (track, clip) = timeline.find_clip(&self.clip_id).ok_or("Clip not found")?;
        if track.locked || clip.is_edit_locked() {
            return Err("Unlock the clip and its track to replace its source".into());
        }
        clip.checked_end_ms()?;
        let trim_end = if let Some(duration) = self.source_duration_ms {
            let speed = clip.constant_speed_for_edit()?;
            let used = Clip::source_delta(clip.duration_ms, speed)?;
            let end = self.source_start_ms.checked_add(used).ok_or("Source range overflow")?;
            duration.checked_sub(end).ok_or("The replacement is too short for the clip's source range")?
        } else {
            0
        };
        let clip = timeline.find_clip_mut(&self.clip_id).ok_or("Clip not found")?;
        self.previous = Some((
            std::mem::replace(&mut clip.asset_id, self.asset_id.clone()),
            std::mem::replace(&mut clip.trim_start_ms, self.source_start_ms),
            std::mem::replace(&mut clip.trim_end_ms, trim_end),
        ));
        Ok(CommandResult {
            success: true,
            message: "Clip source replaced".into(),
            affected_clip_ids: vec![self.clip_id.clone()],
        })
    }

    fn undo(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        let (asset_id, trim_start, trim_end) = self.previous.as_ref().ok_or("Replacement has not executed")?;
        let clip = timeline.find_clip_mut(&self.clip_id).ok_or("Clip not found")?;
        clip.asset_id.clone_from(asset_id);
        clip.trim_start_ms = *trim_start;
        clip.trim_end_ms = *trim_end;
        Ok(CommandResult {
            success: true,
            message: "Clip source restored".into(),
            affected_clip_ids: vec![self.clip_id.clone()],
        })
    }

    fn description(&self) -> String {
        "Replace clip source".into()
    }
}

/// Move the boundary between two touching clips without shifting the track.
#[derive(Debug)]
pub struct RollCutCommand {
    left_id: String,
    right_id: String,
    expected_cut_ms: u64,
    new_cut_ms: u64,
    tracks: Option<(Track, Track)>,
}

impl RollCutCommand {
    pub fn new(left_id: String, right_id: String, expected_cut_ms: u64, new_cut_ms: u64) -> Self {
        Self { left_id, right_id, expected_cut_ms, new_cut_ms, tracks: None }
    }

    fn result(&self, message: &str) -> CommandResult {
        CommandResult {
            success: true,
            message: message.into(),
            affected_clip_ids: vec![self.left_id.clone(), self.right_id.clone()],
        }
    }

}

fn adjusted_source_edge(clip: &Clip, duration_ms: u64, edge_ms: u64) -> Result<u64, String> {
    let speed = clip.constant_speed_for_edit()?;
    let old_source = Clip::source_delta(clip.duration_ms, speed)?;
    clip.trim_start_ms.checked_add(old_source)
        .and_then(|end| end.checked_add(clip.trim_end_ms))
        .ok_or("Source range overflow")?;
    let new_source = Clip::source_delta(duration_ms, speed)?;
    let edge = i128::from(edge_ms) + i128::from(old_source) - i128::from(new_source);
    u64::try_from(edge).map_err(|_| "The edit exceeds the available source footage".into())
}

impl Command for RollCutCommand {
    fn execute(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        if let Some((_, after)) = &self.tracks {
            ClipEditCommand::restore(timeline, after)?;
            return Ok(self.result("Roll cut redone"));
        }

        let (track, left) = timeline.find_clip(&self.left_id).ok_or("Left clip is missing")?;
        let right = track.find_clip(&self.right_id).ok_or("Right clip must be on the same track")?;
        if !matches!(track.track_type, super::track::TrackType::Audio | super::track::TrackType::Video) {
            return Err("Choose two touching video or audio clips".into());
        }
        if track.locked || left.is_edit_locked() || right.is_edit_locked() {
            return Err("Unlock both clips and their track to roll the cut".into());
        }
        if left.checked_end_ms()? != self.expected_cut_ms || right.start_ms != self.expected_cut_ms {
            return Err("The clips no longer share the reviewed cut".into());
        }
        let right_end = right.checked_end_ms()?;
        if self.new_cut_ms <= left.start_ms || self.new_cut_ms >= right_end
            || self.new_cut_ms == self.expected_cut_ms
        {
            return Err("Move the cut inside the two clips".into());
        }
        for clip in timeline.tracks.iter().flat_map(|track| &track.clips) {
            clip.checked_end_ms()?;
        }

        let left_duration = self.new_cut_ms - left.start_ms;
        let right_duration = right_end - self.new_cut_ms;
        let left_tail = adjusted_source_edge(left, left_duration, left.trim_end_ms)?;
        let right_head = adjusted_source_edge(right, right_duration, right.trim_start_ms)?;
        let before = track.clone();
        let mut after = before.clone();
        let left = after.find_clip_mut(&self.left_id).ok_or("Left clip is missing")?;
        left.duration_ms = left_duration;
        left.trim_end_ms = left_tail;
        let right = after.find_clip_mut(&self.right_id).ok_or("Right clip is missing")?;
        right.start_ms = self.new_cut_ms;
        right.duration_ms = right_duration;
        right.trim_start_ms = right_head;
        after.reorder_clips();
        ClipEditCommand::restore(timeline, &after)?;
        self.tracks = Some((before, after));
        Ok(self.result("Cut rolled"))
    }

    fn undo(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        let (before, _) = self.tracks.as_ref().ok_or("Roll cut has not executed")?;
        ClipEditCommand::restore(timeline, before)?;
        Ok(self.result("Roll cut undone"))
    }

    fn description(&self) -> String {
        "Roll cut".into()
    }
}

/// Slide the middle clip between touching neighbors, preserving the outer cuts.
#[derive(Debug)]
pub struct SlideClipCommand {
    left_id: String,
    clip_id: String,
    right_id: String,
    expected_start_ms: u64,
    expected_duration_ms: u64,
    new_start_ms: u64,
    tracks: Option<(Track, Track)>,
}

impl SlideClipCommand {
    pub fn new(
        left_id: String, clip_id: String, right_id: String,
        expected_start_ms: u64, expected_duration_ms: u64, new_start_ms: u64,
    ) -> Self {
        Self { left_id, clip_id, right_id, expected_start_ms, expected_duration_ms, new_start_ms, tracks: None }
    }

    fn result(&self, message: &str) -> CommandResult {
        CommandResult {
            success: true,
            message: message.into(),
            affected_clip_ids: vec![self.clip_id.clone(), self.left_id.clone(), self.right_id.clone()],
        }
    }
}

impl Command for SlideClipCommand {
    fn execute(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        if let Some((_, after)) = &self.tracks {
            ClipEditCommand::restore(timeline, after)?;
            return Ok(self.result("Clip slide redone"));
        }

        let (track, clip) = timeline.find_clip(&self.clip_id).ok_or("Selected clip is missing")?;
        let left = track.find_clip(&self.left_id).ok_or("Previous clip is missing")?;
        let right = track.find_clip(&self.right_id).ok_or("Following clip is missing")?;
        if !matches!(track.track_type, super::track::TrackType::Audio | super::track::TrackType::Video) {
            return Err("Choose three adjoining video or audio clips".into());
        }
        if track.locked || [left, clip, right].iter().any(|clip| clip.is_edit_locked()) {
            return Err("Unlock the three clips and their track to slide".into());
        }
        if clip.start_ms != self.expected_start_ms || clip.duration_ms != self.expected_duration_ms
            || left.checked_end_ms()? != clip.start_ms || clip.checked_end_ms()? != right.start_ms
        {
            return Err("The clips no longer share the reviewed boundaries".into());
        }
        let right_end = right.checked_end_ms()?;
        let new_end = self.new_start_ms.checked_add(clip.duration_ms).ok_or("Clip end overflow")?;
        if self.new_start_ms <= left.start_ms || new_end >= right_end
            || self.new_start_ms == clip.start_ms
        {
            return Err("The slide must leave both neighboring clips with positive duration".into());
        }
        for clip in timeline.tracks.iter().flat_map(|track| &track.clips) {
            clip.checked_end_ms()?;
        }

        let left_duration = self.new_start_ms - left.start_ms;
        let right_duration = right_end - new_end;
        let left_tail = adjusted_source_edge(left, left_duration, left.trim_end_ms)?;
        let right_head = adjusted_source_edge(right, right_duration, right.trim_start_ms)?;
        let before = track.clone();
        let mut after = before.clone();
        let left = after.find_clip_mut(&self.left_id).ok_or("Previous clip is missing")?;
        left.duration_ms = left_duration;
        left.trim_end_ms = left_tail;
        after.find_clip_mut(&self.clip_id).ok_or("Selected clip is missing")?
            .shift_to(self.new_start_ms)?;
        let right = after.find_clip_mut(&self.right_id).ok_or("Following clip is missing")?;
        right.start_ms = new_end;
        right.duration_ms = right_duration;
        right.trim_start_ms = right_head;
        after.reorder_clips();
        ClipEditCommand::restore(timeline, &after)?;
        self.tracks = Some((before, after));
        Ok(self.result("Clip slid"))
    }

    fn undo(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        let (before, _) = self.tracks.as_ref().ok_or("Clip slide has not executed")?;
        ClipEditCommand::restore(timeline, before)?;
        Ok(self.result("Clip slide undone"))
    }

    fn description(&self) -> String {
        "Slide clip".into()
    }
}

#[derive(Debug, Clone)]
pub struct ClipEditCommand {
    clip_id: String,
    operation: ClipEditOperation,
    before: Option<Track>,
    after: Option<Track>,
    affected: Vec<String>,
}

impl ClipEditCommand {
    pub fn new(clip_id: String, operation: ClipEditOperation) -> Self {
        Self {
            clip_id,
            operation,
            before: None,
            after: None,
            affected: Vec::new(),
        }
    }

    fn result(&self, message: &str) -> CommandResult {
        CommandResult {
            success: true,
            message: message.into(),
            affected_clip_ids: self.affected.clone(),
        }
    }

    fn restore(timeline: &mut Timeline, track: &Track) -> Result<(), String> {
        let index = timeline
            .tracks
            .iter()
            .position(|t| t.id == track.id)
            .ok_or("Edited track no longer exists")?;
        timeline.tracks[index] = track.clone();
        timeline.recalculate_duration();
        Ok(())
    }
}

impl Command for ClipEditCommand {
    fn execute(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        if let Some(after) = &self.after {
            Self::restore(timeline, after)?;
            return Ok(self.result("Clip edit redone"));
        }
        let (track_index, clip_index) = timeline
            .tracks
            .iter()
            .enumerate()
            .find_map(|(ti, track)| {
                track
                    .clips
                    .iter()
                    .position(|c| c.id == self.clip_id)
                    .map(|ci| (ti, ci))
            })
            .ok_or_else(|| format!("Clip {} not found", self.clip_id))?;
        let track = &timeline.tracks[track_index];
        let original = &track.clips[clip_index];
        if track.locked || original.is_edit_locked() {
            return Err("Track or clip is locked".into());
        }
        let end = original.checked_end_ms()?;
        let speed = original.constant_speed_for_edit()?;
        let source_duration = Clip::source_delta(original.duration_ms, speed)?;
        original
            .trim_start_ms
            .checked_add(source_duration)
            .and_then(|v| v.checked_add(original.trim_end_ms))
            .ok_or("Source trim overflow")?;
        // Validate every end before recalculation can encounter unchecked legacy data.
        for clip in timeline.tracks.iter().flat_map(|t| &t.clips) {
            clip.checked_end_ms()?;
        }
        let mut candidate = track.clone();
        let mut affected = vec![original.id.clone()];
        match self.operation {
            ClipEditOperation::Slip { source_start_ms, source_duration_ms } => {
                let source_end_ms = source_start_ms.checked_add(source_duration.max(1))
                    .ok_or("Slipped source range overflow")?;
                if source_end_ms > source_duration_ms {
                    return Err("The new source range does not fit inside the media".into());
                }
                let clip = &mut candidate.clips[clip_index];
                clip.trim_start_ms = source_start_ms;
                clip.trim_end_ms = source_duration_ms - source_end_ms;
            }
            ClipEditOperation::Duplicate | ClipEditOperation::RippleDelete => {
                // Insertion/deletion across an overlapping interval needs an
                // explicit overlap policy. Refuse it rather than move half a clip.
                for clip in &track.clips {
                    if clip.id == original.id {
                        continue;
                    }
                    let other_end = clip.checked_end_ms()?;
                    let conflicts = if matches!(self.operation, ClipEditOperation::Duplicate) {
                        clip.start_ms < end && other_end > end
                    } else {
                        clip.start_ms < end && other_end > original.start_ms
                    };
                    if conflicts {
                        return Err("Overlapping clips prevent this track edit".into());
                    }
                }
                for clip in candidate.clips.iter_mut().filter(|c| c.start_ms >= end) {
                    if clip.is_edit_locked() {
                        return Err("A following clip is locked".into());
                    }
                    let new_start = match self.operation {
                        ClipEditOperation::Duplicate => {
                            clip.start_ms.checked_add(original.duration_ms)
                        }
                        _ => clip.start_ms.checked_sub(original.duration_ms),
                    }
                    .ok_or("Clip timestamp overflow")?;
                    clip.shift_to(new_start)?;
                    affected.push(clip.id.clone());
                }
                if matches!(self.operation, ClipEditOperation::Duplicate) {
                    let mut duplicate = original.independent_copy();
                    duplicate.shift_to(end)?;
                    duplicate.transition_in = None;
                    candidate.clips[clip_index].transition_out = None;
                    for neighbor in &mut candidate.clips {
                        if neighbor.id == original.id {
                            continue;
                        }
                        for link in [&mut neighbor.transition_in, &mut neighbor.transition_out]
                            .into_iter()
                            .flatten()
                        {
                            if link.from_clip_id == original.id {
                                if neighbor
                                    .properties
                                    .get("locked")
                                    .and_then(serde_json::Value::as_bool)
                                    == Some(true)
                                {
                                    return Err("A linked neighboring clip is locked".into());
                                }
                                link.from_clip_id = duplicate.id.clone();
                                if let Some(boundary) = &duplicate.transition_out {
                                    if boundary.to_clip_id == link.to_clip_id {
                                        link.id = boundary.id.clone();
                                    }
                                }
                                if !affected.contains(&neighbor.id) {
                                    affected.push(neighbor.id.clone());
                                }
                            }
                        }
                    }
                    affected.insert(0, duplicate.id.clone());
                    candidate.add_clip(duplicate);
                } else {
                    candidate.clips.remove(clip_index);
                    for neighbor in &mut candidate.clips {
                        let touches = [&neighbor.transition_in, &neighbor.transition_out]
                            .into_iter()
                            .flatten()
                            .any(|link| {
                                link.from_clip_id == original.id || link.to_clip_id == original.id
                            });
                        if !touches {
                            continue;
                        }
                        if neighbor.is_edit_locked() {
                            return Err("A linked neighboring clip is locked".into());
                        }
                        for link in [&mut neighbor.transition_in, &mut neighbor.transition_out] {
                            if link.as_ref().is_some_and(|t| {
                                t.from_clip_id == original.id || t.to_clip_id == original.id
                            }) {
                                *link = None;
                            }
                        }
                        if !affected.contains(&neighbor.id) {
                            affected.push(neighbor.id.clone());
                        }
                    }
                }
                candidate.reorder_clips();
            }
            ClipEditOperation::TrimIn { time_ms }
            | ClipEditOperation::TrimOut { time_ms }
            | ClipEditOperation::RippleTrimOut { time_ms } => {
                if time_ms <= original.start_ms || time_ms >= end {
                    return Err("Trim point must be strictly inside the clip".into());
                }
                let ripple = matches!(self.operation, ClipEditOperation::RippleTrimOut { .. });
                if ripple {
                    let removed = end - time_ms;
                    for follower in &mut candidate.clips {
                        if follower.id == original.id { continue; }
                        if follower.start_ms < end && follower.end_ms() > original.start_ms {
                            return Err("Overlapping clips prevent a ripple trim".into());
                        }
                        if follower.start_ms >= end {
                            if follower.is_edit_locked() {
                                return Err("A following clip is locked".into());
                            }
                            follower.shift_to(follower.start_ms - removed)?;
                            affected.push(follower.id.clone());
                        }
                    }
                }
                let clip = &mut candidate.clips[clip_index];
                if matches!(self.operation, ClipEditOperation::TrimIn { .. }) {
                    let removed = time_ms - original.start_ms;
                    clip.trim_start_ms = original
                        .trim_start_ms
                        .checked_add(Clip::source_delta(removed, speed)?)
                        .ok_or("Source trim overflow")?;
                    clip.start_ms = time_ms;
                    clip.duration_ms = end - time_ms;
                    clip.transition_in = None;
                } else {
                    clip.trim_end_ms = original
                        .trim_end_ms
                        .checked_add(Clip::source_delta(end - time_ms, speed)?)
                        .ok_or("Source trim overflow")?;
                    clip.duration_ms = time_ms - original.start_ms;
                    if !ripple {
                        clip.transition_out = None;
                    }
                }
                candidate.reorder_clips();
            }
        }
        let removed_boundary = match self.operation {
            ClipEditOperation::TrimIn { .. } => original.transition_in.as_ref(),
            ClipEditOperation::TrimOut { .. } => original.transition_out.as_ref(),
            _ => None,
        };
        if let Some(boundary) = removed_boundary {
            for neighbor in &mut candidate.clips {
                if neighbor.id == original.id {
                    continue;
                }
                let touches = [&neighbor.transition_in, &neighbor.transition_out]
                    .into_iter()
                    .flatten()
                    .any(|link| {
                        link.from_clip_id == boundary.from_clip_id
                            && link.to_clip_id == boundary.to_clip_id
                    });
                if !touches {
                    continue;
                }
                if neighbor.is_edit_locked() {
                    return Err("A linked neighboring clip is locked".into());
                }
                for link in [&mut neighbor.transition_in, &mut neighbor.transition_out] {
                    if link.as_ref().is_some_and(|t| {
                        t.from_clip_id == boundary.from_clip_id
                            && t.to_clip_id == boundary.to_clip_id
                    }) {
                        *link = None;
                    }
                }
                if !affected.contains(&neighbor.id) {
                    affected.push(neighbor.id.clone());
                }
            }
        }
        self.before = Some(track.clone());
        self.after = Some(candidate.clone());
        self.affected = affected;
        timeline.tracks[track_index] = candidate;
        timeline.recalculate_duration();
        Ok(self.result("Clip edited"))
    }

    fn undo(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
        Self::restore(
            timeline,
            self.before.as_ref().ok_or("Clip edit has not executed")?,
        )?;
        Ok(self.result("Clip edit undone"))
    }

    fn description(&self) -> String {
        format!("{:?}", self.operation)
    }
}
