//! Tests for the export-path still-image cache in `decode_asset_frame`.
//!
//! Export renders with `cache_frames = false`, so image clips used to
//! re-decode the full-resolution photo from disk for every exported
//! frame. The single-entry cache keyed by path must serve repeat frames
//! of the same photo, must not change preview (`cache_frames = true`)
//! behavior, and must be dropped by `invalidate_frame_cache`.

use crate::api::EditorsProEngine;
use crate::project::MediaType;
use crate::timeline::clip::Clip;
use image::{Rgba, RgbaImage};

fn write_solid_png(path: &std::path::Path, rgba: [u8; 4]) {
    RgbaImage::from_pixel(2, 2, Rgba(rgba))
        .save(path)
        .expect("write test png");
}

#[test]
fn export_still_frames_reuse_one_decode() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("photo.png");
    let path_str = path.to_str().unwrap();
    write_solid_png(&path, [255, 0, 0, 255]);

    let mut engine = EditorsProEngine::new();
    let clip = Clip::new("photo-asset", 0, 3000);

    let first = engine
        .decode_asset_frame(&clip, path_str, MediaType::Image, 0, false)
        .unwrap();
    assert_eq!(&first.data[..4], &[255, 0, 0, 255]);

    // Overwrite the file: a re-decode would now return blue, so still
    // getting red proves the second export frame came from the cache.
    write_solid_png(&path, [0, 0, 255, 255]);
    let second = engine
        .decode_asset_frame(&clip, path_str, MediaType::Image, 33, false)
        .unwrap();
    assert_eq!(&second.data[..4], &[255, 0, 0, 255]);

    // Invalidation (timeline mutation / project switch) drops the cached
    // still, so the next frame decodes the current file contents.
    engine.invalidate_frame_cache();
    let third = engine
        .decode_asset_frame(&clip, path_str, MediaType::Image, 66, false)
        .unwrap();
    assert_eq!(&third.data[..4], &[0, 0, 255, 255]);
}

#[test]
fn preview_decode_does_not_populate_export_still_cache() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("photo.png");
    let path_str = path.to_str().unwrap();
    write_solid_png(&path, [255, 0, 0, 255]);

    let mut engine = EditorsProEngine::new();
    let clip = Clip::new("photo-asset", 0, 3000);

    // Preview mode (cache_frames=true) goes through the frame cache and
    // must not populate the export still-image cache.
    let preview = engine
        .decode_asset_frame(&clip, path_str, MediaType::Image, 0, true)
        .unwrap();
    assert_eq!(&preview.data[..4], &[255, 0, 0, 255]);

    write_solid_png(&path, [0, 0, 255, 255]);
    let export = engine
        .decode_asset_frame(&clip, path_str, MediaType::Image, 0, false)
        .unwrap();
    assert_eq!(&export.data[..4], &[0, 0, 255, 255], "export path should decode fresh");
}
