//! Color Grading (lift/gamma/gain) and Stabilization must be addable
//! through the public engine API, reach composed pixels through the
//! shared preview/export `get_frame` path, fail analysis honestly when
//! there is no video motion to analyze, and survive the `.epp`
//! round-trip. Bypass/removal must restore the source exactly.

use editors_pro_engine::api::EditorsProEngine;
use editors_pro_engine::project::ProjectSettings;
use editors_pro_engine::timeline::track::TrackType;
use image::{Rgba, RgbaImage};

fn engine_with_png(
    directory: &tempfile::TempDir,
    name: &str,
    width: u32,
    height: u32,
    mut pixel: impl FnMut(u32, u32) -> [u8; 4],
) -> (EditorsProEngine, String) {
    let path = directory.path().join(format!("{name}.png"));
    RgbaImage::from_fn(width, height, |x, y| Rgba(pixel(x, y))).save(&path).unwrap();
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project(name, Some(ProjectSettings {
        width,
        height,
        ..Default::default()
    })).unwrap();
    let track = engine.add_track(TrackType::Video, None).unwrap();
    let asset = engine.import_media(path.to_str().unwrap()).unwrap();
    let clip = engine.add_clip(&track.id, &asset.id, 0, 1_000).unwrap();
    (engine, clip.id)
}

#[test]
fn color_grading_reaches_pixels_and_bypass_restores_source() {
    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let (mut engine, clip_id) =
        engine_with_png(&directory, "Grading", 9, 9, |_, _| [128, 128, 128, 255]);
    let baseline = engine.get_frame(500).unwrap().data.clone();

    let catalog = engine.get_filter_catalog();
    let grading = catalog.iter().find(|f| f.name == "Color Grading").unwrap();
    assert_eq!(grading.category, "Color");
    for name in ["lift_r", "lift_g", "lift_b", "gamma_r", "gamma_g", "gamma_b", "gain_r", "gain_g", "gain_b"] {
        assert!(grading.parameters.iter().any(|p| p.name == name), "missing {name}");
    }

    let effect = engine.add_effect(&clip_id, "Color Grading").unwrap();
    assert_eq!(effect.effect_type, "ColorGrading");
    // Neutral grading is exact identity.
    assert_eq!(engine.get_frame(500).unwrap().data, baseline);

    // Lift R only: R rises, G/B untouched, alpha untouched.
    engine.set_effect_parameter(&clip_id, &effect.id, "lift_r", 0.1).unwrap();
    let rendered = engine.get_frame(500).unwrap().data.clone();
    assert!(rendered[0] > 128, "lift_r must raise R, got {}", rendered[0]);
    assert_eq!(rendered[1], 128, "lift_r must not touch G");
    assert_eq!(rendered[2], 128, "lift_r must not touch B");
    assert_eq!(rendered[3], 255);

    engine.toggle_effect(&clip_id, &effect.id).unwrap();
    assert_eq!(engine.get_frame(500).unwrap().data, baseline, "bypass restores source");
    engine.remove_effect(&clip_id, &effect.id).unwrap();
    assert_eq!(engine.get_frame(500).unwrap().data, baseline, "removal restores source");
}

#[test]
fn stabilization_on_still_is_identity_and_analysis_fails_honestly() {
    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let (mut engine, clip_id) =
        engine_with_png(&directory, "Stab", 16, 16, |x, y| [(x * 16) as u8, (y * 16) as u8, 90, 255]);
    let baseline = engine.get_frame(500).unwrap().data.clone();

    let catalog = engine.get_filter_catalog();
    let stab = catalog.iter().find(|f| f.name == "Stabilization").unwrap();
    assert!(stab.parameters.iter().any(|p| p.name == "stab_smoothing"));
    assert!(stab.parameters.iter().any(|p| p.name == "stab_strength"));

    let effect = engine.add_effect(&clip_id, "Stabilization").unwrap();
    assert_eq!(effect.effect_type, "Stabilization");
    engine.set_effect_parameter(&clip_id, &effect.id, "stab_crop", 0.0).unwrap();

    // A still image has no motion: lazy analysis fails, render is identity.
    assert_eq!(engine.get_frame(500).unwrap().data, baseline);

    // Explicit analysis surfaces the honest error instead of pretending.
    let error = engine.analyze_stabilization(&clip_id).unwrap_err();
    assert!(error.contains("video"), "unexpected analysis error: {error}");

    engine.toggle_effect(&clip_id, &effect.id).unwrap();
    assert_eq!(engine.get_frame(500).unwrap().data, baseline, "bypass restores source");
}

#[test]
fn grading_and_stabilization_effects_round_trip_through_epp() {
    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let (mut engine, clip_id) =
        engine_with_png(&directory, "RoundTrip", 9, 9, |_, _| [100, 140, 180, 255]);

    let grading = engine.add_effect(&clip_id, "Color Grading").unwrap();
    engine.set_effect_parameter(&clip_id, &grading.id, "lift_g", 0.05).unwrap();
    engine.set_effect_parameter(&clip_id, &grading.id, "gamma_b", 0.2).unwrap();
    engine.set_effect_parameter(&clip_id, &grading.id, "gain_r", 0.3).unwrap();
    let stab = engine.add_effect(&clip_id, "Stabilization").unwrap();
    engine.set_effect_parameter(&clip_id, &stab.id, "stab_smoothing", 0.7).unwrap();
    engine.set_effect_parameter(&clip_id, &stab.id, "stab_mode", 1.0).unwrap();

    let graded = engine.get_frame(500).unwrap().data.clone();
    let path = directory.path().join("grading.epp");
    engine.save_project(path.to_str().unwrap()).unwrap();
    engine.load_project(path.to_str().unwrap()).unwrap();

    // The graded render is unchanged by save/load (effects + params persisted).
    assert_eq!(engine.get_frame(500).unwrap().data, graded);

    let effects = engine.get_clip_effects(&clip_id).unwrap();
    let grading = effects.iter().find(|e| e.effect_type == "ColorGrading").unwrap();
    let param = |name: &str| grading.parameters.iter().find(|p| p.name == name).unwrap().value;
    assert_eq!(param("lift_g"), 0.05);
    assert_eq!(param("gamma_b"), 0.2);
    assert_eq!(param("gain_r"), 0.3);

    let stab = effects.iter().find(|e| e.effect_type == "Stabilization").unwrap();
    let param = |name: &str| stab.parameters.iter().find(|p| p.name == name).unwrap().value;
    assert_eq!(param("stab_smoothing"), 0.7);
    assert_eq!(param("stab_mode"), 1.0);
}
