//! Lens Correction and Noise Reduction must reach composed pixels through
//! the public engine API (the same `get_frame` path feeds preview and
//! export), and bypass/removal must restore the source exactly.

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
fn lens_correction_reaches_pixels_and_bypass_restores_source() {
    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let (mut engine, clip_id) =
        engine_with_png(&directory, "Lens", 9, 9, |_, _| [210, 160, 90, 255]);
    let baseline = engine.get_frame(500).unwrap().data.clone();

    // The catalog exposes the effect with the inspector's parameter names.
    let catalog = engine.get_filter_catalog();
    let lens = catalog.iter().find(|f| f.name == "Lens Correction").unwrap();
    assert!(lens.parameters.iter().any(|p| p.name == "k1"));
    assert!(lens.parameters.iter().any(|p| p.name == "vignette_amount"));

    let effect = engine.add_effect(&clip_id, "Lens Correction").unwrap();
    assert_eq!(effect.effect_type, "LensCorrection");
    // Neutral lens correction is identity.
    assert_eq!(engine.get_frame(500).unwrap().data, baseline);

    engine.set_effect_parameter(&clip_id, &effect.id, "vignette_amount", 1.0).unwrap();
    engine.set_effect_parameter(&clip_id, &effect.id, "vignette_midpoint", 0.0).unwrap();
    let rendered = engine.get_frame(500).unwrap().data.clone();
    assert_ne!(rendered, baseline, "vignette must affect composed pixels");
    assert_eq!(&rendered[..3], &[0, 0, 0], "corner must be fully vignetted");

    engine.toggle_effect(&clip_id, &effect.id).unwrap();
    assert_eq!(engine.get_frame(500).unwrap().data, baseline, "bypass restores source");
    engine.remove_effect(&clip_id, &effect.id).unwrap();
    assert_eq!(engine.get_frame(500).unwrap().data, baseline, "removal restores source");
}

#[test]
fn noise_reduction_reaches_pixels_and_bypass_restores_source() {
    let directory = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    // Deterministic gray noise around mid-gray.
    let mut state = 42u32;
    let mut pixels = [[0u8; 4]; 16 * 16];
    for pixel in &mut pixels {
        state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        let level = 108 + ((state >> 24) % 41) as u8;
        *pixel = [level, level, level, 255];
    }
    let mut index = 0usize;
    let (mut engine, clip_id) = engine_with_png(&directory, "Noise", 16, 16, |_, _| {
        let pixel = pixels[index];
        index += 1;
        pixel
    });
    let baseline = engine.get_frame(500).unwrap().data.clone();
    let deviation = |data: &[u8]| {
        let values: Vec<f32> = data.chunks_exact(4).map(|p| p[0] as f32).collect();
        values.iter().map(|v| (v - 128.0).abs()).sum::<f32>() / values.len() as f32
    };
    let before = deviation(&baseline);

    let catalog = engine.get_filter_catalog();
    let noise = catalog.iter().find(|f| f.name == "Noise Reduction").unwrap();
    assert!(noise.parameters.iter().any(|p| p.name == "nr_strength"));

    let effect = engine.add_effect(&clip_id, "Noise Reduction").unwrap();
    assert_eq!(effect.effect_type, "NoiseReduction");
    engine.set_effect_parameter(&clip_id, &effect.id, "nr_strength", 1.0).unwrap();
    engine.set_effect_parameter(&clip_id, &effect.id, "nr_channel_mode", 0.0).unwrap();
    let rendered = engine.get_frame(500).unwrap().data.clone();
    assert_ne!(rendered, baseline, "noise reduction must affect composed pixels");
    assert!(
        deviation(&rendered) < before,
        "NR must reduce noise deviation: {before} -> {}",
        deviation(&rendered)
    );
    assert!(
        rendered.chunks_exact(4).all(|p| p[0] == p[1] && p[1] == p[2]),
        "gray input must stay gray"
    );

    engine.toggle_effect(&clip_id, &effect.id).unwrap();
    assert_eq!(engine.get_frame(500).unwrap().data, baseline, "bypass restores source");
}
