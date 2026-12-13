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
    SpinReverse,
    SplitClose,
    SplitOpen,
    Mosaic,
    DipWhite,
    DipBlack,
    CoverDown,
    CoverUp,
    CoverRight,
    CoverLeft,
    SlideDown,
    SlideUp,
    CircleWipe,
    DiagonalWipe,
    ClockWipe,
    BarnDoors,
    Letterbox,
    Diamond,
    Blinds,
    Checkerboard,
    CrossIris,
    /// Unknown/newer transition types deserialize as `Cut` (instant switch
    /// at the midpoint) so a project saved by a newer engine still opens
    /// instead of failing the whole load on one unrecognised variant.
    /// Must stay the last variant for serde's `other` fallback.
    #[serde(other)]
    Cut,
}

impl TransitionType {
    pub fn display_name(&self) -> &str {
        match self {
            TransitionType::BarnDoors => "Barn Doors",
            TransitionType::Letterbox => "Letterbox",
            TransitionType::Diamond => "Diamond",
            TransitionType::Blinds => "Blinds",
            TransitionType::Checkerboard => "Checkerboard",
            TransitionType::CrossIris => "Cross Iris",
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
            TransitionType::SpinReverse => "Spin Reverse",
            TransitionType::SplitClose => "Split Close",
            TransitionType::SplitOpen => "Split Open",
            TransitionType::Mosaic => "Mosaic",
            TransitionType::DipWhite => "Dip White",
            TransitionType::DipBlack => "Dip Black",
            TransitionType::CoverDown => "Cover Down",
            TransitionType::CoverUp => "Cover Up",
            TransitionType::CoverRight => "Cover Right",
            TransitionType::CoverLeft => "Cover Left",
            TransitionType::SlideDown => "Slide Down",
            TransitionType::SlideUp => "Slide Up",
            TransitionType::CircleWipe => "Circle Wipe",
            TransitionType::DiagonalWipe => "Diagonal Wipe",
            TransitionType::ClockWipe => "Clock Wipe",
        }
    }

    /// Get an icon identifier for UI rendering
    pub fn icon(&self) -> &str {
        match self {
            TransitionType::BarnDoors => "barn_doors",
            TransitionType::Letterbox => "letterbox",
            TransitionType::Diamond => "diamond",
            TransitionType::Blinds => "blinds",
            TransitionType::Checkerboard => "checkerboard",
            TransitionType::CrossIris => "cross_iris",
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
            TransitionType::SpinReverse => "spin_reverse",
            TransitionType::SplitClose => "split_close",
            TransitionType::SplitOpen => "split_open",
            TransitionType::Mosaic => "mosaic",
            TransitionType::DipWhite => "dip_white",
            TransitionType::DipBlack => "dip_black",
            TransitionType::CoverDown => "cover_down",
            TransitionType::CoverUp => "cover_up",
            TransitionType::CoverRight => "cover_right",
            TransitionType::CoverLeft => "cover_left",
            TransitionType::SlideDown => "slide_down",
            TransitionType::SlideUp => "slide_up",
            TransitionType::CircleWipe => "circle_wipe",
            TransitionType::DiagonalWipe => "diagonal_wipe",
            TransitionType::ClockWipe => "clock_wipe",
        }
    }

    /// Get the default duration for this transition type
    pub fn default_duration_ms(&self) -> u64 {
        match self {
            TransitionType::BarnDoors
            | TransitionType::Letterbox
            | TransitionType::Diamond
            | TransitionType::Blinds
            | TransitionType::Checkerboard
            | TransitionType::CrossIris => 600,
            TransitionType::Cut => 0,
            TransitionType::Fade => 500,
            TransitionType::Dissolve => 700,
            TransitionType::WipeLeft | TransitionType::WipeRight => 500,
            TransitionType::WipeUp | TransitionType::WipeDown => 500,
            TransitionType::SlideLeft | TransitionType::SlideRight => 400,
            TransitionType::ZoomIn | TransitionType::ZoomOut => 600,
            TransitionType::Spin => 500,
            TransitionType::SpinReverse => 600,
            TransitionType::SplitClose => 600,
            TransitionType::SplitOpen => 600,
            TransitionType::Mosaic => 600,
            TransitionType::DipWhite => 600,
            TransitionType::DipBlack => 600,
            TransitionType::CoverDown => 600,
            TransitionType::CoverUp => 600,
            TransitionType::CoverRight => 600,
            TransitionType::CoverLeft => 600,
            TransitionType::SlideDown => 600,
            TransitionType::SlideUp => 600,
            TransitionType::CircleWipe | TransitionType::ClockWipe => 600,
            TransitionType::DiagonalWipe => 500,
        }
    }

    pub fn is_rendered_on_timeline(&self) -> bool {
        *self != Self::Cut
    }

    pub fn uses_frame_transform(self) -> bool {
        matches!(
            self,
            Self::Spin
                | Self::ZoomIn
                | Self::ZoomOut
                | TransitionType::SlideUp
                | TransitionType::SlideDown
                | TransitionType::CoverLeft
                | TransitionType::CoverRight
                | TransitionType::CoverUp
                | TransitionType::CoverDown
                | TransitionType::DipBlack
                | TransitionType::DipWhite
                | TransitionType::Mosaic
                | TransitionType::SplitOpen
                | TransitionType::SplitClose
                | TransitionType::SpinReverse
        )
    }

    /// Whether the incoming clip owns pixel `(x, y)` at the given blend
    /// amount, for the spatial-mask transitions. This one predicate drives
    /// both `blend_frames` and the timeline compositor so preview and
    /// export reveal exactly the same region. At amount 0 nothing is
    /// incoming; at amount 1 everything is.
    pub(crate) fn incoming_at(
        self,
        x: usize,
        y: usize,
        width: usize,
        height: usize,
        amount: f32,
    ) -> bool {
        let amount = amount.clamp(0.0, 1.0);
        if amount <= 0.0 || width == 0 || height == 0 {
            return false;
        }
        match self {
            Self::BarnDoors
            | Self::Letterbox
            | Self::Diamond
            | Self::Blinds
            | Self::Checkerboard
            | Self::CrossIris => {
                let u = (x as f32 + 0.5) / width as f32;
                let v = (y as f32 + 0.5) / height as f32;
                let dx = (2.0 * u - 1.0).abs();
                let dy = (2.0 * v - 1.0).abs();
                let threshold = match self {
                    Self::BarnDoors => dx,
                    Self::Letterbox => dy,
                    Self::Diamond => (dx + dy) * 0.5,
                    Self::Blinds => (v * 8.0).fract(),
                    Self::Checkerboard => {
                        let parity = ((x * 10 / width + y * 6 / height) % 2) as f32;
                        (parity + (u * 10.0).fract()) * 0.5
                    }
                    Self::CrossIris => dx.min(dy),
                    _ => unreachable!(),
                };
                threshold < amount
            }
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

    pub(crate) fn wipe_region(
        self,
        width: usize,
        height: usize,
        amount: f32,
    ) -> Option<(std::ops::Range<usize>, std::ops::Range<usize>)> {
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
            TransitionType::SpinReverse,
            TransitionType::SplitClose,
            TransitionType::SplitOpen,
            TransitionType::Mosaic,
            TransitionType::DipWhite,
            TransitionType::DipBlack,
            TransitionType::CoverDown,
            TransitionType::CoverUp,
            TransitionType::CoverRight,
            TransitionType::CoverLeft,
            TransitionType::SlideDown,
            TransitionType::SlideUp,
            TransitionType::CircleWipe,
            TransitionType::DiagonalWipe,
            TransitionType::ClockWipe,
            TransitionType::BarnDoors,
            TransitionType::Letterbox,
            TransitionType::Diamond,
            TransitionType::Blinds,
            TransitionType::Checkerboard,
            TransitionType::CrossIris,
        ]
    }

    /// Parse from a string (case-insensitive)
    pub fn from_str_lossy(s: &str) -> Option<Self> {
        match s.to_lowercase().replace(' ', "_").as_str() {
            "barn_doors" | "barndoors" => Some(TransitionType::BarnDoors),
            "letterbox" => Some(TransitionType::Letterbox),
            "diamond" => Some(TransitionType::Diamond),
            "blinds" => Some(TransitionType::Blinds),
            "checkerboard" => Some(TransitionType::Checkerboard),
            "cross_iris" | "crossiris" => Some(TransitionType::CrossIris),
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
            "spin_reverse" | "spinreverse" => Some(TransitionType::SpinReverse),
            "split_close" | "splitclose" => Some(TransitionType::SplitClose),
            "split_open" | "splitopen" => Some(TransitionType::SplitOpen),
            "mosaic" => Some(TransitionType::Mosaic),
            "dip_white" | "dipwhite" => Some(TransitionType::DipWhite),
            "dip_black" | "dipblack" => Some(TransitionType::DipBlack),
            "cover_down" | "coverdown" => Some(TransitionType::CoverDown),
            "cover_up" | "coverup" => Some(TransitionType::CoverUp),
            "cover_right" | "coverright" => Some(TransitionType::CoverRight),
            "cover_left" | "coverleft" => Some(TransitionType::CoverLeft),
            "slide_down" | "slidedown" => Some(TransitionType::SlideDown),
            "slide_up" | "slideup" => Some(TransitionType::SlideUp),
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
    pub fn new(
        transition_type: TransitionType,
        duration_ms: u64,
        from_clip_id: &str,
        to_clip_id: &str,
    ) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            transition_type,
            easing: TransitionEasing::Auto,
            duration_ms: if duration_ms == 0 {
                transition_type.default_duration_ms()
            } else {
                duration_ms
            },
            from_clip_id: from_clip_id.to_string(),
            to_clip_id: to_clip_id.to_string(),
        }
    }

    /// Create a transition with default duration
    pub fn with_default_duration(
        transition_type: TransitionType,
        from_clip_id: &str,
        to_clip_id: &str,
    ) -> Self {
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
                if p >= 0.5 {
                    1.0
                } else {
                    0.0
                }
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
            TransitionType::SlideUp
            | TransitionType::SlideDown
            | TransitionType::CoverLeft
            | TransitionType::CoverRight
            | TransitionType::CoverUp
            | TransitionType::CoverDown
            | TransitionType::DipBlack
            | TransitionType::DipWhite
            | TransitionType::Mosaic
            | TransitionType::SplitOpen
            | TransitionType::SplitClose
            | TransitionType::SpinReverse
            | TransitionType::Spin => smooth_step(p),
            TransitionType::CircleWipe => p,
            TransitionType::DiagonalWipe => p,
            TransitionType::ClockWipe
            | TransitionType::BarnDoors
            | TransitionType::Letterbox
            | TransitionType::Diamond
            | TransitionType::Blinds
            | TransitionType::Checkerboard
            | TransitionType::CrossIris => p,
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
                | TransitionType::Spin
                | TransitionType::SlideUp
                | TransitionType::SlideDown
                | TransitionType::CoverLeft
                | TransitionType::CoverRight
                | TransitionType::CoverUp
                | TransitionType::CoverDown
                | TransitionType::Mosaic
                | TransitionType::SplitOpen
                | TransitionType::SplitClose
                | TransitionType::SpinReverse
                | TransitionType::CircleWipe
                | TransitionType::DiagonalWipe
                | TransitionType::ClockWipe
                | TransitionType::BarnDoors
                | TransitionType::Letterbox
                | TransitionType::Diamond
                | TransitionType::Blinds
                | TransitionType::Checkerboard
                | TransitionType::CrossIris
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
                result
                    .par_chunks_exact_mut(4)
                    .enumerate()
                    .for_each(|(i, pixel)| {
                        let idx = i * 4;
                        pixel[0] = (from_frame[idx] as f32 * (1.0 - blend)
                            + to_frame[idx] as f32 * blend)
                            as u8;
                        pixel[1] = (from_frame[idx + 1] as f32 * (1.0 - blend)
                            + to_frame[idx + 1] as f32 * blend)
                            as u8;
                        pixel[2] = (from_frame[idx + 2] as f32 * (1.0 - blend)
                            + to_frame[idx + 2] as f32 * blend)
                            as u8;
                        pixel[3] = 255;
                    });
                result
            }

            TransitionType::WipeLeft
            | TransitionType::WipeRight
            | TransitionType::WipeUp
            | TransitionType::WipeDown => {
                if total_pixels == 0 {
                    return Vec::new();
                }
                let width = width as usize;
                let (columns, rows) = self
                    .transition_type
                    .wipe_region(width, height as usize, blend)
                    .unwrap();
                let mut result = from_frame.to_vec();
                let stride = width * 4;
                for row in rows {
                    let range = row * stride + columns.start * 4..row * stride + columns.end * 4;
                    result[range.clone()].copy_from_slice(&to_frame[range]);
                }
                result
            }

            TransitionType::CircleWipe
            | TransitionType::DiagonalWipe
            | TransitionType::ClockWipe
            | TransitionType::BarnDoors
            | TransitionType::Letterbox
            | TransitionType::Diamond
            | TransitionType::Blinds
            | TransitionType::Checkerboard
            | TransitionType::CrossIris => {
                if total_pixels == 0 {
                    return Vec::new();
                }
                let mut result = vec![0u8; total_pixels * 4];
                result
                    .par_chunks_exact_mut(4)
                    .enumerate()
                    .for_each(|(i, pixel)| {
                        let x = (i as u32 % width) as usize;
                        let y = (i as u32 / width) as usize;
                        let source = if self.transition_type.incoming_at(
                            x,
                            y,
                            width as usize,
                            height as usize,
                            blend,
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
                result
                    .par_chunks_exact_mut(4)
                    .enumerate()
                    .for_each(|(i, pixel)| {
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
                            pixel[0] = 0;
                            pixel[1] = 0;
                            pixel[2] = 0;
                            pixel[3] = 255;
                        }
                    });
                result
            }

            TransitionType::SlideRight => {
                let offset_x = (blend * width as f32) as i32;
                let mut result = vec![0u8; total_pixels * 4];
                result
                    .par_chunks_exact_mut(4)
                    .enumerate()
                    .for_each(|(i, pixel)| {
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
                            pixel[0] = 0;
                            pixel[1] = 0;
                            pixel[2] = 0;
                            pixel[3] = 255;
                        }
                    });
                result
            }

            kind => {
                use TransitionType::*;
                debug_assert!(kind.uses_frame_transform());
                if blend <= 0.0 {
                    return from_frame.to_vec();
                }
                if blend >= 1.0 {
                    return to_frame.to_vec();
                }
                let (w, h) = (width as i32, height as i32);
                let dx = (blend * w as f32).round() as i32;
                let dy = (blend * h as f32).round() as i32;
                let pulse = 1.0 - (2.0 * blend - 1.0).abs();
                let block = 1 + (pulse * w.min(h) as f32 / 24.0) as i32;
                let angle = match kind {
                    Spin => pulse * 0.45,
                    SpinReverse => -pulse * 0.45,
                    _ => 0.0,
                };
                let (sin, cos) = angle.sin_cos();
                let scale = cos.abs() + sin.abs() * w.max(h) as f32 / w.min(h).max(1) as f32;
                let mut out = vec![0; total_pixels * 4];
                out.par_chunks_exact_mut(4)
                    .enumerate()
                    .for_each(|(i, pixel)| {
                        let (x, y) = (i as i32 % w, i as i32 / w);
                        let sample = |data: &[u8], sx: i32, sy: i32| -> [u8; 4] {
                            let j = ((sy.clamp(0, h - 1) * w + sx.clamp(0, w - 1)) * 4) as usize;
                            data[j..j + 4].try_into().unwrap()
                        };
                        let a = |u, v| sample(from_frame, u, v);
                        let b = |u, v| sample(to_frame, u, v);
                        let mix = |l: [u8; 4], r: [u8; 4], t: f32| -> [u8; 4] {
                            std::array::from_fn(|c| {
                                (l[c] as f32 * (1.0 - t) + r[c] as f32 * t).round() as u8
                            })
                        };
                        let value = match kind {
                            SlideUp => {
                                if y + dy < h {
                                    a(x, y + dy)
                                } else {
                                    b(x, y + dy - h)
                                }
                            }
                            SlideDown => {
                                if y >= dy {
                                    a(x, y - dy)
                                } else {
                                    b(x, y - dy + h)
                                }
                            }
                            CoverLeft => {
                                if x + dx < w {
                                    a(x, y)
                                } else {
                                    b(x + dx - w, y)
                                }
                            }
                            CoverRight => {
                                if x >= dx {
                                    a(x, y)
                                } else {
                                    b(x - dx + w, y)
                                }
                            }
                            CoverUp => {
                                if y + dy < h {
                                    a(x, y)
                                } else {
                                    b(x, y + dy - h)
                                }
                            }
                            CoverDown => {
                                if y >= dy {
                                    a(x, y)
                                } else {
                                    b(x, y - dy + h)
                                }
                            }
                            SplitOpen | SplitClose => {
                                let open = kind == SplitOpen;
                                let offset = if open { dx } else { w - dx };
                                let sx = if x < w / 2 {
                                    x + offset / 2
                                } else {
                                    x - (offset + 1) / 2
                                };
                                let outer = if x < w / 2 { sx < w / 2 } else { sx >= w / 2 };
                                match (open, outer) {
                                    (true, true) => a(sx, y),
                                    (true, false) => b(x, y),
                                    (false, true) => b(sx, y),
                                    (false, false) => a(x, y),
                                }
                            }
                            DipBlack | DipWhite => {
                                let fill = if kind == DipBlack {
                                    [0, 0, 0, 255]
                                } else {
                                    [255; 4]
                                };
                                mix(if blend < 0.5 { a(x, y) } else { b(x, y) }, fill, pulse)
                            }
                            Mosaic => {
                                let (u, v) =
                                    (x / block * block + block / 2, y / block * block + block / 2);
                                mix(a(u, v), b(u, v), blend)
                            }
                            _ => {
                                let coord = |z: f32| {
                                    let (cx, cy) = ((w - 1) as f32 * 0.5, (h - 1) as f32 * 0.5);
                                    let (u, v) = (x as f32 - cx, y as f32 - cy);
                                    (
                                        (cx + (u * cos + v * sin) / z).round() as i32,
                                        (cy + (v * cos - u * sin) / z).round() as i32,
                                    )
                                };
                                let (u, v) =
                                    coord(if kind == ZoomIn { 1.0 + blend } else { scale });
                                let (r, s) =
                                    coord(if kind == ZoomOut { 2.0 - blend } else { scale });
                                mix(a(u, v), b(r, s), blend)
                            }
                        };
                        pixel.copy_from_slice(&value);
                    });
                out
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
        assert!(
            pixel[0] > 50 && pixel[0] < 200,
            "R should be blended: got {}",
            pixel[0]
        );
        assert!(
            pixel[2] > 50 && pixel[2] < 200,
            "B should be blended: got {}",
            pixel[2]
        );
    }

    #[test]
    fn test_cut_transition() {
        let from = make_solid_frame(10, 10, 255, 0, 0);
        let to = make_solid_frame(10, 10, 0, 255, 0);
        let transition = Transition::new(TransitionType::Cut, 0, "a", "b");

        // Below 50%: should be from_frame
        let result_before = transition.blend_frames(&from, &to, 10, 10, 0.4);
        assert_eq!(
            result_before[0], 255,
            "Before cut: should show from frame R"
        );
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
            (TransitionType::BarnDoors, (50, 0), (0, 50)),
            (TransitionType::Letterbox, (0, 50), (50, 0)),
            (TransitionType::Diamond, (50, 50), (0, 0)),
            (TransitionType::Blinds, (0, 1), (0, 9)),
            (TransitionType::Checkerboard, (0, 0), (10, 0)),
            (TransitionType::CrossIris, (50, 0), (0, 0)),
            (TransitionType::CircleWipe, (50, 50), (0, 0)),
            (TransitionType::DiagonalWipe, (0, 0), (99, 99)),
        ];
        for (kind, revealed, covered) in cases {
            let transition = Transition::new(kind, 500, "a", "b");
            assert!(
                kind.is_rendered_on_timeline(),
                "{kind:?} must render on the timeline"
            );
            assert!(
                Transition::new(kind, 500, "a", "b").is_spatial(),
                "{kind:?} must be spatial"
            );
            assert_eq!(
                transition.blend_frames(&from, &to, 100, 100, 0.0),
                from,
                "{kind:?} at progress 0 must be pure outgoing"
            );
            assert_eq!(
                transition.blend_frames(&from, &to, 100, 100, 1.0),
                to,
                "{kind:?} at progress 1 must be pure incoming"
            );
            let mid = transition.blend_frames(&from, &to, 100, 100, 0.5);
            assert_eq!(
                pixel_at(&mid, 100, revealed.0, revealed.1),
                &[0, 255, 0, 255],
                "{kind:?} midpoint revealed region"
            );
            assert_eq!(
                pixel_at(&mid, 100, covered.0, covered.1),
                &[255, 0, 0, 255],
                "{kind:?} midpoint covered region"
            );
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
        assert_eq!(
            pixel_at(&mid, 11, 10, 5),
            &[0, 255, 0, 255],
            "right revealed"
        );
        assert_eq!(
            pixel_at(&mid, 11, 5, 10),
            &[255, 0, 0, 255],
            "bottom covered"
        );
        assert_eq!(pixel_at(&mid, 11, 0, 5), &[255, 0, 0, 255], "left covered");
    }

    #[test]
    fn test_new_transition_names_aliases_and_serde() {
        assert_eq!(TransitionType::all_transitions().len(), 33);
        for (kind, name, icon) in [
            (TransitionType::CircleWipe, "Circle Wipe", "circle_wipe"),
            (
                TransitionType::DiagonalWipe,
                "Diagonal Wipe",
                "diagonal_wipe",
            ),
            (TransitionType::ClockWipe, "Clock Wipe", "clock_wipe"),
        ] {
            assert_eq!(kind.display_name(), name);
            assert_eq!(kind.icon(), icon);
            assert!(kind.default_duration_ms() > 0);
            assert_eq!(serde_json::to_string(&kind).unwrap(), format!("\"{icon}\""));
            let decoded: TransitionType = serde_json::from_str(&format!("\"{icon}\"")).unwrap();
            assert_eq!(decoded, kind);
        }
        assert_eq!(
            TransitionType::from_str_lossy("Circle Wipe"),
            Some(TransitionType::CircleWipe)
        );
        assert_eq!(
            TransitionType::from_str_lossy("iris"),
            Some(TransitionType::CircleWipe)
        );
        assert_eq!(
            TransitionType::from_str_lossy("diagonal_wipe"),
            Some(TransitionType::DiagonalWipe)
        );
        assert_eq!(
            TransitionType::from_str_lossy("clock"),
            Some(TransitionType::ClockWipe)
        );
        assert_eq!(
            TransitionType::from_str_lossy("clockwipe"),
            Some(TransitionType::ClockWipe)
        );
    }

    #[test]
    fn test_from_str_lossy() {
        assert_eq!(
            TransitionType::from_str_lossy("fade"),
            Some(TransitionType::Fade)
        );
        assert_eq!(
            TransitionType::from_str_lossy("Dissolve"),
            Some(TransitionType::Dissolve)
        );
        assert_eq!(
            TransitionType::from_str_lossy("wipe_left"),
            Some(TransitionType::WipeLeft)
        );
        assert_eq!(TransitionType::from_str_lossy("unknown"), None);
    }
}
