//! Portable archive round-trip through the real engine: build a
//! project with a still-image clip, export a project+media archive,
//! delete the original media, import into a fresh library directory,
//! and verify the restored project opens and renders its frame.

use editors_pro_engine::api::EditorsProEngine;
use editors_pro_engine::project::archive::{
    export_archive_from_epp, import_archive,
};
use editors_pro_engine::project::ProjectSettings;
use editors_pro_engine::timeline::track::TrackType;
use image::{Rgba, RgbaImage};

#[test]
fn archive_round_trip_restores_a_renderable_project() {
    let dir = tempfile::tempdir().unwrap();
    let source_dir = dir.path().join("device-a");
    std::fs::create_dir_all(&source_dir).unwrap();

    // Build the project on "device A" with a solid red still.
    let plate = source_dir.join("plate.png");
    RgbaImage::from_pixel(32, 32, Rgba([255, 0, 0, 255]))
        .save(&plate)
        .unwrap();

    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine
        .create_project(
            "Hand-off edit",
            Some(ProjectSettings {
                width: 64,
                height: 64,
                ..ProjectSettings::default()
            }),
        )
        .unwrap();
    let track = engine
        .add_track(TrackType::Video, Some("Video".into()))
        .unwrap();
    let asset = engine.import_media(plate.to_str().unwrap()).unwrap();
    engine
        .add_clip(&track.id, &asset.id, 0, 2_000)
        .unwrap();
    let expected_frame = engine.get_frame(500).unwrap().data.clone();

    let epp_path = source_dir.join("project.epp");
    engine.save_project(epp_path.to_str().unwrap()).unwrap();

    // Export the portable archive, then delete device A's originals.
    let archive_path = dir.path().join("hand-off.ep-archive.zip");
    let manifest = export_archive_from_epp(&epp_path, &archive_path).unwrap();
    assert_eq!(manifest.assets.len(), 1);
    assert!(manifest.missing_asset_ids.is_empty());
    std::fs::remove_file(&plate).unwrap();
    std::fs::remove_file(&epp_path).unwrap();

    // Import on "device B" into a fresh library directory.
    let library = dir.path().join("device-b-projects");
    std::fs::create_dir_all(&library).unwrap();
    let imported = import_archive(&archive_path, &library, None).unwrap();
    assert_eq!(imported.missing_asset_ids.len(), 0);
    assert_eq!(imported.restored_asset_ids, vec![asset.id.clone()]);
    let restored_asset = &imported.project.media_assets[0];
    assert_eq!(restored_asset.id, asset.id, "asset ID preserved");
    assert!(std::path::Path::new(&restored_asset.file_path).exists());

    // The restored project opens in a fresh engine and renders the
    // same frame; its clip resolves to the restored asset.
    let mut reopened = EditorsProEngine::new();
    reopened.initialize().unwrap();
    reopened.load_project(&imported.epp_path).unwrap();
    let state = reopened.get_timeline_state().unwrap();
    let clip = state
        .tracks
        .iter()
        .flat_map(|track| track.clips.iter())
        .find(|clip| clip.asset_id == asset.id)
        .expect("restored clip resolves to the restored asset");
    assert_eq!(clip.asset_id, asset.id);
    let frame = reopened.get_frame(500).unwrap();
    assert_eq!(frame.data, expected_frame);
    assert_eq!(&frame.data[..4], &[255, 0, 0, 255]);
}
