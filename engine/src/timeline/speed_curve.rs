//! Speed curve for variable playback speed within a clip
//!
//! Supports multi-segment speed curves with different easing functions,
//! allowing smooth speed ramps (e.g., slow-motion to normal to fast-forward).

use serde::{Deserialize, Serialize};

/// Easing function type for speed transitions
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum EasingType {
    /// Gradually speeds up
    EaseIn,
    /// Gradually slows down
    EaseOut,
    /// Speeds up then slows down
    EaseInOut,
    /// Custom cubic bezier (control points stored in segment)
    CubicBezier,
    /// Linear interpolation between speeds. Unknown/newer easing strings
    /// deserialize here instead of failing the load. Must stay the last
    /// variant for serde's `other` fallback.
    #[serde(other)]
    Linear,
}

impl Default for EasingType {
    fn default() -> Self {
        EasingType::Linear
    }
}

impl EasingType {
    /// Apply easing function to a normalized time value t (0.0 to 1.0)
    pub fn apply(&self, t: f32) -> f32 {
        match self {
            EasingType::Linear => t,
            EasingType::EaseIn => t * t * t,
            EasingType::EaseOut => 1.0 - (1.0 - t).powi(3),
            EasingType::EaseInOut => {
                if t < 0.5 {
                    4.0 * t * t * t
                } else {
                    1.0 - (-2.0 * t + 2.0).powi(3) / 2.0
                }
            }
            EasingType::CubicBezier => {
                // Approximate cubic bezier with ease-in-out for now
                // Full implementation would use bezier control points
                if t < 0.5 {
                    4.0 * t * t * t
                } else {
                    1.0 - (-2.0 * t + 2.0).powi(3) / 2.0
                }
            }
        }
    }

    /// Get all easing type variants
    pub fn all() -> Vec<EasingType> {
        vec![
            EasingType::Linear,
            EasingType::EaseIn,
            EasingType::EaseOut,
            EasingType::EaseInOut,
            EasingType::CubicBezier,
        ]
    }

    /// Get display name
    pub fn display_name(&self) -> &str {
        match self {
            EasingType::Linear => "Linear",
            EasingType::EaseIn => "Ease In",
            EasingType::EaseOut => "Ease Out",
            EasingType::EaseInOut => "Ease In-Out",
            EasingType::CubicBezier => "Cubic Bezier",
        }
    }

    /// Parse an easing type from its display name (case-insensitive).
    /// Accepts snake_case ("ease_in_out", as sent by the Dart bridge),
    /// kebab-case and spaced display names alike.
    pub fn from_str_lossy(s: &str) -> Option<Self> {
        let normalized = s
            .to_lowercase()
            .replace('_', " ")
            .replace('-', " ");
        let normalized = normalized.split_whitespace().collect::<Vec<_>>().join(" ");
        match normalized.as_str() {
            "linear" => Some(EasingType::Linear),
            "ease in" | "easein" => Some(EasingType::EaseIn),
            "ease out" | "easeout" => Some(EasingType::EaseOut),
            "ease in out" | "ease inout" | "easeinout" => Some(EasingType::EaseInOut),
            "cubic bezier" | "cubicbezier" => Some(EasingType::CubicBezier),
            _ => None,
        }
    }

    /// Antiderivative of `apply`: ∫₀ᵘ apply(t) dt, for exact segment
    /// integrals when a curve is retimed (see `source_consumed_ms`).
    fn integral(&self, u: f64) -> f64 {
        match self {
            EasingType::Linear => u * u / 2.0,
            EasingType::EaseIn => u.powi(4) / 4.0,
            EasingType::EaseOut => u + ((1.0 - u).powi(4) - 1.0) / 4.0,
            EasingType::EaseInOut | EasingType::CubicBezier => {
                if u < 0.5 {
                    u.powi(4)
                } else {
                    u - 0.5 + (1.0 - u).powi(4)
                }
            }
        }
    }
}

/// A single segment of a speed curve
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SpeedSegment {
    /// Start time of this segment in milliseconds
    pub start_ms: u64,
    /// End time of this segment in milliseconds
    pub end_ms: u64,
    /// Speed at the start of this segment (1.0 = normal)
    pub start_speed: f32,
    /// Speed at the end of this segment (1.0 = normal)
    pub end_speed: f32,
    /// Easing function for this segment
    pub easing: EasingType,
}

impl SpeedSegment {
    /// Create a new speed segment
    pub fn new(start_ms: u64, end_ms: u64, start_speed: f32, end_speed: f32, easing: EasingType) -> Self {
        Self {
            start_ms,
            end_ms,
            start_speed,
            end_speed,
            easing,
        }
    }

    /// Create a constant-speed segment
    pub fn constant(start_ms: u64, end_ms: u64, speed: f32) -> Self {
        Self {
            start_ms,
            end_ms,
            start_speed: speed,
            end_speed: speed,
            easing: EasingType::Linear,
        }
    }
}

/// A speed curve composed of multiple segments
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SpeedCurve {
    /// The segments that make up this curve
    pub segments: Vec<SpeedSegment>,
}

impl Default for SpeedCurve {
    fn default() -> Self {
        Self::constant(1.0)
    }
}

impl SpeedCurve {
    /// Create a constant-speed curve
    pub fn constant(speed: f32) -> Self {
        Self {
            segments: vec![SpeedSegment::constant(0, u64::MAX, speed)],
        }
    }

    /// Create a linear ramp from one speed to another
    pub fn ramp(start_speed: f32, end_speed: f32, duration_ms: u64, easing: EasingType) -> Self {
        Self {
            segments: vec![SpeedSegment::new(
                0,
                duration_ms,
                start_speed,
                end_speed,
                easing,
            )],
        }
    }

    /// Evaluate the speed at a given time
    pub fn evaluate_speed_at(&self, time_ms: u64) -> f32 {
        for segment in &self.segments {
            if time_ms >= segment.start_ms && time_ms < segment.end_ms {
                let duration = (segment.end_ms - segment.start_ms) as f32;
                if duration <= 0.0 {
                    return segment.start_speed;
                }
                let t = (time_ms - segment.start_ms) as f32 / duration;
                let eased_t = segment.easing.apply(t);
                return segment.start_speed + (segment.end_speed - segment.start_speed) * eased_t;
            }
        }
        // Default to the last segment's end speed, or 1.0 if no segments
        self.segments
            .last()
            .map(|s| s.end_speed)
            .unwrap_or(1.0)
    }

    /// Validate the curve for retiming: at least one segment, every
    /// segment non-empty, every speed finite and positive.
    pub fn validate(&self) -> Result<(), String> {
        if self.segments.is_empty() {
            return Err("Speed curve has no segments".to_string());
        }
        for seg in &self.segments {
            if seg.end_ms <= seg.start_ms {
                return Err("Speed segment end must be after its start".to_string());
            }
            for speed in [seg.start_speed, seg.end_speed] {
                if !speed.is_finite() || speed <= 0.0 {
                    return Err("Speed values must be finite and positive".to_string());
                }
            }
        }
        Ok(())
    }

    /// Source milliseconds consumed over a timeline window of
    /// `timeline_ms` — the integral of the piecewise-eased speed curve.
    /// Gaps before/between/after segments use the nearest segment speed
    /// (first start speed, previous end speed, last end speed), matching
    /// how `evaluate_speed_at` falls back outside segment ranges.
    pub fn source_consumed_ms(&self, timeline_ms: u64) -> f64 {
        if timeline_ms == 0 || self.segments.is_empty() {
            return 0.0;
        }
        let mut sorted: Vec<&SpeedSegment> = self.segments.iter().collect();
        sorted.sort_by_key(|s| s.start_ms);
        let limit = timeline_ms as f64;
        let mut total = 0.0f64;
        let mut cursor = 0.0f64;
        let mut gap_speed = sorted[0].start_speed as f64;
        for seg in sorted {
            let seg_start = seg.start_ms as f64;
            let seg_end = (seg.end_ms as f64).min(limit);
            if seg_end <= cursor {
                continue;
            }
            if seg_start > cursor {
                let gap_end = seg_start.min(limit);
                total += gap_speed * (gap_end - cursor);
                cursor = gap_end;
                if cursor >= limit {
                    break;
                }
            }
            let from = cursor.max(seg_start);
            if seg_end > from {
                let dur = (seg.end_ms - seg.start_ms) as f64;
                let u0 = ((from - seg_start) / dur).clamp(0.0, 1.0);
                let u1 = ((seg_end - seg_start) / dur).clamp(0.0, 1.0);
                let a = seg.start_speed as f64;
                let b = seg.end_speed as f64;
                total += dur
                    * (a * (u1 - u0) + (b - a) * (seg.easing.integral(u1) - seg.easing.integral(u0)));
                cursor = seg_end;
            }
            gap_speed = seg.end_speed as f64;
            if cursor >= limit {
                break;
            }
        }
        if cursor < limit {
            total += gap_speed * (limit - cursor);
        }
        total
    }

    /// Inverse of `source_consumed_ms`: the timeline duration over which
    /// this curve consumes `source_ms` of source media. Used to retime a
    /// clip when its speed curve changes while preserving exactly which
    /// source range it plays.
    pub fn timeline_duration_for_source(&self, source_ms: f64) -> Result<u64, String> {
        self.validate()?;
        if !source_ms.is_finite() || source_ms < 0.0 {
            return Err("Invalid source duration for speed retime".to_string());
        }
        if source_ms == 0.0 {
            return Ok(0);
        }
        let min_speed = self
            .segments
            .iter()
            .flat_map(|s| [f64::from(s.start_speed), f64::from(s.end_speed)])
            .fold(f64::INFINITY, f64::min);
        let mut lo = 0.0f64;
        let mut hi = (source_ms / min_speed).ceil().max(1.0);
        let mut guard = 0;
        while self.source_consumed_ms(hi as u64) < source_ms {
            hi *= 2.0;
            guard += 1;
            if guard > 64 || !hi.is_finite() || hi >= u64::MAX as f64 {
                return Err("Speed change would make the clip too long".to_string());
            }
        }
        for _ in 0..64 {
            let mid = (lo + hi) / 2.0;
            if self.source_consumed_ms(mid as u64) < source_ms {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        let duration = hi.ceil() as u64;
        if duration == 0 || duration >= u64::MAX {
            return Err("Speed change would make the clip too long".to_string());
        }
        Ok(duration)
    }

    /// Calculate the total duration of the curve, accounting for speed changes.
    /// This converts "source time" to "display time" by integrating the speed.
    ///
    /// For example, 1000ms at 0.5x speed = 2000ms display time
    /// 1000ms at 2.0x speed = 500ms display time
    pub fn source_to_display_time(&self, source_ms: u64) -> u64 {
        let speed = self.evaluate_speed_at(source_ms);
        if speed <= 0.0 {
            return source_ms;
        }
        (source_ms as f64 / speed as f64) as u64
    }

    /// Add a segment to the curve
    pub fn add_segment(&mut self, segment: SpeedSegment) {
        self.segments.push(segment);
        self.segments.sort_by_key(|s| s.start_ms);
    }

    /// Remove overlapping segments and insert a new one
    pub fn set_segment(&mut self, segment: SpeedSegment) {
        // Remove segments that overlap with the new one
        self.segments.retain(|s| {
            s.end_ms <= segment.start_ms || s.start_ms >= segment.end_ms
        });
        self.segments.push(segment);
        self.segments.sort_by_key(|s| s.start_ms);
    }

    /// Get the number of segments
    pub fn segment_count(&self) -> usize {
        self.segments.len()
    }

    /// Check if this is a constant-speed curve
    pub fn is_constant(&self) -> bool {
        let Some(first) = self.segments.first() else { return true; };
        let speed = first.start_speed;
        self.segments.iter().all(|s| {
            (s.start_speed - speed).abs() < 0.001 && (s.end_speed - speed).abs() < 0.001
        })
    }

    /// Get the overall speed factor (average)
    pub fn average_speed(&self) -> f32 {
        if self.segments.is_empty() {
            return 1.0;
        }
        let total: f32 = self.segments.iter().map(|s| (s.start_speed + s.end_speed) / 2.0).sum();
        total / self.segments.len() as f32
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_constant_speed() {
        let curve = SpeedCurve::constant(1.0);
        assert_eq!(curve.evaluate_speed_at(0), 1.0);
        assert_eq!(curve.evaluate_speed_at(5000), 1.0);
    }

    #[test]
    fn test_half_speed() {
        let curve = SpeedCurve::constant(0.5);
        assert_eq!(curve.evaluate_speed_at(0), 0.5);
        assert_eq!(curve.evaluate_speed_at(5000), 0.5);
    }

    #[test]
    fn test_speed_ramp_linear() {
        let curve = SpeedCurve::ramp(1.0, 2.0, 1000, EasingType::Linear);
        assert!((curve.evaluate_speed_at(0) - 1.0).abs() < 0.01);
        assert!((curve.evaluate_speed_at(500) - 1.5).abs() < 0.01);
        assert!((curve.evaluate_speed_at(999) - 2.0).abs() < 0.01);
    }

    #[test]
    fn test_speed_ramp_ease_in() {
        let curve = SpeedCurve::ramp(0.5, 1.5, 1000, EasingType::EaseIn);
        // At t=0, speed should be 0.5 (start)
        assert!((curve.evaluate_speed_at(0) - 0.5).abs() < 0.01);
        // At t=500, ease-in should be slower than linear
        let speed_at_mid = curve.evaluate_speed_at(500);
        let linear_at_mid = 1.0; // 0.5 + (1.5 - 0.5) * 0.5
        assert!(speed_at_mid < linear_at_mid, "Ease-in should be slower at midpoint");
    }

    #[test]
    fn test_easing_linear() {
        assert!((EasingType::Linear.apply(0.0) - 0.0).abs() < 0.001);
        assert!((EasingType::Linear.apply(0.5) - 0.5).abs() < 0.001);
        assert!((EasingType::Linear.apply(1.0) - 1.0).abs() < 0.001);
    }

    #[test]
    fn test_easing_functions_range() {
        for easing in EasingType::all() {
            let start = easing.apply(0.0);
            let end = easing.apply(1.0);
            assert!((start - 0.0).abs() < 0.01, "Easing {:?} start should be 0", easing);
            assert!((end - 1.0).abs() < 0.01, "Easing {:?} end should be 1", easing);
        }
    }

    #[test]
    fn test_is_constant() {
        assert!(SpeedCurve::constant(1.0).is_constant());
        assert!(SpeedCurve::constant(0.5).is_constant());
        assert!(!SpeedCurve::ramp(1.0, 2.0, 1000, EasingType::Linear).is_constant());
    }

    #[test]
    fn test_add_segment() {
        let mut curve = SpeedCurve::constant(1.0);
        curve.add_segment(SpeedSegment::new(1000, 2000, 1.0, 2.0, EasingType::Linear));
        assert_eq!(curve.segment_count(), 2);
    }

    #[test]
    fn test_easing_parse_underscore_names() {
        // The Dart bridge sends snake_case ("ease_in_out"); these must not
        // silently fall back to Linear.
        assert_eq!(EasingType::from_str_lossy("ease_in"), Some(EasingType::EaseIn));
        assert_eq!(EasingType::from_str_lossy("ease_out"), Some(EasingType::EaseOut));
        assert_eq!(
            EasingType::from_str_lossy("ease_in_out"),
            Some(EasingType::EaseInOut)
        );
        assert_eq!(
            EasingType::from_str_lossy("cubic_bezier"),
            Some(EasingType::CubicBezier)
        );
        assert_eq!(EasingType::from_str_lossy("LINEAR"), Some(EasingType::Linear));
    }

    #[test]
    fn test_source_consumed_and_inverse_constant() {
        // 0.5x over 5000ms of timeline consumes 2500ms of source; the
        // inverse of a 5000ms source range at 0.5x is 10000ms timeline.
        let half = SpeedCurve::constant(0.5);
        assert!((half.source_consumed_ms(5000) - 2500.0).abs() < 0.001);
        assert_eq!(half.timeline_duration_for_source(5000.0).unwrap(), 10000);
        let normal = SpeedCurve::constant(1.0);
        assert_eq!(normal.timeline_duration_for_source(5000.0).unwrap(), 5000);
        let double = SpeedCurve::constant(2.0);
        assert_eq!(double.timeline_duration_for_source(5000.0).unwrap(), 2500);
    }

    #[test]
    fn test_source_consumed_ramp_integral() {
        // Linear ramp 1x→2x over 1000ms: average speed 1.5x → 1500ms source.
        let ramp = SpeedCurve::ramp(1.0, 2.0, 1000, EasingType::Linear);
        assert!((ramp.source_consumed_ms(1000) - 1500.0).abs() < 0.001);
        // Ease-in ramp 0.5x→1.5x: integral factor 1/4 → avg 0.75x → 750ms.
        let ease_in = SpeedCurve::ramp(0.5, 1.5, 1000, EasingType::EaseIn);
        assert!((ease_in.source_consumed_ms(1000) - 750.0).abs() < 0.001);
        // Round-trip: duration for 1500ms source on the linear ramp is 1000ms.
        assert_eq!(ramp.timeline_duration_for_source(1500.0).unwrap(), 1000);
    }

    #[test]
    fn test_validate_rejects_bad_speeds() {
        assert!(SpeedCurve::constant(0.5).validate().is_ok());
        assert!(SpeedCurve::constant(0.0).validate().is_err());
        assert!(SpeedCurve::constant(-1.0).validate().is_err());
        assert!(SpeedCurve::constant(f32::NAN).validate().is_err());
        let empty = SpeedCurve { segments: vec![] };
        assert!(empty.validate().is_err());
    }

    #[test]
    fn test_source_to_display_time() {
        let curve = SpeedCurve::constant(2.0);
        // 1000ms source at 2x speed = 500ms display time
        assert_eq!(curve.source_to_display_time(1000), 500);
        
        let half_curve = SpeedCurve::constant(0.5);
        // 1000ms source at 0.5x speed = 2000ms display time
        assert_eq!(half_curve.source_to_display_time(1000), 2000);
    }
}
