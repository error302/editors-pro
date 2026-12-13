//! Tests for frame-blend slow motion (`slowmo_blend_plan` /
//! `blend_frame_data`): the pure plan+blend math that
//! `decode_asset_frame` runs in both preview and export.
//!
//! The moving-bar frames below stand in for two neighbouring source
//! frames; blended at the exact midpoint, a pixel covered by the bar
//! in exactly one neighbour must be the arithmetic midpoint mix.

use crate::api::{blend_fraction_for, blend_frame_data, slowmo_blend_plan};
use crate::decoder::FrameData;
use crate::timeline::clip::Clip;
use crate::timeline::speed_curve::{EasingType, SpeedCurve};

/// 64x8 frame: black background, white 4px bar starting at `bar_x`.
fn bar_frame(bar_x: usize, timestamp_ms: u64) -> FrameData {
    let (w, h) = (64usize, 8usize);
    let mut frame = FrameData::blank(w as u32, h as u32);
    frame.timestamp_ms = timestamp_ms;
    for y in 0..h {
        for x in bar_x..bar_x + 4 {
            let i = (y * w + x) * 4;
            frame.data[i] = 255;
            frame.data[i + 1] = 255;
            frame.data[i + 2] = 255;
            frame.data[i + 3] = 255;
        }
    }
    // Background alpha opaque (blank is zeroed).
    for px in frame.data.chunks_exact_mut(4) {
        if px[3] == 0 {
            px[3] = 255;
        }
    }
    frame
}

fn pixel(frame: &FrameData, x: usize, y: usize) -> [u8; 4] {
    let i = (y * frame.width as usize + x) * 4;
    frame.data[i..i + 4].try_into().unwrap()
}

fn slowmo_clip() -> Clip {
    let mut clip = Clip::new("asset", 1000, 10_000);
    clip.speed_curve = SpeedCurve::constant(0.5);
    clip.frame_blend_slowmo = true;
    clip
}

#[test]
fn midpoint_blend_is_the_exact_mix_of_neighbours() {
    // 10 fps source (100 ms frames), 0.5x clip starting at 1000 ms:
    // timeline 1100 ms -> relative 100 ms -> exact source 50 ms:
    // exactly halfway between source frames at 0 ms and 100 ms.
    let clip = slowmo_clip();
    let plan = slowmo_blend_plan(&clip, 1100, 10.0).expect("blend plan");
    assert_eq!(plan.floor_frame_index, 0);
    assert_eq!(plan.floor_decode_ms, 50);
    assert_eq!(plan.ceil_decode_ms, 100);
    assert!((plan.fraction - 0.5).abs() < 1e-9, "fraction {}", plan.fraction);

    let earlier = bar_frame(10, 0);
    let later = bar_frame(20, 100);
    let fraction = blend_fraction_for(&plan, &earlier, &later);
    assert!((fraction - 0.5).abs() < 1e-9);
    let blended = blend_frame_data(&earlier, &later, fraction);

    // Covered only by the earlier bar: (255 + 0) / 2 = 127.5 -> 128.
    assert_eq!(pixel(&blended, 11, 4), [128, 128, 128, 255]);
    // Covered only by the later bar: (0 + 255) / 2 = 127.5 -> 128.
    assert_eq!(pixel(&blended, 21, 4), [128, 128, 128, 255]);
    // Covered by neither (the gap between the bars): stays black.
    assert_eq!(pixel(&blended, 16, 4), [0, 0, 0, 255]);
    // Covered by both? No overlap here; corner stays background.
    assert_eq!(pixel(&blended, 0, 0), [0, 0, 0, 255]);
}

#[test]
fn blend_fraction_uses_actual_frame_timestamps() {
    // 29.97-ish CFR timestamps 33/66 ms; exact position 50 ms is
    // (50-33)/(66-33) = 0.5151... of the way from earlier to later.
    let clip = slowmo_clip();
    let plan = slowmo_blend_plan(&clip, 1100, 29.97).expect("blend plan");
    let earlier = bar_frame(10, 33);
    let later = bar_frame(20, 66);
    let fraction = blend_fraction_for(&plan, &earlier, &later);
    assert!((fraction - 17.0 / 33.0).abs() < 1e-9, "fraction {fraction}");
    let blended = blend_frame_data(&earlier, &later, fraction);
    // Earlier-only pixel: 255 * (1 - 17/33) = 255 * 16/33 = 123.63 -> 124.
    assert_eq!(pixel(&blended, 11, 4)[0], 124);
}

#[test]
fn blend_off_and_speed_at_or_above_1_have_no_plan() {
    // Toggle off -> nearest-frame path (existing behaviour).
    let mut clip = slowmo_clip();
    clip.frame_blend_slowmo = false;
    assert!(slowmo_blend_plan(&clip, 1100, 10.0).is_none());

    // Speed exactly 1.0 -> no plan even with the toggle on, so the
    // decode is bit-identical to the pre-blend path.
    let mut clip = slowmo_clip();
    clip.speed_curve = SpeedCurve::constant(1.0);
    assert!(slowmo_blend_plan(&clip, 1100, 10.0).is_none());

    // Speed > 1.0 -> no plan (blend is a slow-motion feature).
    let mut clip = slowmo_clip();
    clip.speed_curve = SpeedCurve::constant(2.0);
    assert!(slowmo_blend_plan(&clip, 1100, 10.0).is_none());

    // Variable speed curve -> no plan (constant-speed only, documented).
    let mut clip = slowmo_clip();
    clip.speed_curve = SpeedCurve::ramp(0.5, 1.0, 5000, EasingType::Linear);
    assert!(slowmo_blend_plan(&clip, 1100, 10.0).is_none());

    // Unknown fps -> no plan.
    assert!(slowmo_blend_plan(&slowmo_clip(), 1100, 0.0).is_none());
}

#[test]
fn blend_endpoints_are_bit_identical_and_mismatch_is_safe() {
    let earlier = bar_frame(10, 0);
    let later = bar_frame(20, 100);
    assert_eq!(blend_frame_data(&earlier, &later, 0.0).data, earlier.data);
    assert_eq!(blend_frame_data(&earlier, &later, 1.0).data, later.data);

    // Size mismatch must not corrupt: earlier frame wins wholesale.
    let small = FrameData::blank(2, 2);
    assert_eq!(blend_frame_data(&earlier, &small, 0.5).data, earlier.data);
}

#[test]
fn frame_blend_flag_serde_defaults_off_and_roundtrips() {
    let mut clip = Clip::new("asset", 0, 1000);
    clip.frame_blend_slowmo = true;
    let json = serde_json::to_string(&clip).unwrap();
    assert!(json.contains("\"frame_blend_slowmo\":true"));
    let parsed: Clip = serde_json::from_str(&json).unwrap();
    assert!(parsed.frame_blend_slowmo);

    // Pre-feature .epp JSON (field absent everywhere) defaults off.
    let mut value: serde_json::Value = serde_json::from_str(&json).unwrap();
    value.as_object_mut().unwrap().remove("frame_blend_slowmo");
    let legacy: Clip = serde_json::from_value(value).unwrap();
    assert!(!legacy.frame_blend_slowmo);
}

/// Host-side cost of the blend itself at 1080p (no decode): printed,
/// never asserted — the gate is the per-clip opt-in toggle (default
/// off), and the numbers belong in the change report, not a test
/// threshold that breaks on a slower CI machine.
#[test]
fn blend_1080p_cost_is_measured_and_printed() {
    let (w, h) = (1920u32, 1080u32);
    let mut earlier = FrameData::blank(w, h);
    let mut later = FrameData::blank(w, h);
    for (i, px) in earlier.data.chunks_exact_mut(4).enumerate() {
        px.copy_from_slice(&[(i % 251) as u8, 200, 30, 255]);
    }
    for (i, px) in later.data.chunks_exact_mut(4).enumerate() {
        px.copy_from_slice(&[(i % 239) as u8, 90, 220, 255]);
    }
    let iterations = 10;
    let start = std::time::Instant::now();
    let mut checksum = 0u64;
    for _ in 0..iterations {
        let blended = blend_frame_data(&earlier, &later, 0.5);
        checksum = checksum.wrapping_add(blended.data[12345] as u64);
    }
    let per_frame = start.elapsed() / iterations;
    println!(
        "frame-blend 1080p: {per_frame:?} per blended frame ({} iterations, checksum {checksum})",
        iterations
    );
    // Sanity only: the blend really ran (output differs from inputs).
    let blended = blend_frame_data(&earlier, &later, 0.5);
    assert_ne!(blended.data, earlier.data);
    assert_ne!(blended.data, later.data);
}
