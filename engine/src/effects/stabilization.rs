//! Video stabilization — 2D deshake via block-matching motion estimation.
//!
//! ## Algorithm
//!
//! 1. Pick a reference block in the center of the previous frame (32×32).
//! 2. Search a window in the current frame (±16 px) for the best match
//!    using sum-of-absolute-differences (SAD).
//! 3. The (dx, dy) of the best match is the per-frame motion vector.
//! 4. Smooth the motion-vector time series with a Gaussian window.
//! 5. Apply the inverse of the smoothed motion to each frame (translation
//!    only — no rotation, no scale).
//! 6. Crop the frame to hide edge artifacts from the translation.
//!
//! ## video: debt markers
//!
//! - 2D translation only, upgrade to rotation+scale+perspective if motion is complex
//! - per-frame block matching, upgrade to multi-pass with pyramidal refinement if motion is fast
//! - block matching on luma only, upgrade to RGB if color shifts affect tracking
//! - 3D camera solve is the upgrade path if motion is parallax-heavy
//!   (foreground/background moving differently — 2D will produce jelly artifacts)

use serde::{Deserialize, Serialize};

/// Stabilization parameters.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StabilizationParams {
    /// Smoothing strength (0.0 = no stabilization, 1.0 = maximum).
    /// Higher = smoother but more crop and more "swim."
    pub smoothing: f32,
    /// Crop ratio (0.0 = no crop, 0.2 = 20% crop).
    /// Must be ≥ the maximum accumulated motion or edges will show artifacts.
    pub crop: f32,
    /// Reference block size (square, in pixels). 32 is a good default.
    pub block_size: usize,
    /// Search range (±pixels). 16 is a good default for handheld shake.
    pub search_range: usize,
}

impl Default for StabilizationParams {
    fn default() -> Self {
        Self {
            smoothing: 0.5,
            crop: 0.1,
            block_size: 32,
            search_range: 16,
        }
    }
}

/// A per-frame motion vector (dx, dy) in pixels.
#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
pub struct MotionVector {
    pub dx: f32,
    pub dy: f32,
}

/// Motion track — the per-frame motion vectors for a clip.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MotionTrack {
    pub frames: Vec<MotionVector>,
}

impl MotionTrack {
    /// Smooth the motion track with a Gaussian window.
    ///
    /// `strength` controls the window size: higher = more smoothing.
    /// Returns the smoothed track (same length as input).
    pub fn smooth(&self, strength: f32) -> MotionTrack {
        if self.frames.is_empty() {
            return MotionTrack { frames: vec![] };
        }
        let strength = strength.clamp(0.0, 1.0);
        if strength == 0.0 {
            return self.clone();
        }
        // Window size scales with strength. 1.0 = 30-frame window, 0.5 = 15, etc.
        let window = ((strength * 30.0).round() as usize).max(1);
        let sigma = (window as f32) / 2.0;
        let two_sigma_sq = 2.0 * sigma * sigma;

        let n = self.frames.len();
        let mut smoothed = vec![MotionVector::default(); n];

        for i in 0..n {
            let mut sum_w = 0.0;
            let mut sum_dx = 0.0;
            let mut sum_dy = 0.0;
            let start = i.saturating_sub(window);
            let end = (i + window + 1).min(n);
            for j in start..end {
                let d = (j as f32) - (i as f32);
                let w = (-(d * d) / two_sigma_sq).exp();
                sum_w += w;
                sum_dx += w * self.frames[j].dx;
                sum_dy += w * self.frames[j].dy;
            }
            smoothed[i] = MotionVector {
                dx: sum_dx / sum_w,
                dy: sum_dy / sum_w,
            };
        }

        MotionTrack { frames: smoothed }
    }

    /// The correction to apply to each frame: the difference between the
    /// raw motion and the smoothed motion. Applying this to each frame
    /// makes the motion match the smoothed (slower) path.
    pub fn corrections(&self, smoothed: &MotionTrack) -> Vec<MotionVector> {
        self.frames
            .iter()
            .zip(smoothed.frames.iter())
            .map(|(raw, sm)| MotionVector {
                dx: sm.dx - raw.dx,
                dy: sm.dy - raw.dy,
            })
            .collect()
    }
}

/// Estimate the per-frame motion vector between two consecutive frames.
///
/// Uses block matching on the luma channel. The reference block is the
/// center `block_size × block_size` region of the previous frame.
///
/// `prev` and `curr` are packed RGBA8 buffers of the same dimensions.
///
/// video: per-frame block matching, upgrade to multi-pass with pyramidal refinement if motion is fast
pub fn estimate_motion(
    prev: &[u8],
    curr: &[u8],
    width: usize,
    height: usize,
    block_size: usize,
    search_range: usize,
) -> MotionVector {
    debug_assert_eq!(prev.len(), width * height * 4);
    debug_assert_eq!(curr.len(), width * height * 4);

    let block_size = block_size.min(width).min(height);
    if block_size == 0 {
        return MotionVector { dx: 0.0, dy: 0.0 };
    }

    // Reference block: center of previous frame
    let block_x = (width / 2).saturating_sub(block_size / 2);
    let block_y = (height / 2).saturating_sub(block_size / 2);

    let mut best_dx = 0i32;
    let mut best_dy = 0i32;
    let mut best_sad = i32::MAX;
    let mut best_distance = i64::MAX;

    for dy in -(search_range as i32)..=(search_range as i32) {
        for dx in -(search_range as i32)..=(search_range as i32) {
            let mut sad = 0i32;
            let mut valid = true;
            for by in 0..block_size {
                for bx in 0..block_size {
                    let prev_x = block_x + bx;
                    let prev_y = block_y + by;
                    let curr_x = (prev_x as i32 + dx) as usize;
                    let curr_y = (prev_y as i32 + dy) as usize;
                    if curr_x >= width || curr_y >= height {
                        valid = false;
                        break;
                    }
                    let prev_idx = (prev_y * width + prev_x) * 4;
                    let curr_idx = (curr_y * width + curr_x) * 4;
                    // Luma only — Rec.709 weighted
                    let prev_luma = (prev[prev_idx] as i32 * 54
                        + prev[prev_idx + 1] as i32 * 183
                        + prev[prev_idx + 2] as i32 * 19)
                        >> 8;
                    let curr_luma = (curr[curr_idx] as i32 * 54
                        + curr[curr_idx + 1] as i32 * 183
                        + curr[curr_idx + 2] as i32 * 19)
                        >> 8;
                    sad += (prev_luma - curr_luma).abs();
                }
                if !valid {
                    break;
                }
            }
            let distance = i64::from(dx).pow(2) + i64::from(dy).pow(2);
            if valid && (sad, distance) < (best_sad, best_distance) {
                best_sad = sad;
                best_distance = distance;
                best_dx = dx;
                best_dy = dy;
            }
        }
    }

    MotionVector {
        dx: best_dx as f32,
        dy: best_dy as f32,
    }
}

/// Apply a per-frame motion correction (translation) to a packed RGBA8 frame.
///
/// `correction` is the (dx, dy) to apply. The frame is shifted by
/// (-dx, -dy) — pixels that were at (x, y) move to (x - dx, y - dy).
/// Newly exposed edge pixels are filled with black.
///
/// video: 2D translation only, upgrade to rotation+scale+perspective if motion is complex
pub fn apply_correction(
    pixels: &mut [u8],
    width: usize,
    height: usize,
    correction: MotionVector,
) {
    let dx = correction.dx.round() as i32;
    let dy = correction.dy.round() as i32;
    if dx == 0 && dy == 0 {
        return;
    }

    // Make a copy to read from
    let src = pixels.to_vec();
    // Clear destination
    for px in pixels.chunks_exact_mut(4) {
        px[0] = 0; px[1] = 0; px[2] = 0; px[3] = 255;
    }

    for y in 0..height {
        for x in 0..width {
            let sx = x as i32 - dx;
            let sy = y as i32 - dy;
            if sx < 0 || sx >= width as i32 || sy < 0 || sy >= height as i32 {
                continue;
            }
            let src_idx = ((sy as usize) * width + (sx as usize)) * 4;
            let dst_idx = (y * width + x) * 4;
            pixels[dst_idx] = src[src_idx];
            pixels[dst_idx + 1] = src[src_idx + 1];
            pixels[dst_idx + 2] = src[src_idx + 2];
            pixels[dst_idx + 3] = src[src_idx + 3];
        }
    }
}

/// Crop a frame by `crop_ratio` on each side (centered).
/// Returns a new (smaller) packed RGBA8 buffer.
pub fn crop_center(pixels: &[u8], width: usize, height: usize, crop_ratio: f32) -> (Vec<u8>, usize, usize) {
    let crop_ratio = crop_ratio.clamp(0.0, 0.45);
    let new_w = ((width as f32) * (1.0 - crop_ratio)).round() as usize;
    let new_h = ((height as f32) * (1.0 - crop_ratio)).round() as usize;
    let off_x = (width - new_w) / 2;
    let off_y = (height - new_h) / 2;

    let mut out = vec![0u8; new_w * new_h * 4];
    for y in 0..new_h {
        for x in 0..new_w {
            let src_idx = ((off_y + y) * width + (off_x + x)) * 4;
            let dst_idx = (y * new_w + x) * 4;
            out[dst_idx] = pixels[src_idx];
            out[dst_idx + 1] = pixels[src_idx + 1];
            out[dst_idx + 2] = pixels[src_idx + 2];
            out[dst_idx + 3] = pixels[src_idx + 3];
        }
    }
    (out, new_w, new_h)
}

/// Maximum analysis-frame dimension (px) for motion estimation. Frames are
/// nearest-downsampled to fit before block matching; estimated deltas are
/// scaled back to full resolution, so estimation cost is bounded regardless
/// of source size.
pub const STAB_ANALYSIS_MAX_DIM: u32 = 320;
/// Maximum number of analysis samples per clip. Longer clips increase the
/// sample step so this cap holds (see `api::EditorsProEngine::analyze_stabilization`).
pub const STAB_ANALYSIS_MAX_SAMPLES: usize = 1800;
/// Default analysis cadence in source milliseconds (~30 fps).
pub const STAB_ANALYSIS_STEP_MS: u64 = 33;

/// Nearest-neighbour downsample factor so the largest side fits
/// `STAB_ANALYSIS_MAX_DIM` (1 = no downsampling).
pub fn downsample_factor(width: u32, height: u32) -> usize {
    let largest = width.max(height) as usize;
    ((largest + STAB_ANALYSIS_MAX_DIM as usize - 1) / STAB_ANALYSIS_MAX_DIM as usize).max(1)
}

/// Downsample a packed RGBA8 frame by integer stride (centre-ish sampling).
/// Returns `(pixels, width, height)` sized `ceil(w/factor) × ceil(h/factor)`.
pub fn downsample_nearest(frame: &[u8], width: usize, height: usize, factor: usize) -> (Vec<u8>, usize, usize) {
    let factor = factor.max(1);
    if factor == 1 {
        return (frame.to_vec(), width, height);
    }
    let dw = (width + factor - 1) / factor;
    let dh = (height + factor - 1) / factor;
    let mut out = vec![0u8; dw * dh * 4];
    for y in 0..dh {
        let sy = (y * factor + factor / 2).min(height.saturating_sub(1));
        for x in 0..dw {
            let sx = (x * factor + factor / 2).min(width.saturating_sub(1));
            let src = (sy * width + sx) * 4;
            let dst = (y * dw + x) * 4;
            out[dst..dst + 4].copy_from_slice(&frame[src..src + 4]);
        }
    }
    (out, dw, dh)
}

/// Estimate per-sample motion deltas between consecutive (already
/// downsampled) frames and scale them back to full-resolution pixels.
/// `scale_x`/`scale_y` are `full_width / small_width` etc.
pub fn estimate_deltas(
    small_frames: &[Vec<u8>],
    small_width: usize,
    small_height: usize,
    scale_x: f32,
    scale_y: f32,
) -> Vec<MotionVector> {
    if small_frames.len() < 2 || small_width == 0 || small_height == 0 {
        return Vec::new();
    }
    let scale = scale_x.max(scale_y).max(1.0);
    let block_size = ((32.0 / scale).round() as usize).clamp(4, 64).min(small_width.min(small_height));
    let search_range = ((16.0 / scale).round() as usize).clamp(2, 32);
    let mut deltas = Vec::with_capacity(small_frames.len() - 1);
    for pair in small_frames.windows(2) {
        let mv = estimate_motion(&pair[0], &pair[1], small_width, small_height, block_size, search_range);
        deltas.push(MotionVector { dx: mv.dx * scale_x, dy: mv.dy * scale_y });
    }
    deltas
}

/// Cumulative per-sample corrections from raw motion deltas.
///
/// `P[i]` is the cumulative scene displacement at sample `i`; the smoothed
/// path `Ps[i]` is the cumulative sum of Gaussian-smoothed deltas
/// (`MotionTrack::smooth`, window ∝ `smoothing`), or identically zero in
/// locked mode. The correction `Ps[i] - P[i]` is the content translation
/// that makes sample `i` follow the smoothed path. Returned at unit
/// strength (length `deltas.len() + 1`, first entry zero).
pub fn cumulative_corrections(deltas: &[MotionVector], smoothing: f32, locked: bool) -> Vec<MotionVector> {
    let n = deltas.len() + 1;
    if n <= 1 {
        return vec![MotionVector::default()];
    }
    let smoothed: Vec<MotionVector> = if locked {
        vec![MotionVector::default(); deltas.len()]
    } else {
        MotionTrack { frames: deltas.to_vec() }.smooth(smoothing).frames
    };
    let mut out = Vec::with_capacity(n);
    out.push(MotionVector::default());
    let (mut px, mut py) = (0.0f32, 0.0f32);
    let (mut sx, mut sy) = (0.0f32, 0.0f32);
    for i in 0..deltas.len() {
        px += deltas[i].dx;
        py += deltas[i].dy;
        sx += smoothed[i].dx;
        sy += smoothed[i].dy;
        out.push(MotionVector { dx: sx - px, dy: sy - py });
    }
    out
}

/// Persisted clip-level motion track for a Stabilization effect.
///
/// Stored on the effect (`Effect::stabilization_track`) so it survives the
/// `.epp` round-trip; the raw `deltas` let the render path recompute the
/// smoothed corrections when the user changes smoothing/mode without
/// re-decoding the clip. `cumulative` is the baked unit-strength correction
/// for the (`smoothing_bits`, `locked`) stamp it was built with.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct StabilizationTrackData {
    pub clip_id: String,
    pub asset_id: String,
    pub trim_start_ms: u64,
    pub trim_end_ms: u64,
    pub speed: f64,
    pub source_duration_ms: u64,
    pub step_ms: u64,
    pub analysis_width: u32,
    pub analysis_height: u32,
    /// Raw per-sample motion deltas in full-resolution pixels
    /// (`samples - 1` entries).
    pub deltas: Vec<MotionVector>,
    /// Baked cumulative corrections at unit strength (`samples` entries).
    pub cumulative: Vec<MotionVector>,
    /// `f32::to_bits(smoothing)` the baked cumulative was built with.
    pub smoothing_bits: u32,
    /// Locked-mode flag the baked cumulative was built with.
    pub locked: bool,
}

fn interpolate_track(track: &[MotionVector], step_ms: u64, trim_start_ms: u64, source_time_ms: u64) -> MotionVector {
    if track.is_empty() {
        return MotionVector::default();
    }
    if track.len() == 1 || step_ms == 0 {
        return track[0];
    }
    let idx = (source_time_ms.saturating_sub(trim_start_ms) as f32) / step_ms as f32;
    let idx = idx.clamp(0.0, (track.len() - 1) as f32);
    let lo = idx.floor() as usize;
    let hi = (lo + 1).min(track.len() - 1);
    let frac = idx - lo as f32;
    MotionVector {
        dx: track[lo].dx + (track[hi].dx - track[lo].dx) * frac,
        dy: track[lo].dy + (track[hi].dy - track[lo].dy) * frac,
    }
}

impl StabilizationTrackData {
    /// Build a track from raw deltas and the smoothing stamp they were
    /// baked with, computing the cumulative corrections.
    pub fn new(
        clip_id: String,
        asset_id: String,
        trim_start_ms: u64,
        trim_end_ms: u64,
        speed: f64,
        source_duration_ms: u64,
        step_ms: u64,
        analysis_width: u32,
        analysis_height: u32,
        deltas: Vec<MotionVector>,
        smoothing: f32,
        locked: bool,
    ) -> Self {
        let cumulative = cumulative_corrections(&deltas, smoothing, locked);
        Self {
            clip_id,
            asset_id,
            trim_start_ms,
            trim_end_ms,
            speed,
            source_duration_ms,
            step_ms,
            analysis_width,
            analysis_height,
            deltas,
            cumulative,
            smoothing_bits: smoothing.to_bits(),
            locked,
        }
    }

    /// Whether this track was analyzed for exactly this clip source range.
    /// Any trim/speed/source change invalidates it (the caller re-analyzes).
    pub fn key_matches(
        &self,
        clip_id: &str,
        asset_id: &str,
        trim_start_ms: u64,
        trim_end_ms: u64,
        speed: f64,
        source_duration_ms: u64,
    ) -> bool {
        self.clip_id == clip_id
            && self.asset_id == asset_id
            && self.trim_start_ms == trim_start_ms
            && self.trim_end_ms == trim_end_ms
            && (self.speed - speed).abs() < 1e-9
            && self.source_duration_ms == source_duration_ms
    }

    /// Content translation (full-analysis-resolution pixels, unit strength
    /// already baked) for a source timestamp, using the baked cumulative
    /// corrections regardless of the requested smoothing/mode.
    pub fn correction_at_source_time(&self, source_time_ms: u64) -> MotionVector {
        interpolate_track(&self.cumulative, self.step_ms, self.trim_start_ms, source_time_ms)
    }

    /// Content translation for a source timestamp under the *current*
    /// smoothing/mode/strength. Uses the baked cumulative when its stamp
    /// matches; otherwise recomputes from the raw deltas (no re-decode).
    /// Strength 0 is always exact identity (zero correction).
    pub fn correction_at(
        &self,
        source_time_ms: u64,
        smoothing: f32,
        locked: bool,
        strength: f32,
    ) -> MotionVector {
        if strength == 0.0 {
            return MotionVector::default();
        }
        let unit = if self.smoothing_bits == smoothing.to_bits() && self.locked == locked {
            self.correction_at_source_time(source_time_ms)
        } else {
            let cumulative = cumulative_corrections(&self.deltas, smoothing, locked);
            interpolate_track(&cumulative, self.step_ms, self.trim_start_ms, source_time_ms)
        };
        MotionVector { dx: unit.dx * strength, dy: unit.dy * strength }
    }

    /// Re-bake the cumulative corrections from the raw deltas under a new
    /// smoothing/mode (called by the API layer when params changed, so the
    /// render path can use the baked fast path).
    pub fn rebake(&mut self, smoothing: f32, locked: bool) {
        self.cumulative = cumulative_corrections(&self.deltas, smoothing, locked);
        self.smoothing_bits = smoothing.to_bits();
        self.locked = locked;
    }
}

/// Render-facing stabilization settings read from an effect's parameters.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct StabilizationSettings {
    pub smoothing: f32,
    pub crop: f32,
    pub strength: f32,
    pub locked: bool,
}

impl Default for StabilizationSettings {
    fn default() -> Self {
        Self { smoothing: 0.5, crop: 0.1, strength: 1.0, locked: false }
    }
}

impl StabilizationSettings {
    pub fn from_parameters(params: &[super::EffectParameter]) -> Self {
        fn param_value(params: &[super::EffectParameter], name: &str, default: f32) -> f32 {
            params.iter().find(|p| p.name == name).map(|p| p.value).unwrap_or(default)
        }
        Self {
            smoothing: param_value(params, "stab_smoothing", 0.5).clamp(0.0, 1.0),
            crop: param_value(params, "stab_crop", 0.1).clamp(0.0, 0.3),
            strength: param_value(params, "stab_strength", 1.0).clamp(0.0, 1.0),
            locked: param_value(params, "stab_mode", 0.0).round() >= 1.0,
        }
    }
}

/// Create a `Stabilization` effect, mirroring `create_lens_correction_effect`.
/// The effect carries no track until the clip-level pre-analysis runs
/// (`api::EditorsProEngine::analyze_stabilization`); rendering without a
/// track is identity.
pub fn create_stabilization_effect(params: &StabilizationParams, strength: f32, locked: bool) -> super::Effect {
    super::Effect::new(
        "Stabilization",
        super::EffectType::Stabilization,
        vec![
            super::EffectParameter::new("stab_smoothing", "Smoothing", params.smoothing, 0.0, 1.0, 0.01),
            super::EffectParameter::new("stab_crop", "Crop", params.crop, 0.0, 0.3, 0.01),
            super::EffectParameter::new("stab_strength", "Strength", strength, 0.0, 1.0, 0.01),
            super::EffectParameter::new("stab_mode", "Mode", if locked { 1.0 } else { 0.0 }, 0.0, 1.0, 1.0),
        ],
    )
}

/// Apply one sample's stabilization to a packed RGBA8 frame: translate the
/// content by `correction` (full-resolution pixels) and center-crop by
/// `crop_ratio` (total fraction removed, zoomed back to full size).
///
/// Sampling is bilinear with coordinates clamped to the frame extent
/// (edge-replicate), so translated/crop-window edges never show black
/// bars; the residual risk is mild edge smearing, which the crop hides.
/// Zero correction with zero crop is an exact no-op. This is the function
/// `prepare_video_layer` calls, so preview and export sample identically.
///
/// video: translation only — no rotation recovery (2D deshake ceiling).
pub fn apply_stabilization(
    frame: &mut [u8],
    width: usize,
    height: usize,
    correction: MotionVector,
    crop_ratio: f32,
) {
    if width == 0 || height == 0 || frame.len() < width * height * 4 {
        return;
    }
    let crop = crop_ratio.clamp(0.0, 0.45);
    if crop == 0.0 && correction.dx == 0.0 && correction.dy == 0.0 {
        return;
    }
    let src = frame.to_vec();
    let inner_w = width as f32 * (1.0 - crop);
    let inner_h = height as f32 * (1.0 - crop);
    let left = (width as f32 - inner_w) / 2.0;
    let top = (height as f32 - inner_h) / 2.0;
    let scale_x = inner_w / width as f32;
    let scale_y = inner_h / height as f32;

    let sample = |sx: f32, sy: f32, channel: usize| -> f32 {
        let sx = sx.clamp(0.0, (width - 1) as f32);
        let sy = sy.clamp(0.0, (height - 1) as f32);
        let x0 = sx.floor() as usize;
        let y0 = sy.floor() as usize;
        let x1 = (x0 + 1).min(width - 1);
        let y1 = (y0 + 1).min(height - 1);
        let fx = sx - x0 as f32;
        let fy = sy - y0 as f32;
        let at = |x: usize, y: usize| src[(y * width + x) * 4 + channel] as f32;
        let top_row = at(x0, y0) * (1.0 - fx) + at(x1, y0) * fx;
        let bottom_row = at(x0, y1) * (1.0 - fx) + at(x1, y1) * fx;
        top_row * (1.0 - fy) + bottom_row * fy
    };

    for y in 0..height {
        let sy = top + (y as f32 + 0.5) * scale_y - 0.5 - correction.dy;
        for x in 0..width {
            let sx = left + (x as f32 + 0.5) * scale_x - 0.5 - correction.dx;
            let dst = (y * width + x) * 4;
            for channel in 0..4 {
                frame[dst + channel] = sample(sx, sy, channel).round().clamp(0.0, 255.0) as u8;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn motion_track_smooth_empty() {
        let track = MotionTrack { frames: vec![] };
        let smoothed = track.smooth(0.5);
        assert!(smoothed.frames.is_empty());
    }

    #[test]
    fn motion_track_smooth_no_op_when_zero_strength() {
        let track = MotionTrack {
            frames: vec![
                MotionVector { dx: 1.0, dy: 2.0 },
                MotionVector { dx: 3.0, dy: 4.0 },
            ],
        };
        let smoothed = track.smooth(0.0);
        assert_eq!(smoothed.frames[0].dx, 1.0);
        assert_eq!(smoothed.frames[1].dx, 3.0);
    }

    #[test]
    fn motion_track_smooth_averages() {
        let track = MotionTrack {
            frames: vec![
                MotionVector { dx: 0.0, dy: 0.0 },
                MotionVector { dx: 10.0, dy: 10.0 },
                MotionVector { dx: 0.0, dy: 0.0 },
            ],
        };
        let smoothed = track.smooth(0.5);
        // Middle frame should be pulled toward the average
        assert!(smoothed.frames[1].dx < 10.0);
        assert!(smoothed.frames[1].dx > 0.0);
    }

    #[test]
    fn corrections_are_difference() {
        let raw = MotionTrack {
            frames: vec![MotionVector { dx: 5.0, dy: 0.0 }],
        };
        let smoothed = MotionTrack {
            frames: vec![MotionVector { dx: 2.0, dy: 0.0 }],
        };
        let corrections = raw.corrections(&smoothed);
        assert_eq!(corrections[0].dx, -3.0);
    }

    #[test]
    fn estimate_motion_zero_for_identical_frames() {
        let frame = vec![128u8; 64 * 64 * 4];
        let mv = estimate_motion(&frame, &frame, 64, 64, 16, 8);
        assert_eq!(mv.dx, 0.0);
        assert_eq!(mv.dy, 0.0);
    }

    #[test]
    fn estimate_motion_keeps_a_real_shift_on_a_small_frame() {
        let mut previous = [0u8; 6 * 6 * 4];
        let mut current = previous;
        previous[(3 * 6 + 3) * 4] = 255;
        current[(3 * 6 + 4) * 4] = 255;
        let motion = estimate_motion(&previous, &current, 6, 6, 2, 1);
        assert_eq!((motion.dx, motion.dy), (1.0, 0.0));
        let motion = estimate_motion(&previous, &previous, 6, 6, 16, 8);
        assert_eq!((motion.dx, motion.dy), (0.0, 0.0));
    }

    #[test]
    fn apply_correction_zero_is_noop() {
        let mut frame = vec![100u8; 16 * 16 * 4];
        let orig = frame.clone();
        apply_correction(&mut frame, 16, 16, MotionVector { dx: 0.0, dy: 0.0 });
        assert_eq!(frame, orig);
    }

    #[test]
    fn crop_center_reduces_dimensions() {
        let frame = vec![128u8; 100 * 100 * 4];
        let (out, w, h) = crop_center(&frame, 100, 100, 0.2);
        assert_eq!(w, 80);
        assert_eq!(h, 80);
        assert_eq!(out.len(), 80 * 80 * 4);
    }

    /// Deterministic scene texture sampled at integer scene coordinates;
    /// shifting the sampling window simulates camera shake.
    fn scene_pixel(sx: i32, sy: i32) -> u8 {
        let mut h = (sx as u32).wrapping_mul(374_761_393) ^ (sy as u32).wrapping_mul(668_265_263);
        h ^= h >> 13;
        h = h.wrapping_mul(127_412_617_7u32);
        (h >> 24) as u8
    }

    fn shaking_frames(width: usize, height: usize, shifts: &[(i32, i32)]) -> Vec<Vec<u8>> {
        shifts
            .iter()
            .map(|&(dx, dy)| {
                let mut frame = vec![0u8; width * height * 4];
                for y in 0..height {
                    for x in 0..width {
                        let v = scene_pixel(x as i32 - dx, y as i32 - dy);
                        let idx = (y * width + x) * 4;
                        frame[idx] = v;
                        frame[idx + 1] = v;
                        frame[idx + 2] = v;
                        frame[idx + 3] = 255;
                    }
                }
                frame
            })
            .collect()
    }

    fn mean_abs_delta(frames: &[Vec<u8>], width: usize, height: usize) -> f32 {
        let deltas = estimate_deltas(frames, width, height, 1.0, 1.0);
        if deltas.is_empty() {
            return 0.0;
        }
        deltas.iter().map(|d| d.dx.abs() + d.dy.abs()).sum::<f32>() / deltas.len() as f32
    }

    #[test]
    fn stabilization_reduces_apparent_motion_on_synthetic_shake() {
        // Known jitter: the scene window jumps around a slow drift.
        let shifts: Vec<(i32, i32)> = (0..24i32)
            .map(|i| {
                let drift = i / 6;
                let jitter: i32 = [0, 3, -2, 1, -3, 2, 0, -1][(i % 8) as usize];
                (drift + jitter, -jitter / 2)
            })
            .collect();
        let (w, h) = (64usize, 64usize);
        let frames = shaking_frames(w, h, &shifts);
        let raw_motion = mean_abs_delta(&frames, w, h);
        assert!(raw_motion > 1.0, "synthetic shake must register motion, got {raw_motion}");

        let deltas = estimate_deltas(&frames, w, h, 1.0, 1.0);
        let track = StabilizationTrackData::new(
            "clip".into(), "asset".into(), 0, 0, 1.0, 800, 33, w as u32, h as u32, deltas, 0.5, false,
        );
        let stabilized: Vec<Vec<u8>> = frames
            .iter()
            .enumerate()
            .map(|(i, frame)| {
                let mut out = frame.clone();
                let correction = track.correction_at(i as u64 * 33, 0.5, false, 1.0);
                apply_stabilization(&mut out, w, h, correction, 0.0);
                out
            })
            .collect();
        let stabilized_motion = mean_abs_delta(&stabilized, w, h);
        println!("synthetic shake: raw mean|motion| {raw_motion:.3} -> stabilized {stabilized_motion:.3}");
        assert!(
            stabilized_motion < raw_motion * 0.6,
            "stabilized motion {stabilized_motion} must be well below raw {raw_motion}"
        );
    }

    #[test]
    fn stabilization_strength_zero_and_zero_correction_are_identity() {
        let mut frame = shaking_frames(16, 16, &[(0, 0)])[0].clone();
        let original = frame.clone();
        apply_stabilization(&mut frame, 16, 16, MotionVector::default(), 0.0);
        assert_eq!(frame, original);
        let track = StabilizationTrackData::new(
            "c".into(), "a".into(), 0, 0, 1.0, 100, 33, 16, 16,
            vec![MotionVector { dx: 5.0, dy: -3.0 }], 0.5, false,
        );
        assert_eq!(track.correction_at(33, 0.5, false, 0.0), MotionVector::default());
    }

    #[test]
    fn track_key_invalidates_on_trim_speed_and_source_change() {
        let track = StabilizationTrackData::new(
            "clip".into(), "asset".into(), 100, 50, 1.0, 1000, 33, 64, 64,
            vec![MotionVector { dx: 1.0, dy: 0.0 }], 0.5, false,
        );
        assert!(track.key_matches("clip", "asset", 100, 50, 1.0, 1000));
        assert!(!track.key_matches("clip", "asset", 101, 50, 1.0, 1000), "trim start");
        assert!(!track.key_matches("clip", "asset", 100, 51, 1.0, 1000), "trim end");
        assert!(!track.key_matches("clip", "asset", 100, 50, 2.0, 1000), "speed");
        assert!(!track.key_matches("clip", "asset", 100, 50, 1.0, 999), "source duration");
        assert!(!track.key_matches("other", "asset", 100, 50, 1.0, 1000), "clip id");
    }

    #[test]
    fn smoothing_change_recomputes_from_raw_deltas_without_new_track() {
        let track = StabilizationTrackData::new(
            "clip".into(), "asset".into(), 0, 0, 1.0, 100, 33, 64, 64,
            vec![
                MotionVector { dx: 10.0, dy: 0.0 },
                MotionVector { dx: 0.0, dy: 0.0 },
                MotionVector { dx: 0.0, dy: 0.0 },
            ],
            0.0, false,
        );
        // smoothing 0 -> corrections all zero on the baked path.
        assert_eq!(track.correction_at(33, 0.0, false, 1.0).dx, 0.0);
        // A different smoothing recomputes from deltas: correction appears.
        let recomputed = track.correction_at(33, 0.9, false, 1.0);
        assert_ne!(recomputed.dx, 0.0, "smoothing change must take effect without re-analysis");
        // Locked mode fully cancels the cumulative displacement.
        let locked = track.correction_at(99, 0.5, true, 1.0);
        assert_eq!(locked.dx, -10.0);
    }

    #[test]
    fn track_persists_on_effect_and_old_json_without_track_loads() {
        let mut effect = create_stabilization_effect(&StabilizationParams::default(), 1.0, false);
        assert_eq!(effect.effect_type, super::super::EffectType::Stabilization);
        assert!(effect.stabilization_track.is_none());
        let track = StabilizationTrackData::new(
            "clip".into(), "asset".into(), 10, 20, 1.25, 500, 33, 320, 180,
            vec![MotionVector { dx: 1.5, dy: -0.5 }], 0.5, false,
        );
        effect.stabilization_track = Some(track.clone());
        let json = serde_json::to_string(&effect).unwrap();
        let restored: super::super::Effect = serde_json::from_str(&json).unwrap();
        assert_eq!(restored.stabilization_track, Some(track));

        // Pre-track project files have no stabilization_track field.
        let mut value: serde_json::Value = serde_json::from_str(&json).unwrap();
        value.as_object_mut().unwrap().remove("stabilization_track");
        let legacy: super::super::Effect = serde_json::from_value(value).unwrap();
        assert!(legacy.stabilization_track.is_none());
    }

    #[test]
    fn settings_from_parameters_read_panel_names() {
        let effect = create_stabilization_effect(&StabilizationParams::default(), 0.75, true);
        let settings = StabilizationSettings::from_parameters(&effect.parameters);
        assert_eq!(settings.smoothing, 0.5);
        assert_eq!(settings.crop, 0.1);
        assert_eq!(settings.strength, 0.75);
        assert!(settings.locked);
        assert_eq!(StabilizationSettings::from_parameters(&[]), StabilizationSettings::default());
    }
}
