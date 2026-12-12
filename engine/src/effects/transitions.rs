//! Transition effects between clips
//!
//! Handles blending between the end of one clip and the start of another,
//! including cut, fade, dissolve, wipe, slide, and zoom transitions.
//! All blending operations use rayon for parallel pixel processing.

use rayon::prelude::*;
use serde::{Deserialize, Serialize};

/// Types of transitions between clips
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum TransitionType {
    Cut,
    Fade,
    Dissolve,
    WipeLeft,
    WipeRight,
    WipeUp,
    WipeDown,
    SlideLeft,
    SlideRight,
    ZoomIn,
    ZoomOut,
    Spin,
    CircleWipe,
    DiagonalWipe,
    ClockWipe,
}

impl TransitionType {
    pub fn display_name(&self) -> &str {
        match self {
            TransitionType::Cut => "Cut",
            TransitionType::Fade => "Fade",
            TransitionType::Dissolve => "Dissolve",
            TransitionType::WipeLeft => "Wipe Left",
            TransitionType::WipeRight => "Wipe Right",
            TransitionType::WipeUp => "Wipe Up",
            TransitionType::WipeDown => "Wipe Down",
            TransitionType::SlideLeft => "Slide Left",
            TransitionType::SlideRight => "Slide Right",
            TransitionType::ZoomIn => "Zoom In",
            TransitionType::ZoomOut => "Zoom Out",
            TransitionType::Spin => "Spin",
            TransitionType::CircleWipe => "Circle Wipe",
            TransitionType::DiagonalWipe => "Diagonal Wipe",
            TransitionType::ClockWipe => "Clock Wipe",
        }
    }

    /// Get an icon identifier for UI rendering
    pub fn icon(&self) -> &str {
        match self {
            TransitionType::Cut => "cut",
            TransitionType::Fade => "fade",
            TransitionType::Dissolve => "dissolve",
            TransitionType::WipeLeft => "wipe_left",
            TransitionType::WipeRight => "wipe_right",
            TransitionType::WipeUp => "wipe_up",
            TransitionType::WipeDown => "wipe_down",
            TransitionType::SlideLeft => "slide_left",
            TransitionType::SlideRight => "slide_right",
            TransitionType::ZoomIn => "zoom_in",
            TransitionType::ZoomOut => "zoom_out",
            TransitionType::Spin => "spin",
            TransitionType::CircleWipe => "circle_wipe",
            TransitionType::DiagonalWipe => "diagonal_wipe",
            TransitionType::ClockWipe => "clock_wipe",
        }
    }

    /// Get the default duration for this transition type
    pub fn default_duration_ms(&self) -> u64 {
        match self {
            TransitionType::Cut => 0,
            TransitionType::Fade => 500,
            TransitionType::Dissolve => 700,
            TransitionType::WipeLeft | TransitionType::WipeRight => 500,
            TransitionType::WipeUp | TransitionType::WipeDown => 500,
            TransitionType::SlideLeft | TransitionType::SlideRight => 400,
            TransitionType::ZoomIn | TransitionType::ZoomOut => 600,
            TransitionType::Spin => 500,
            TransitionType::CircleWipe | TransitionType::ClockWipe => 600,
            TransitionType::DiagonalWipe => 500,
        }
    }

    pub fn is_rendered_on_timeline(&self) -> bool {
        matches!(self, Self::Fade | Self::Dissolve | Self::WipeLeft | Self::WipeRight
            | Self::WipeUp | Self::WipeDown | Self::SlideLeft | Self::SlideRight
            | Self::CircleWipe | Self::DiagonalWipe | Self::ClockWipe)
    }

    /// Whether the incoming clip owns pixel `(x, y)` at the given blend
    /// amount, for the spatial-mask transitions. This one predicate drives
    /// both `blend_frames` and the timeline compositor so preview and
    /// export reveal exactly the same region. At amount 0 nothing is
    /// incoming; at amount 1 everything is.
    pub(crate) fn incoming_at(
        self, x: usize, y: usize, width: usize, height: usize, amount: f32,
    ) -> bool {
        let amount = amount.clamp(0.0, 1.0);
        if amount <= 0.0 || width == 0 || height == 0 {
            return false;
        }
        match self {
            Self::CircleWipe => {
                let cx = (width - 1) as f32 / 2.0;
                let cy = (height - 1) as f32 / 2.0;
                let max_dist = (cx * cx + cy * cy).sqrt();
                let dx = x as f32 - cx;
                let dy = y as f32 - cy;
                (dx * dx + dy * dy).sqrt() < amount * (max_dist + 1.0)
            }
            Self::DiagonalWipe => {
                let u = (x as f32 + 0.5) / width as f32;
                let v = (y as f32 + 0.5) / height as f32;
                (u + v) * 0.5 < amount
            }
            Self::ClockWipe => {
                let cx = (width - 1) as f32 / 2.0;
                let cy = (height - 1) as f32 / 2.0;
                let dx = x as f32 - cx;
                let dy = y as f32 - cy;
                // Clockwise sweep starting at twelve o'clock.
                let mut theta = dx.atan2(-dy);
                if theta < 0.0 {
                    theta += std::f32::consts::TAU;
                }
                theta < amount * std::f32::consts::TAU
            }
            _ => false,
        }
    }

    pub(crate) fn wipe_region(self, width: usize, height: usize, amount: f32)
        -> Option<(std::ops::Range<usize>, std::ops::Range<usize>)>
    {
        let amount = amount.clamp(0.0, 1.0);
        let columns = (width as f32 * amount).round() as usize;
        let rows = (height as f32 * amount).round() as usize;
        match self {
            Self::WipeLeft => Some((0..columns, 0..height)),
            Self::WipeRight => Some((width - columns..width, 0..height)),
            Self::WipeUp => Some((0..width, 0..rows)),
            Self::WipeDown => Some((0..width, height - rows..height)),
            _ => None,
        }
    }

    pub fn all_transitions() -> Vec<TransitionType> {
        vec![
            TransitionType::Cut,
            TransitionType::Fade,
            TransitionType::Dissolve,
            TransitionType::WipeLeft,
            TransitionType::WipeRight,
            TransitionType::WipeUp,
            TransitionType::WipeDown,
            TransitionType::SlideLeft,
            TransitionType::SlideRight,
            TransitionType::ZoomIn,
            TransitionType::ZoomOut,
            TransitionType::Spin,
            TransitionType::CircleWipe,
            TransitionType::DiagonalWipe,
            TransitionType::ClockWipe,
        ]
    }

    /// Parse from a string (case-insensitive)
    pub fn from_str_lossy(s: &str) -> Option<Self> {
        match s.to_lowercase().replace(' ', "_").as_str() {
            "cut" => Some(TransitionType::Cut),
            "fade" => Some(TransitionType::Fade),
            "dissolve" => Some(TransitionType::Dissolve),
            "wipeleft" | "wipe_left" => Some(TransitionType::WipeLeft),
            "wiperight" | "wipe_right" => Some(TransitionType::WipeRight),
            "wipeup" | "wipe_up" => Some(TransitionType::WipeUp),
            "wipedown" | "wipe_down" => Some(TransitionType::WipeDown),
            "slideleft" | "slide_left" => Some(TransitionType::SlideLeft),
            "slideright" | "slide_right" => Some(TransitionType::SlideRight),
            "zoomin" | "zoom_in" => Some(TransitionType::ZoomIn),
            "zoomout" | "zoom_out" => Some(TransitionType::ZoomOut),
            "spin" => Some(TransitionType::Spin),
            "circlewipe" | "circle_wipe" | "iris" | "iris_wipe" => Some(TransitionType::CircleWipe),
            "diagonalwipe" | "diagonal_wipe" => Some(TransitionType::DiagonalWipe),
            "clockwipe" | "clock_wipe" | "clock" => Some(TransitionType::ClockWipe),
            _ => None,
        }
    }
}

/// A transition can keep its original timing curve or use an explicit curve.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TransitionEasing {
    #[default]
    Auto,
    Linear,
    EaseIn,
    EaseOut,
    EaseInOut,
}

/// A transition between two clips
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Transition {
    pub id: String,
    pub transition_type: TransitionType,
    pub duration_ms: u64,
    #[serde(default)]
    pub easing: TransitionEasing,
    pub from_clip_id: String,
    pub to_clip_id: String,
}

impl Transition {
    pub fn new(transition_type: TransitionType, duration_ms: u64, from_clip_id: &str, to_clip_id: &str) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            transition_type,
            easing: TransitionEasing::Auto,
            duration_ms: if duration_ms == 0 { transition_type.default_duration_ms() } else { duration_ms },
            from_clip_id: from_clip_id.to_string(),
            to_clip_id: to_clip_id.to_string(),
        }
    }

    /// Create a transition with default duration
    pub fn with_default_duration(transition_type: TransitionType, from_clip_id: &str, to_clip_id: &str) -> Self {
        Self::new(transition_type, 0, from_clip_id, to_clip_id)
    }

    /// Calculate the blend factor for a given progress through the transition
    /// Returns a value between 0.0 (fully from_clip) and 1.0 (fully to_clip)
    pub fn blend_at_progress(&self, progress: f32) -> f32 {
        let p = progress.clamp(0.0, 1.0);
        use crate::timeline::speed_curve::EasingType;
        match self.easing {
            TransitionEasing::Auto => {}
            TransitionEasing::Linear => return p,
            TransitionEasing::EaseIn => return EasingType::EaseIn.apply(p),
            TransitionEasing::EaseOut => return EasingType::EaseOut.apply(p),
            TransitionEasing::EaseInOut => return EasingType::EaseInOut.apply(p),
        }
        match self.transition_type {
            TransitionType::Cut => {
                // Instant cut at 50% progress
                if p >= 0.5 { 1.0 } else { 0.0 }
            }
            TransitionType::Fade => {
                // Linear fade
                p
            }
            TransitionType::Dissolve => {
                // Smooth dissolve with easing
                smooth_step(p)
            }
            TransitionType::WipeLeft => p,
            TransitionType::WipeRight => p,
            TransitionType::WipeUp => p,
            TransitionType::WipeDown => p,
            TransitionType::SlideLeft => p,
            TransitionType::SlideRight => p,
            TransitionType::ZoomIn => smooth_step(p),
            TransitionType::ZoomOut => smooth_step(p),
            TransitionType::Spin => smooth_step(p),
            TransitionType::CircleWipe => p,
            TransitionType::DiagonalWipe => p,
            TransitionType::ClockWipe => p,
        }
    }

    /// Check if this transition is spatial (wipes, slides, zooms)
    /// as opposed to simple alpha-blended (fade, dissolve).
    pub fn is_spatial(&self) -> bool {
        matches!(
            self.transition_type,
            TransitionType::WipeLeft
                | TransitionType::WipeRight
                | TransitionType::WipeUp
                | TransitionType::WipeDown
                | TransitionType::SlideLeft
                | TransitionType::SlideRight
                | TransitionType::ZoomIn
                | TransitionType::ZoomOut
                | TransitionType::CircleWipe
                | TransitionType::DiagonalWipe
                | TransitionType::ClockWipe
        )
    }

    /// Blend two RGBA frames based on the transition using rayon for parallelism.
    ///
    /// `from_frame` and `to_frame` must both be `width * height * 4` bytes.
    /// `progress` ranges from 0.0 (fully from_frame) to 1.0 (fully to_frame).
    /// Returns a new Vec<u8> with the blended frame.
    pub fn blend_frames(
        &self,
        from_frame: &[u8],
        to_frame: &[u8],
        width: u32,
        height: u32,
        progress: f32,
    ) -> Vec<u8> {
        let blend = self.blend_at_progress(progress);
        let total_pixels = (width * height) as usize;

        match self.transition_type {
            TransitionType::Cut | TransitionType::Fade | TransitionType::Dissolve => {
                // Alpha blend — fully parallelizable
                let mut result = vec![0u8; total_pixels * 4];
                result.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
                    let idx = i * 4;
                    pixel[0] = (from_frame[idx] as f32 * (1.0 - blend) + to_frame[idx] as f32 * blend) as u8;
                    pixel[1] = (from_frame[idx + 1] as f32 * (1.0 - blend) + to_frame[idx + 1] as f32 * blend) as u8;
                    pixel[2] = (from_frame[idx + 2] as f32 * (1.0 - blend) + to_frame[idx + 2] as f32 * blend) as u8;
                    pixel[3] = 255;
                });
                result
            }

            TransitionType::WipeLeft | TransitionType::WipeRight
            | TransitionType::WipeUp | TransitionType::WipeDown => {
                if total_pixels == 0 { return Vec::new(); }
                let width = width as usize;
                let (columns, rows) = self.transition_type
                    .wipe_region(width, height as usize, blend).unwrap();
                let mut result = from_frame.to_vec();
                let stride = width * 4;
                for row in rows {
                    let range = row * stride + columns.start * 4..row * stride + columns.end * 4;
                    result[range.clone()].copy_from_slice(&to_frame[range]);
                }
                result
            }

            TransitionType::CircleWipe | TransitionType::DiagonalWipe
            | TransitionType::ClockWipe => {
                if total_pixels == 0 { return Vec::new(); }
                let mut result = vec![0u8; total_pixels * 4];
                result.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
                    let x = (i as u32 % width) as usize;
                    let y = (i as u32 / width) as usize;
                    let source = if self.transition_type.incoming_at(
                        x, y, width as usize, height as usize, blend,
                    ) {
                        to_frame
                    } else {
                        from_frame
                    };
                    let idx = i * 4;
                    pixel.copy_from_slice(&source[idx..idx + 4]);
                });
                result
            }

            TransitionType::SlideLeft => {
                let offset_x = (blend * width as f32) as i32;
                let mut result = vec![0u8; total_pixels * 4];
                result.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
                    let x = i as i32 % width as i32;
                    let y = i as i32 / width as i32;
                    // From frame slides left, to frame comes from the right
                    let from_x = x + offset_x;
                    let to_x = x - (width as i32 - offset_x);
                    let idx = i * 4;

                    if from_x >= 0 && from_x < width as i32 {
                        let src_idx = (y * width as i32 + from_x) as usize * 4;
                        pixel.copy_from_slice(&from_frame[src_idx..src_idx + 4]);
                    } else if to_x >= 0 && to_x < width as i32 {
                        let src_idx = (y * width as i32 + to_x) as usize * 4;
                        pixel.copy_from_slice(&to_frame[src_idx..src_idx + 4]);
                    } else {
                        pixel[0] = 0; pixel[1] = 0; pixel[2] = 0; pixel[3] = 255;
                    }
                });
                result
            }

            TransitionType::SlideRight => {
                let offset_x = (blend * width as f32) as i32;
                let mut result = vec![0u8; total_pixels * 4];
                result.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
                    let x = i as i32 % width as i32;
                    let y = i as i32 / width as i32;
                    let from_x = x - offset_x;
                    let to_x = x + (width as i32 - offset_x);

                    if from_x >= 0 && from_x < width as i32 {
                        let src_idx = (y * width as i32 + from_x) as usize * 4;
                        pixel.copy_from_slice(&from_frame[src_idx..src_idx + 4]);
                    } else if to_x >= 0 && to_x < width as i32 {
                        let src_idx = (y * width as i32 + to_x) as usize * 4;
                        pixel.copy_from_slice(&to_frame[src_idx..src_idx + 4]);
                    } else {
                        pixel[0] = 0; pixel[1] = 0; pixel[2] = 0; pixel[3] = 255;
                    }
                });
                result
            }

            TransitionType::ZoomIn => {
                // From clip shrinks (zoom out), to clip zooms in from center
                let scale = blend;
                let mut result = vec![0u8; total_pixels * 4];
                result.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
                    let x = i as u32 % width;
                    let y = i as u32 / width;
                    let cx = width as f32 / 2.0;
                    let cy = height as f32 / 2.0;

                    // Sample from the 'to' frame at a zoomed position
                    let sample_x = cx + (x as f32 - cx) / scale.max(0.01);
                    let sample_y = cy + (y as f32 - cy) / scale.max(0.01);

                    let idx = i * 4;
                    if sample_x >= 0.0 && sample_x < width as f32 && sample_y >= 0.0 && sample_y < height as f32 {
                        let src_idx = (sample_y as usize * width as usize + sample_x as usize) * 4;
                        let alpha_to = blend;
                        let alpha_from = 1.0 - blend;
                        pixel[0] = (from_frame[idx] as f32 * alpha_from + to_frame[src_idx] as f32 * alpha_to) as u8;
                        pixel[1] = (from_frame[idx + 1] as f32 * alpha_from + to_frame[src_idx + 1] as f32 * alpha_to) as u8;
                        pixel[2] = (from_frame[idx + 2] as f32 * alpha_from + to_frame[src_idx + 2] as f32 * alpha_to) as u8;
                        pixel[3] = 255;
                    } else {
                        // Outside zoom area: show from_frame with fading
                        let alpha = 1.0 - blend;
                        pixel[0] = (from_frame[idx] as f32 * alpha) as u8;
                        pixel[1] = (from_frame[idx + 1] as f32 * alpha) as u8;
                        pixel[2] = (from_frame[idx + 2] as f32 * alpha) as u8;
                        pixel[3] = 255;
                    }
                });
                result
            }

            TransitionType::ZoomOut => {
                // To clip starts zoomed in and shrinks to normal
                let scale = 1.0 - blend;
                let mut result = vec![0u8; total_pixels * 4];
                result.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
                    let x = i as u32 % width;
                    let y = i as u32 / width;
                    let cx = width as f32 / 2.0;
                    let cy = height as f32 / 2.0;

                    let sample_x = cx + (x as f32 - cx) / scale.max(0.01);
                    let sample_y = cy + (y as f32 - cy) / scale.max(0.01);

                    let idx = i * 4;
                    if sample_x >= 0.0 && sample_x < width as f32 && sample_y >= 0.0 && sample_y < height as f32 {
                        let src_idx = (sample_y as usize * width as usize + sample_x as usize) * 4;
                        let alpha_from = 1.0 - blend;
                        let alpha_to = blend;
                        pixel[0] = (from_frame[src_idx] as f32 * alpha_from + to_frame[idx] as f32 * alpha_to) as u8;
                        pixel[1] = (from_frame[src_idx + 1] as f32 * alpha_from + to_frame[idx + 1] as f32 * alpha_to) as u8;
                        pixel[2] = (from_frame[src_idx + 2] as f32 * alpha_from + to_frame[idx + 2] as f32 * alpha_to) as u8;
                        pixel[3] = 255;
                    } else {
                        let alpha = blend;
                        pixel[0] = (to_frame[idx] as f32 * alpha) as u8;
                        pixel[1] = (to_frame[idx + 1] as f32 * alpha) as u8;
                        pixel[2] = (to_frame[idx + 2] as f32 * alpha) as u8;
                        pixel[3] = 255;
                    }
                });
                result
            }

            TransitionType::Spin => {
                // Simple rotational blend — cross-dissolve with smooth easing
                // Full spatial spin requires 3D transforms (future GPU phase)
                let mut result = vec![0u8; total_pixels * 4];
                result.par_chunks_exact_mut(4).enumerate().for_each(|(i, pixel)| {
                    let idx = i * 4;
                    pixel[0] = (from_frame[idx] as f32 * (1.0 - blend) + to_frame[idx] as f32 * blend) as u8;
                    pixel[1] = (from_frame[idx + 1] as f32 * (1.0 - blend) + to_frame[idx + 1] as f32 * blend) as u8;
                    pixel[2] = (from_frame[idx + 2] as f32 * (1.0 - blend) + to_frame[idx + 2] as f32 * blend) as u8;
                    pixel[3] = 255;
                });
                result
            }
        }
    }
}

/// Smooth step interpolation (ease in-out)
fn smooth_step(t: f32) -> f32 {
    t * t * (3.0 - 2.0 * t)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_solid_frame(w: u32, h: u32, r: u8, g: u8, b: u8) -> Vec<u8> {
        let mut data = Vec::with_capacity((w * h * 4) as usize);
        for _ in 0..(w * h) {
            data.push(r);
            data.push(g);
            data.push(b);
            data.push(255);
        }
        data
    }

    #[test]
    fn test_cross_dissolve_at_50_percent() {
        let from = make_solid_frame(100, 100, 200, 0, 0);
        let to = make_solid_frame(100, 100, 0, 0, 200);
        let transition = Transition::new(TransitionType::Dissolve, 500, "a", "b");
        let result = transition.blend_frames(&from, &to, 100, 100, 0.5);

        // At 50% with smooth step: blend = smooth_step(0.5) = 0.5
        // R ≈ 100, B ≈ 100
        let pixel = &result[0..4];
        assert!(pixel[0] > 50 && pixel[0] < 200, "R should be blended: got {}", pixel[0]);
        assert!(pixel[2] > 50 && pixel[2] < 200, "B should be blended: got {}", pixel[2]);
    }

    #[test]
    fn test_cut_transition() {
        let from = make_solid_frame(10, 10, 255, 0, 0);
        let to = make_solid_frame(10, 10, 0, 255, 0);
        let transition = Transition::new(TransitionType::Cut, 0, "a", "b");

        // Below 50%: should be from_frame
        let result_before = transition.blend_frames(&from, &to, 10, 10, 0.4);
        assert_eq!(result_before[0], 255, "Before cut: should show from frame R");
        assert_eq!(result_before[1], 0, "Before cut: should show from frame G");

        // Above 50%: should be to_frame
        let result_after = transition.blend_frames(&from, &to, 10, 10, 0.6);
        assert_eq!(result_after[0], 0, "After cut: should show to frame R");
        assert_eq!(result_after[1], 255, "After cut: should show to frame G");
    }

    #[test]
    fn test_wipe_left() {
        let from = make_solid_frame(100, 100, 255, 0, 0);
        let to = make_solid_frame(100, 100, 0, 255, 0);
        let transition = Transition::new(TransitionType::WipeLeft, 500, "a", "b");

        let result = transition.blend_frames(&from, &to, 100, 100, 0.5);
        // At 50%, left half should be 'to' (green), right half 'from' (red)
        let left_pixel = &result[0..4]; // x=0
        let right_pixel = &result[(99 * 4)..(99 * 4 + 4)]; // x=99

        assert_eq!(left_pixel[1], 255, "Left side should be to_frame (green)");
        assert_eq!(right_pixel[0], 255, "Right side should be from_frame (red)");
    }

    #[test]
    fn test_all_transitions_have_names() {
        for t in TransitionType::all_transitions() {
            assert!(!t.display_name().is_empty());
            assert!(!t.icon().is_empty());
        }
    }

    #[test]
    fn test_default_duration_ms() {
        assert_eq!(TransitionType::Cut.default_duration_ms(), 0);
        assert!(TransitionType::Fade.default_duration_ms() > 0);
        assert!(TransitionType::Dissolve.default_duration_ms() > 0);
    }

    fn pixel_at(frame: &[u8], width: u32, x: u32, y: u32) -> &[u8] {
        let idx = ((y * width + x) * 4) as usize;
        &frame[idx..idx + 4]
    }

    #[test]
    fn test_spatial_mask_wipes_midpoint_and_endpoints() {
        let from = make_solid_frame(100, 100, 255, 0, 0);
        let to = make_solid_frame(100, 100, 0, 255, 0);
        // (type, revealed-at-midpoint, still-outgoing-at-midpoint)
        let cases = [
            (TransitionType::CircleWipe, (50, 50), (0, 0)),
            (TransitionType::DiagonalWipe, (0, 0), (99, 99)),
        ];
        for (kind, revealed, covered) in cases {
            let transition = Transition::new(kind, 500, "a", "b");
            assert!(kind.is_rendered_on_timeline(), "{kind:?} must render on the timeline");
            assert!(Transition::new(kind, 500, "a", "b").is_spatial(), "{kind:?} must be spatial");
            assert_eq!(transition.blend_frames(&from, &to, 100, 100, 0.0), from,
                "{kind:?} at progress 0 must be pure outgoing");
            assert_eq!(transition.blend_frames(&from, &to, 100, 100, 1.0), to,
                "{kind:?} at progress 1 must be pure incoming");
            let mid = transition.blend_frames(&from, &to, 100, 100, 0.5);
            assert_eq!(pixel_at(&mid, 100, revealed.0, revealed.1), &[0, 255, 0, 255],
                "{kind:?} midpoint revealed region");
            assert_eq!(pixel_at(&mid, 100, covered.0, covered.1), &[255, 0, 0, 255],
                "{kind:?} midpoint covered region");
        }
    }

    #[test]
    fn test_clock_wipe_sweeps_clockwise_from_twelve() {
        let from = make_solid_frame(11, 11, 255, 0, 0);
        let to = make_solid_frame(11, 11, 0, 255, 0);
        let transition = Transition::new(TransitionType::ClockWipe, 500, "a", "b");
        assert_eq!(transition.blend_frames(&from, &to, 11, 11, 0.0), from);
        assert_eq!(transition.blend_frames(&from, &to, 11, 11, 1.0), to);
        let mid = transition.blend_frames(&from, &to, 11, 11, 0.5);
        // Half the sweep covers the top and right; bottom and left remain.
        assert_eq!(pixel_at(&mid, 11, 5, 0), &[0, 255, 0, 255], "top revealed");
        assert_eq!(pixel_at(&mid, 11, 10, 5), &[0, 255, 0, 255], "right revealed");
        assert_eq!(pixel_at(&mid, 11, 5, 10), &[255, 0, 0, 255], "bottom covered");
        assert_eq!(pixel_at(&mid, 11, 0, 5), &[255, 0, 0, 255], "left covered");
    }

    #[test]
    fn test_new_transition_names_aliases_and_serde() {
        assert_eq!(TransitionType::all_transitions().len(), 15);
        for (kind, name, icon) in [
            (TransitionType::CircleWipe, "Circle Wipe", "circle_wipe"),
            (TransitionType::DiagonalWipe, "Diagonal Wipe", "diagonal_wipe"),
            (TransitionType::ClockWipe, "Clock Wipe", "clock_wipe"),
        ] {
            assert_eq!(kind.display_name(), name);
            assert_eq!(kind.icon(), icon);
            assert!(kind.default_duration_ms() > 0);
            assert_eq!(serde_json::to_string(&kind).unwrap(), format!("\"{icon}\""));
            let decoded: TransitionType =
                serde_json::from_str(&format!("\"{icon}\"")).unwrap();
            assert_eq!(decoded, kind);
        }
        assert_eq!(TransitionType::from_str_lossy("Circle Wipe"), Some(TransitionType::CircleWipe));
        assert_eq!(TransitionType::from_str_lossy("iris"), Some(TransitionType::CircleWipe));
        assert_eq!(TransitionType::from_str_lossy("diagonal_wipe"), Some(TransitionType::DiagonalWipe));
        assert_eq!(TransitionType::from_str_lossy("clock"), Some(TransitionType::ClockWipe));
        assert_eq!(TransitionType::from_str_lossy("clockwipe"), Some(TransitionType::ClockWipe));
    }

    #[test]
    fn test_from_str_lossy() {
        assert_eq!(TransitionType::from_str_lossy("fade"), Some(TransitionType::Fade));
        assert_eq!(TransitionType::from_str_lossy("Dissolve"), Some(TransitionType::Dissolve));
        assert_eq!(TransitionType::from_str_lossy("wipe_left"), Some(TransitionType::WipeLeft));
        assert_eq!(TransitionType::from_str_lossy("unknown"), None);
    }
}
