use editors_pro_engine::photo_lab::{
    self, PhotoCloneSpot, PhotoCrop, PhotoCurves, PhotoFormat, PhotoHsl, PhotoMask,
    PhotoMaskShape, PhotoRecipe,
};
use image::{GenericImageView, Rgba, RgbaImage};

fn recipe() -> PhotoRecipe {
    PhotoRecipe {
        crop: PhotoCrop {
            left: 0.0,
            top: 0.0,
            width: 1.0,
            height: 1.0,
        },
        quarter_turns: 0,
        flip_horizontal: false,
        flip_vertical: false,
        exposure: 0.0,
        contrast: 0.0,
        saturation: 0.0,
        warmth: 0.0,
        masks: vec![],
        clone_spots: vec![],
        curves: PhotoCurves::default(),
        hsl: PhotoHsl::default(),
    }
}

#[test]
fn clone_spot_samples_outside_crop_and_matches_the_export() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("source.png");
    RgbaImage::from_fn(120, 100, |x, _| {
        if x < 40 { Rgba([200, 20, 30, 255]) } else { Rgba([50, 80, 160, 180]) }
    }).save(&source).unwrap();
    let original = std::fs::read(&source).unwrap();
    let recipe = PhotoRecipe {
        crop: PhotoCrop { left: 0.5, top: 0.0, width: 0.5, height: 1.0 },
        quarter_turns: 1,
        flip_horizontal: true,
        clone_spots: vec![PhotoCloneSpot {
            source_x: 0.25, source_y: 0.5, target_x: 0.75, target_y: 0.5, radius: 0.06,
        }],
        ..recipe()
    };
    for (name, size, sample, background) in [
        ("export.png", None, (50, 30), (50, 45)),
        ("preview.png", Some(50), (25, 15), (25, 23)),
    ] {
        let output = dir.path().join(name);
        photo_lab::render(source.to_str().unwrap(), output.to_str().unwrap(), recipe.clone(), PhotoFormat::Png, size).unwrap();
        let image = image::open(output).unwrap().into_rgba8();
        assert_eq!(*image.get_pixel(sample.0, sample.1), Rgba([200, 20, 30, 180]));
        assert_eq!(*image.get_pixel(background.0, background.1), Rgba([50, 80, 160, 180]));
    }
    assert_eq!(std::fs::read(&source).unwrap(), original);
}

#[test]
fn radial_mask_follows_original_through_crop_rotation_and_flip() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("source.png");
    RgbaImage::from_pixel(160, 120, Rgba([70, 70, 70, 175]))
        .save(&source)
        .unwrap();
    let recipe = PhotoRecipe {
        crop: PhotoCrop {
            left: 0.25,
            top: 0.0,
            width: 0.5,
            height: 1.0,
        },
        quarter_turns: 1,
        flip_horizontal: true,
        masks: vec![PhotoMask {
            shape: PhotoMaskShape::Radial,
            center_x: 0.375,
            center_y: 0.25,
            size: 0.1,
            angle: 0.0,
            feather: 0.5,
            exposure: 2.0,
            opacity: 1.0,
        }],
        ..recipe()
    };
    for (name, size, scale) in [("full.png", None, 1), ("preview.png", Some(60), 2)] {
        let output = dir.path().join(name);
        photo_lab::render(
            source.to_str().unwrap(),
            output.to_str().unwrap(),
            recipe.clone(),
            PhotoFormat::Png,
            size,
        )
        .unwrap();
        let image = image::open(output).unwrap();
        assert_eq!(image.dimensions(), (120 / scale, 80 / scale));
        let center = image.get_pixel(30 / scale, 20 / scale);
        assert!(center[0] > 120, "{center:?}");
        assert_eq!(center[3], 175);
        assert_eq!(image.get_pixel(90 / scale, 60 / scale).0, [70, 70, 70, 175]);
    }
}

#[test]
fn linear_mask_feathers_between_unchanged_and_adjusted_pixels() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("source.png");
    let output = dir.path().join("output.png");
    RgbaImage::from_pixel(100, 100, Rgba([70, 70, 70, 255]))
        .save(&source)
        .unwrap();
    let mask = PhotoMask {
        shape: PhotoMaskShape::Linear,
        center_x: 0.5,
        center_y: 0.5,
        size: 0.5,
        angle: 90.0,
        feather: 0.5,
        exposure: 2.0,
        opacity: 0.5,
    };
    photo_lab::render(
        source.to_str().unwrap(),
        output.to_str().unwrap(),
        PhotoRecipe {
            masks: vec![mask],
            ..recipe()
        },
        PhotoFormat::Png,
        None,
    )
    .unwrap();
    let image = image::open(output).unwrap();
    let top = image.get_pixel(50, 20)[0];
    let middle = image.get_pixel(50, 50)[0];
    let bottom = image.get_pixel(50, 80)[0];
    assert_eq!(top, 70);
    assert!(
        top < middle && middle < bottom && bottom < 110,
        "{top} {middle} {bottom}"
    );
    assert!(photo_lab::render(
        source.to_str().unwrap(),
        dir.path().join("invalid.png").to_str().unwrap(),
        PhotoRecipe {
            masks: vec![PhotoMask {
                opacity: f32::NAN,
                ..mask
            }],
            ..recipe()
        },
        PhotoFormat::Png,
        None
    )
    .is_err());
}

#[test]
fn stacked_masks_adjust_separate_regions_and_cancel_in_overlap() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("source.png");
    let output = dir.path().join("output.png");
    RgbaImage::from_pixel(100, 100, Rgba([70, 70, 70, 200]))
        .save(&source)
        .unwrap();
    let positive = PhotoMask {
        shape: PhotoMaskShape::Radial,
        center_x: 0.35,
        center_y: 0.5,
        size: 0.3,
        angle: 0.0,
        feather: 0.0,
        exposure: 1.0,
        opacity: 1.0,
    };
    let negative = PhotoMask {
        center_x: 0.65,
        exposure: -1.0,
        ..positive
    };
    photo_lab::render(
        source.to_str().unwrap(),
        output.to_str().unwrap(),
        PhotoRecipe {
            masks: vec![positive, negative],
            ..recipe()
        },
        PhotoFormat::Png,
        None,
    )
    .unwrap();
    let image = image::open(output).unwrap();
    assert!(image.get_pixel(20, 50)[0] > 70);
    assert!(image.get_pixel(80, 50)[0] < 70);
    assert_eq!(image.get_pixel(50, 50).0, [70, 70, 70, 200]);
    let output = dir.path().join("too-many.png");
    assert!(photo_lab::render(
        source.to_str().unwrap(),
        output.to_str().unwrap(),
        PhotoRecipe {
            masks: vec![positive; 9],
            ..recipe()
        },
        PhotoFormat::Png,
        None
    )
    .is_err());
    assert!(!output.exists());
}

#[test]
fn executes_crop_rotate_and_flip_and_preserves_original_alpha() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("source.png");
    let destination = dir.path().join("edited.png");
    let original = RgbaImage::from_fn(4, 3, |x, y| Rgba([x as u8 * 50, y as u8 * 70, 17, 99]));
    original.save(&source).unwrap();
    let source_bytes = std::fs::read(&source).unwrap();
    let recipe = PhotoRecipe {
        crop: PhotoCrop {
            left: 0.25,
            top: 0.0,
            width: 0.5,
            height: 1.0,
        },
        quarter_turns: 1,
        flip_horizontal: true,
        ..recipe()
    };
    let rendered = photo_lab::render(
        source.to_str().unwrap(),
        destination.to_str().unwrap(),
        recipe,
        PhotoFormat::Png,
        None,
    )
    .unwrap();
    assert_eq!((rendered.width, rendered.height), (3, 2));
    let output = image::open(&destination).unwrap().into_rgba8();
    for (x, y, pixel) in output.enumerate_pixels() {
        assert_eq!(pixel, original.get_pixel(1 + y, x));
    }
    assert_eq!(std::fs::read(&source).unwrap(), source_bytes);
}

#[test]
fn jpeg_export_uses_full_resolution_and_matches_the_preview_adjustment() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("source.png");
    let preview = dir.path().join("preview.png");
    let full = dir.path().join("edited.jpg");
    RgbaImage::from_pixel(160, 90, Rgba([70, 70, 70, 255]))
        .save(&source)
        .unwrap();
    let recipe = PhotoRecipe {
        exposure: 1.0,
        warmth: 0.4,
        ..recipe()
    };
    let source = source.to_str().unwrap();
    photo_lab::render(
        source,
        preview.to_str().unwrap(),
        recipe.clone(),
        PhotoFormat::Png,
        Some(80),
    )
    .unwrap();
    photo_lab::render(
        source,
        full.to_str().unwrap(),
        recipe,
        PhotoFormat::Jpeg,
        None,
    )
    .unwrap();
    let preview = image::open(preview).unwrap();
    let full = image::open(full).unwrap();
    assert_eq!(preview.dimensions(), (80, 45));
    assert_eq!(full.dimensions(), (160, 90));
    let pixel = preview.get_pixel(40, 22).0;
    assert!(
        pixel[0] > pixel[1] && pixel[1] > pixel[2] && pixel[2] > 70,
        "{pixel:?}"
    );
    for (preview, full) in pixel.into_iter().zip(full.get_pixel(80, 45).0) {
        assert!((i16::from(preview) - i16::from(full)).abs() <= 4);
    }
}

#[test]
fn fails_closed_on_invalid_recipe_or_existing_output() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("original.png");
    RgbaImage::from_pixel(6, 4, Rgba([10, 11, 12, 255]))
        .save(&source)
        .unwrap();
    let path = source.to_str().unwrap();
    let bytes = std::fs::read(path).unwrap();
    assert!(photo_lab::render(path, path, recipe(), PhotoFormat::Png, None).is_err());
    assert_eq!(std::fs::read(path).unwrap(), bytes);
    let missing = dir.path().join("missing.png");
    let invalid = PhotoRecipe {
        exposure: f32::NAN,
        ..recipe()
    };
    assert!(photo_lab::render(
        path,
        missing.to_str().unwrap(),
        invalid,
        PhotoFormat::Png,
        None
    )
    .is_err());
    assert!(!missing.exists());
}

#[test]
fn curves_and_hsl_mixer_match_between_preview_and_export() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("source.png");
    // Left half neutral grey (curve target), right half pure blue (HSL target).
    RgbaImage::from_fn(64, 32, |x, _| {
        if x < 32 {
            Rgba([128, 128, 128, 255])
        } else {
            Rgba([0, 0, 255, 255])
        }
    })
    .save(&source)
    .unwrap();
    let source = source.to_str().unwrap();
    let recipe = PhotoRecipe {
        curves: PhotoCurves {
            // Pull midtones down hard: 0.5 input -> 0.25 output.
            master: vec![[0.0, 0.0], [0.5, 0.25], [1.0, 1.0]],
            ..Default::default()
        },
        hsl: PhotoHsl {
            // Blue band (index 5, centre 240 deg) shifted +60 deg -> magenta.
            hue: [0.0, 0.0, 0.0, 0.0, 0.0, 60.0, 0.0, 0.0],
            ..Default::default()
        },
        ..recipe()
    };
    for (name, size, grey_x, blue_x) in [
        ("edited.png", None, 16, 48),
        ("preview.png", Some(32), 8, 24),
    ] {
        let output = dir.path().join(name);
        let rendered = photo_lab::render(
            source,
            output.to_str().unwrap(),
            recipe.clone(),
            PhotoFormat::Png,
            size,
        )
        .unwrap();
        let image = image::open(&output).unwrap().into_rgba8();
        assert_eq!(image.dimensions(), (rendered.width, rendered.height));
        let grey = image.get_pixel(grey_x, rendered.height / 2).0;
        assert!(
            grey[0] > 40 && grey[0] < 100,
            "master curve must darken mid grey, got {grey:?}"
        );
        let blue = image.get_pixel(blue_x, rendered.height / 2).0;
        assert!(
            blue[0] > 80 && blue[1] < 80 && blue[2] > 150,
            "blue hue shift must move blue toward magenta, got {blue:?}"
        );
    }

    // Invalid curves/HSL are rejected without creating output.
    for invalid in [
        PhotoRecipe {
            curves: PhotoCurves {
                // x not strictly increasing.
                master: vec![[0.0, 0.0], [0.7, 0.5], [0.4, 0.8], [1.0, 1.0]],
                ..Default::default()
            },
            ..recipe.clone()
        },
        PhotoRecipe {
            curves: PhotoCurves {
                // Missing x=1 endpoint.
                red: vec![[0.0, 0.0], [0.5, 0.9]],
                ..Default::default()
            },
            ..recipe.clone()
        },
        PhotoRecipe {
            hsl: PhotoHsl {
                saturation: [0.0, 0.0, 0.0, 0.0, 0.0, 1.5, 0.0, 0.0],
                ..Default::default()
            },
            ..recipe.clone()
        },
    ] {
        let output = dir.path().join("invalid.png");
        assert!(photo_lab::render(
            source,
            output.to_str().unwrap(),
            invalid,
            PhotoFormat::Png,
            None,
        )
        .is_err());
        assert!(!output.exists());
    }
}
