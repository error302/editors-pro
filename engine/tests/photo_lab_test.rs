use editors_pro_engine::photo_lab::{
    self, PhotoCloneSpot, PhotoCrop, PhotoCurves, PhotoFormat, PhotoHsl, PhotoBrushStroke, PhotoGrading, PhotoMask,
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
        highlights: 0.0,
        shadows: 0.0,
        whites: 0.0,
        blacks: 0.0,
        vibrance: 0.0,
        clarity: 0.0,
        texture: 0.0,
        vignette: 0.0,
        grain: 0.0,
        masks: vec![],
        clone_spots: vec![],
        curves: PhotoCurves::default(),
        hsl: PhotoHsl::default(),
        fine_rotate: 0.0,
        perspective_vertical: 0.0,
        perspective_horizontal: 0.0,
        temp: 0.0,
        tint: 0.0,
        sharpen_amount: 0.0,
        sharpen_radius: 0.0,
        sharpen_threshold: 0.0,
        luminance_nr: 0.0,
        color_nr: 0.0,
        mono_enabled: false,
        mono_weights: [0.0; 6],
        grading: Default::default(),
        lens_distortion: 0.0,
        lens_ca: 0.0,
    }
}

/// Render `image` with `adjust` applied over the neutral recipe and
/// return the decoded pixels. Each call needs a fresh output name.
fn render_adjusted(
    dir: &std::path::Path,
    source_name: &str,
    image: &RgbaImage,
    output_name: &str,
    adjust: impl Fn(PhotoRecipe) -> PhotoRecipe,
) -> RgbaImage {
    let source = dir.join(source_name);
    image.save(&source).unwrap();
    let output = dir.join(output_name);
    photo_lab::render(
        source.to_str().unwrap(),
        output.to_str().unwrap(),
        adjust(recipe()),
        PhotoFormat::Png,
        None,
    )
    .unwrap();
    image::open(output).unwrap().into_rgba8()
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
            contrast: 0.0,
            saturation: 0.0,
            warmth: 0.0,
            strokes: vec![],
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
        contrast: 0.0,
        saturation: 0.0,
        warmth: 0.0,
        strokes: vec![],
    };
    photo_lab::render(
        source.to_str().unwrap(),
        output.to_str().unwrap(),
        PhotoRecipe {
            masks: vec![mask.clone()],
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
        contrast: 0.0,
        saturation: 0.0,
        warmth: 0.0,
        strokes: vec![],
    };
    let negative = PhotoMask {
        center_x: 0.65,
        exposure: -1.0,
        ..positive.clone()
    };
    photo_lab::render(
        source.to_str().unwrap(),
        output.to_str().unwrap(),
        PhotoRecipe {
            masks: vec![positive.clone(), negative],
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

#[test]
fn tone_sliders_move_only_their_tonal_ratios() {
    let dir = tempfile::tempdir().unwrap();
    // Horizontal bands: black, dark, mid, bright, near-white, white.
    let bands = [0u8, 35, 110, 190, 240, 255];
    let source = RgbaImage::from_fn(60, 120, |_, y| {
        let value = bands[(y / 20) as usize];
        Rgba([value, value, value, 255])
    });
    let neutral = render_adjusted(dir.path(), "tone.png", &source, "neutral.png", |r| r);
    let at = |image: &RgbaImage, band: usize| {
        i16::from(image.get_pixel(30, (band * 20 + 10) as u32)[0])
    };
    let render = |name: &str, adjust: fn(PhotoRecipe) -> PhotoRecipe| {
        render_adjusted(dir.path(), "tone.png", &source, name, adjust)
    };

    // Shadows: +1 lifts the dark band, leaves white alone; -1 grips.
    let lifted = render("shadows-up.png", |r| PhotoRecipe { shadows: 1.0, ..r });
    assert!(at(&lifted, 1) > at(&neutral, 1) + 20, "{}", at(&lifted, 1));
    assert_eq!(at(&lifted, 5), at(&neutral, 5));
    let gripped = render("shadows-down.png", |r| PhotoRecipe { shadows: -1.0, ..r });
    assert!(at(&gripped, 1) < at(&neutral, 1), "{}", at(&gripped, 1));

    // Highlights: the mirror image.
    let brightened = render("highlights-up.png", |r| PhotoRecipe { highlights: 1.0, ..r });
    assert!(at(&brightened, 3) > at(&neutral, 3) + 8, "{}", at(&brightened, 3));
    assert!((at(&brightened, 1) - at(&neutral, 1)).abs() <= 2);
    let dimmed = render("highlights-down.png", |r| PhotoRecipe { highlights: -1.0, ..r });
    assert!(at(&dimmed, 3) < at(&neutral, 3) - 8, "{}", at(&dimmed, 3));

    // Whites move the top endpoint; Blacks move the bottom one.
    let whitened = render("whites-up.png", |r| PhotoRecipe { whites: 1.0, ..r });
    assert!(at(&whitened, 4) > at(&neutral, 4) + 5, "{}", at(&whitened, 4));
    let greyed = render("whites-down.png", |r| PhotoRecipe { whites: -1.0, ..r });
    assert!(at(&greyed, 4) < at(&neutral, 4) - 5, "{}", at(&greyed, 4));
    assert!((at(&whitened, 1) - at(&neutral, 1)).abs() <= 2);
    let crushed = render("blacks-down.png", |r| PhotoRecipe { blacks: -1.0, ..r });
    assert!(at(&crushed, 1) < at(&neutral, 1) - 5, "{}", at(&crushed, 1));
    let raised = render("blacks-up.png", |r| PhotoRecipe { blacks: 1.0, ..r });
    assert!(at(&raised, 1) > at(&neutral, 1) + 10, "{}", at(&raised, 1));
    assert_eq!(at(&raised, 5), at(&neutral, 5));
}

#[test]
fn vibrance_boosts_muted_colour_more_than_saturated_colour() {
    let dir = tempfile::tempdir().unwrap();
    // Muted blue-grey on the left, saturated red on the right.
    let source = RgbaImage::from_fn(80, 40, |x, _| {
        if x < 40 {
            Rgba([100, 120, 155, 255])
        } else {
            Rgba([210, 30, 30, 255])
        }
    });
    let spread = |image: &RgbaImage, x: u32| {
        let pixel = image.get_pixel(x, 20).0;
        let brightest = pixel[0].max(pixel[1]).max(pixel[2]);
        let darkest = pixel[0].min(pixel[1]).min(pixel[2]);
        i16::from(brightest) - i16::from(darkest)
    };
    let neutral = render_adjusted(dir.path(), "vibrant.png", &source, "v-neutral.png", |r| r);
    let boosted = render_adjusted(dir.path(), "vibrant.png", &source, "v-up.png", |r| {
        PhotoRecipe { vibrance: 1.0, ..r }
    });
    let muted_gain = spread(&boosted, 20) as f32 / spread(&neutral, 20) as f32;
    let saturated_gain = spread(&boosted, 60) as f32 / spread(&neutral, 60) as f32;
    assert!(
        muted_gain > saturated_gain + 0.15,
        "muted {muted_gain} must out-gain saturated {saturated_gain}; neutral {:?}/{:?} boosted {:?}/{:?}",
        neutral.get_pixel(20, 20).0,
        neutral.get_pixel(60, 20).0,
        boosted.get_pixel(20, 20).0,
        boosted.get_pixel(60, 20).0
    );
    let reduced = render_adjusted(dir.path(), "vibrant.png", &source, "v-down.png", |r| {
        PhotoRecipe { vibrance: -1.0, ..r }
    });
    assert!(spread(&reduced, 20) < spread(&neutral, 20) - 10);
}

#[test]
fn clarity_and_texture_add_local_contrast_at_edges_and_fine_pattern() {
    let dir = tempfile::tempdir().unwrap();
    let halves = RgbaImage::from_fn(128, 64, |x, _| {
        let value = if x < 64 { 70 } else { 185 };
        Rgba([value, value, value, 255])
    });
    let neutral = render_adjusted(dir.path(), "edge.png", &halves, "edge-neutral.png", |r| r);
    let clarity = render_adjusted(dir.path(), "edge.png", &halves, "edge-clarity.png", |r| {
        PhotoRecipe { clarity: 1.0, ..r }
    });
    // Pixels adjacent to the edge are pushed away from their neighbour.
    assert!(
        i16::from(clarity.get_pixel(63, 32)[0]) < i16::from(neutral.get_pixel(63, 32)[0]) - 5,
        "{} vs {}",
        clarity.get_pixel(63, 32)[0],
        neutral.get_pixel(63, 32)[0]
    );
    assert!(
        i16::from(clarity.get_pixel(64, 32)[0]) > i16::from(neutral.get_pixel(64, 32)[0]) + 5,
        "{} vs {}",
        clarity.get_pixel(64, 32)[0],
        neutral.get_pixel(64, 32)[0]
    );
    // Deep inside one side nothing changes.
    assert_eq!(clarity.get_pixel(8, 32)[0], neutral.get_pixel(8, 32)[0]);

    let checker = RgbaImage::from_fn(64, 64, |x, y| {
        let value = if (x + y) % 2 == 0 { 85 } else { 175 };
        Rgba([value, value, value, 255])
    });
    let plain = render_adjusted(dir.path(), "tex.png", &checker, "tex-neutral.png", |r| r);
    let textured = render_adjusted(dir.path(), "tex.png", &checker, "tex-up.png", |r| {
        PhotoRecipe { texture: 1.0, ..r }
    });
    assert!(textured.get_pixel(20, 20)[0] < plain.get_pixel(20, 20)[0] - 5);
    assert!(textured.get_pixel(21, 20)[0] > plain.get_pixel(21, 20)[0] + 5);
    let smoothed = render_adjusted(dir.path(), "tex.png", &checker, "tex-down.png", |r| {
        PhotoRecipe { texture: -1.0, ..r }
    });
    assert!(smoothed.get_pixel(20, 20)[0] > plain.get_pixel(20, 20)[0] + 3);
}

#[test]
fn vignette_darkens_corners_and_negative_brightens_them() {
    let dir = tempfile::tempdir().unwrap();
    let source = RgbaImage::from_pixel(160, 120, Rgba([140, 140, 140, 255]));
    let neutral = render_adjusted(dir.path(), "vig.png", &source, "vig-neutral.png", |r| r);
    let dark = render_adjusted(dir.path(), "vig.png", &source, "vig-dark.png", |r| {
        PhotoRecipe { vignette: 1.0, ..r }
    });
    let bright = render_adjusted(dir.path(), "vig.png", &source, "vig-bright.png", |r| {
        PhotoRecipe { vignette: -1.0, ..r }
    });
    assert!(dark.get_pixel(2, 2)[0] < neutral.get_pixel(2, 2)[0] - 40);
    assert!(bright.get_pixel(2, 2)[0] > neutral.get_pixel(2, 2)[0] + 20);
    // Centre is untouched either way.
    assert_eq!(dark.get_pixel(80, 60)[0], neutral.get_pixel(80, 60)[0]);
    assert_eq!(bright.get_pixel(80, 60)[0], neutral.get_pixel(80, 60)[0]);
}

#[test]
fn grain_is_deterministic_monochrome_and_preserves_the_mean() {
    let dir = tempfile::tempdir().unwrap();
    let source = RgbaImage::from_pixel(96, 96, Rgba([128, 128, 128, 255]));
    let grainy = |name: &str| {
        render_adjusted(dir.path(), "grain.png", &source, name, |r| PhotoRecipe {
            grain: 0.7,
            ..r
        })
    };
    let first = grainy("grain-a.png");
    let second = grainy("grain-b.png");
    assert_eq!(first.as_raw(), second.as_raw(), "re-renders must be identical");
    let neutral = render_adjusted(dir.path(), "grain.png", &source, "grain-neutral.png", |r| r);
    let mean = |image: &RgbaImage| {
        let total: u64 = image.pixels().map(|p| u64::from(p[0])).sum();
        total as f64 / image.pixels().count() as f64
    };
    assert!((mean(&first) - mean(&neutral)).abs() < 3.0, "{} vs {}", mean(&first), mean(&neutral));
    // Most pixels move, none gain colour speckle, neighbours differ.
    let moved = first
        .pixels()
        .zip(neutral.pixels())
        .filter(|(grainy, plain)| grainy[0] != plain[0])
        .count();
    assert!(moved > source.pixels().count() / 2, "{moved}");
    for pixel in first.pixels() {
        assert_eq!(pixel[0], pixel[1]);
        assert_eq!(pixel[1], pixel[2]);
    }
    assert_ne!(first.get_pixel(10, 10)[0], first.get_pixel(11, 10)[0]);
}

#[test]
fn tone_controls_match_between_preview_and_export() {
    let dir = tempfile::tempdir().unwrap();
    let source_path = dir.path().join("parity.png");
    // Uniform halves: the preview downscale resamples each half to
    // the same colour the export samples, so any preview/export gap
    // is the tone pipeline's, not the thumbnail filter's. The sample
    // points sit well inside the left half, beyond the clarity blur.
    RgbaImage::from_fn(160, 90, |x, _| {
        if x < 80 {
            Rgba([100, 120, 155, 255])
        } else {
            Rgba([210, 30, 30, 255])
        }
    })
    .save(&source_path)
    .unwrap();
    let recipe = PhotoRecipe {
        highlights: 0.6,
        shadows: 0.5,
        whites: 0.2,
        blacks: -0.3,
        vibrance: 0.7,
        clarity: 0.5,
        texture: 0.4,
        vignette: 0.6,
        ..recipe()
    };
    let large = dir.path().join("export.png");
    let small = dir.path().join("preview.png");
    photo_lab::render(
        source_path.to_str().unwrap(),
        large.to_str().unwrap(),
        recipe.clone(),
        PhotoFormat::Png,
        None,
    )
    .unwrap();
    photo_lab::render(
        source_path.to_str().unwrap(),
        small.to_str().unwrap(),
        recipe,
        PhotoFormat::Png,
        Some(80),
    )
    .unwrap();
    let export = image::open(large).unwrap().into_rgba8();
    let preview = image::open(small).unwrap().into_rgba8();
    // Same relative position, well away from any edge blur reaches.
    let (preview_pixel, export_pixel) = (preview.get_pixel(20, 22).0, export.get_pixel(40, 44).0);
    for channel in 0..3 {
        assert!(
            (i16::from(preview_pixel[channel]) - i16::from(export_pixel[channel])).abs() <= 3,
            "{preview_pixel:?} vs {export_pixel:?}"
        );
    }
}

#[test]
fn legacy_recipe_json_loads_tone_controls_at_neutral_and_invalid_is_rejected() {
    let legacy: PhotoRecipe = serde_json::from_value(serde_json::json!({
        "crop": {"left": 0.0, "top": 0.0, "width": 1.0, "height": 1.0},
        "quarter_turns": 0,
        "flip_horizontal": false,
        "flip_vertical": false,
        "exposure": 0.0,
        "contrast": 0.0,
        "saturation": 0.0,
        "warmth": 0.0
    }))
    .unwrap();
    assert_eq!(legacy.highlights, 0.0);
    assert_eq!(legacy.shadows, 0.0);
    assert_eq!(legacy.grain, 0.0);

    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("invalid-tone.png");
    RgbaImage::from_pixel(8, 8, Rgba([10, 20, 30, 255])).save(&source).unwrap();
    for invalid in [
        PhotoRecipe { highlights: 1.5, ..recipe() },
        PhotoRecipe { clarity: f32::NAN, ..recipe() },
        PhotoRecipe { grain: -0.1, ..recipe() },
        PhotoRecipe { grain: 1.1, ..recipe() },
        PhotoRecipe { vignette: -2.0, ..recipe() },
    ] {
        let output = dir.path().join("invalid-out.png");
        assert!(photo_lab::render(
            source.to_str().unwrap(),
            output.to_str().unwrap(),
            invalid,
            PhotoFormat::Png,
            None
        )
        .is_err());
        assert!(!output.exists());
    }
}

/// A hard-edged radial mask centred at (25, 50) of a 100x100 frame,
/// carrying only bounded adjustments (exposure neutral).
fn bounded_mask(contrast: f32, saturation: f32, warmth: f32) -> PhotoMask {
    PhotoMask {
        shape: PhotoMaskShape::Radial,
        center_x: 0.25,
        center_y: 0.5,
        size: 0.25,
        angle: 0.0,
        feather: 0.0,
        exposure: 0.0,
        opacity: 1.0,
        contrast,
        saturation,
        warmth,
        strokes: vec![],
    }
}

fn chroma(image: &RgbaImage, x: u32, y: u32) -> i16 {
    let pixel = image.get_pixel(x, y).0;
    let brightest = pixel[0].max(pixel[1]).max(pixel[2]);
    let darkest = pixel[0].min(pixel[1]).min(pixel[2]);
    i16::from(brightest) - i16::from(darkest)
}

#[test]
fn mask_saturation_raises_chroma_inside_only_and_opposite_masks_cancel() {
    let dir = tempfile::tempdir().unwrap();
    // Muted blue-grey: saturation has headroom to grow.
    let source = RgbaImage::from_pixel(100, 100, Rgba([100, 120, 155, 255]));
    let neutral = render_adjusted(dir.path(), "msat.png", &source, "msat-neutral.png", |r| r);
    let boosted = render_adjusted(dir.path(), "msat.png", &source, "msat-up.png", |r| {
        PhotoRecipe {
            masks: vec![bounded_mask(0.0, 1.0, 0.0)],
            ..r
        }
    });
    assert!(
        chroma(&boosted, 25, 50) > chroma(&neutral, 25, 50) + 15,
        "inside {:?} vs neutral {:?}",
        boosted.get_pixel(25, 50).0,
        neutral.get_pixel(25, 50).0
    );
    // Outside the mask the render is untouched.
    assert_eq!(boosted.get_pixel(85, 50), neutral.get_pixel(85, 50));

    // Two opposite saturations at full weight cancel in the overlap:
    // the blended sum is 0, so the centre renders as neutral.
    let cancelled = render_adjusted(dir.path(), "msat.png", &source, "msat-cancel.png", |r| {
        PhotoRecipe {
            masks: vec![
                bounded_mask(0.0, 1.0, 0.0),
                PhotoMask {
                    center_x: 0.25,
                    saturation: -1.0,
                    ..bounded_mask(0.0, 1.0, 0.0)
                },
            ],
            ..r
        }
    });
    assert_eq!(cancelled.get_pixel(25, 50), neutral.get_pixel(25, 50));
}

#[test]
fn mask_contrast_and_warmth_apply_inside_the_mask_only() {
    let dir = tempfile::tempdir().unwrap();
    // Bright grey: well above the 0.18 linear contrast pivot, so a
    // +1 contrast moves it a lot, and warmth still separates R/B.
    let source = RgbaImage::from_pixel(100, 100, Rgba([200, 200, 200, 255]));
    let neutral = render_adjusted(dir.path(), "mcw.png", &source, "mcw-neutral.png", |r| r);

    // Contrast +1 around the 0.18 pivot lifts this above-pivot grey
    // inside the mask and leaves the outside pixel identical.
    let contrasted = render_adjusted(dir.path(), "mcw.png", &source, "mcw-contrast.png", |r| {
        PhotoRecipe {
            masks: vec![bounded_mask(1.0, 0.0, 0.0)],
            ..r
        }
    });
    assert!(
        i16::from(contrasted.get_pixel(25, 50)[0]) > i16::from(neutral.get_pixel(25, 50)[0]) + 15,
        "{:?} vs {:?}",
        contrasted.get_pixel(25, 50).0,
        neutral.get_pixel(25, 50).0
    );
    assert_eq!(contrasted.get_pixel(85, 50), neutral.get_pixel(85, 50));

    // Warmth +1 shifts R up and B down inside only.
    let warmed = render_adjusted(dir.path(), "mcw.png", &source, "mcw-warmth.png", |r| {
        PhotoRecipe {
            masks: vec![bounded_mask(0.0, 0.0, 1.0)],
            ..r
        }
    });
    let inside = warmed.get_pixel(25, 50).0;
    assert!(inside[0] > inside[2] + 5, "{inside:?}");
    assert_eq!(warmed.get_pixel(85, 50), neutral.get_pixel(85, 50));
}

#[test]
fn lens_correction_is_neutral_by_default_and_moves_only_edges() {
    let dir = tempfile::tempdir().unwrap();
    let image = RgbaImage::from_fn(480, 360, |x, y| {
        Rgba([x as u8, y as u8, ((x + y) % 255) as u8, 255])
    });
    let neutral =
        render_adjusted(dir.path(), "lens_src.png", &image, "lens_neutral.png", |r| r);
    // A neutral recipe renders the source unchanged (PNG is lossless).
    assert_eq!(neutral, image);

    let corrected = render_adjusted(
        dir.path(),
        "lens_src.png",
        &image,
        "lens_corrected.png",
        |r| PhotoRecipe {
            lens_distortion: -0.3,
            ..r
        },
    );
    // The radial model pins the centre and moves the corner samples.
    assert_eq!(neutral.get_pixel(240, 180), corrected.get_pixel(240, 180));
    assert_ne!(neutral.get_pixel(10, 10), corrected.get_pixel(10, 10));

    // At full strength the red/blue samples shift by about a pixel near
    // the edge, while green keeps the centre sample.
    let ca = render_adjusted(
        dir.path(),
        "lens_src.png",
        &image,
        "lens_ca.png",
        |r| PhotoRecipe {
            lens_ca: 1.0,
            ..r
        },
    );
    let (edge, ca_edge) = (neutral.get_pixel(470, 40), ca.get_pixel(470, 40));
    assert_eq!(neutral.get_pixel(240, 180), ca.get_pixel(240, 180));
    assert_eq!(edge[1], ca_edge[1]);
    assert_ne!(edge[0], ca_edge[0]);
}

#[test]
fn rejects_out_of_range_lens_correction() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("source.png");
    RgbaImage::from_pixel(8, 8, Rgba([10, 20, 30, 255]))
        .save(&source)
        .unwrap();
    for recipe in [
        PhotoRecipe {
            lens_distortion: 1.5,
            ..recipe()
        },
        PhotoRecipe {
            lens_ca: -0.1,
            ..recipe()
        },
    ] {
        let error = photo_lab::render(
            source.to_str().unwrap(),
            dir.path().join("out.png").to_str().unwrap(),
            recipe,
            PhotoFormat::Png,
            None,
        )
        .unwrap_err();
        assert_eq!(error, "Invalid photo edit recipe");
    }
}

#[test]
fn legacy_mask_json_loads_bounded_adjustments_at_neutral() {
    let mask_json = |extra: serde_json::Value| {
        serde_json::json!({
            "crop": {"left": 0.0, "top": 0.0, "width": 1.0, "height": 1.0},
            "quarter_turns": 0,
            "flip_horizontal": false,
            "flip_vertical": false,
            "exposure": 0.0,
            "contrast": 0.0,
            "saturation": 0.0,
            "warmth": 0.0,
            "masks": [extra],
        })
    };
    let legacy_mask = serde_json::json!({
        "shape": "radial",
        "center_x": 0.5, "center_y": 0.5, "size": 0.35, "angle": 0.0,
        "feather": 0.5, "exposure": 0.75, "opacity": 1.0,
    });
    let legacy: PhotoRecipe = serde_json::from_value(mask_json(legacy_mask)).unwrap();
    let mask = &legacy.masks[0];
    assert_eq!(
        (mask.contrast, mask.saturation, mask.warmth),
        (0.0, 0.0, 0.0)
    );

    // Out-of-range bounded adjustments are rejected at render time.
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("invalid-mask-adjustment.png");
    RgbaImage::from_pixel(8, 8, Rgba([10, 20, 30, 255]))
        .save(&source)
        .unwrap();
    let invalid: PhotoRecipe = serde_json::from_value(mask_json(serde_json::json!({
        "shape": "radial",
        "center_x": 0.5, "center_y": 0.5, "size": 0.35, "angle": 0.0,
        "feather": 0.5, "exposure": 0.0, "opacity": 1.0, "saturation": 1.5,
    })))
    .unwrap();
    let output = dir.path().join("invalid-mask-out.png");
    assert!(photo_lab::render(
        source.to_str().unwrap(),
        output.to_str().unwrap(),
        invalid,
        PhotoFormat::Png,
        None
    )
    .is_err());
    assert!(!output.exists());
}

fn brush_mask(strokes: Vec<PhotoBrushStroke>) -> PhotoMask {
    PhotoMask {
        shape: PhotoMaskShape::Brush,
        size: 0.2,
        feather: 0.0,
        exposure: 1.0,
        strokes,
        ..Default::default()
    }
}

#[test]
fn brush_mask_paints_inside_strokes_only_and_erase_removes_it() {
    let dir = tempfile::tempdir().unwrap();
    let source = RgbaImage::from_pixel(100, 100, Rgba([70, 70, 70, 255]));
    let paint = vec![PhotoBrushStroke {
        erase: false,
        points: vec![[0.25, 0.5], [0.35, 0.5]],
    }];
    let painted = render_adjusted(dir.path(), "brush.png", &source, "brush-paint.png", |r| {
        PhotoRecipe {
            masks: vec![brush_mask(paint.clone())],
            ..r
        }
    });
    // Inside the swept disc the +1 stop exposure lifts the grey...
    assert!(
        painted.get_pixel(30, 50)[0] > 90,
        "{:?}",
        painted.get_pixel(30, 50).0
    );
    // ...outside it the render is untouched.
    assert_eq!(painted.get_pixel(85, 50).0, [70, 70, 70, 255]);

    // An erase stroke over the same path subtracts the whole field.
    let erased_strokes = [
        paint,
        vec![PhotoBrushStroke {
            erase: true,
            points: vec![[0.25, 0.5], [0.35, 0.5]],
        }],
    ]
    .concat();
    let erased = render_adjusted(dir.path(), "brush.png", &source, "brush-erase.png", |r| {
        PhotoRecipe {
            masks: vec![brush_mask(erased_strokes.clone())],
            ..r
        }
    });
    assert_eq!(erased.get_pixel(30, 50).0, [70, 70, 70, 255]);

    // Points outside the original frame are rejected without output.
    let bad = brush_mask(vec![PhotoBrushStroke {
        erase: false,
        points: vec![[1.5, 0.5]],
    }]);
    let source_path = dir.path().join("brush.png");
    let output = dir.path().join("brush-invalid.png");
    assert!(photo_lab::render(
        source_path.to_str().unwrap(),
        output.to_str().unwrap(),
        PhotoRecipe {
            masks: vec![bad],
            ..recipe()
        },
        PhotoFormat::Png,
        None
    )
    .is_err());
    assert!(!output.exists());
}

#[test]
fn fine_rotate_straightens_clockwise_and_neutral_is_identity() {
    let dir = tempfile::tempdir().unwrap();
    let source = RgbaImage::from_fn(100, 100, |x, _| {
        if x < 50 {
            Rgba([0, 0, 0, 255])
        } else {
            Rgba([255, 255, 255, 255])
        }
    });
    let neutral = render_adjusted(dir.path(), "fine.png", &source, "fine-neutral.png", |r| r);
    // Neutral fine-rotate must be a bit-identical pass-through.
    let identity = render_adjusted(dir.path(), "fine.png", &source, "fine-identity.png", |r| {
        PhotoRecipe {
            fine_rotate: 0.0,
            ..r
        }
    });
    assert_eq!(neutral.as_raw(), identity.as_raw());

    let rotated = render_adjusted(dir.path(), "fine.png", &source, "fine-45.png", |r| {
        PhotoRecipe {
            fine_rotate: 45.0,
            ..r
        }
    });
    // Clockwise 45°: the black left half rotates up, so top-centre is
    // black and bottom-centre is white (edge-replicated corners aside).
    assert!(
        rotated.get_pixel(50, 12)[0] < 90,
        "top-centre {:?}",
        rotated.get_pixel(50, 12).0
    );
    assert!(
        rotated.get_pixel(50, 87)[0] > 165,
        "bottom-centre {:?}",
        rotated.get_pixel(50, 87).0
    );

    // Composition with a quarter turn: total rotation is 90+45 CW, so
    // the output's right-centre samples the source's top-left (black),
    // where the neutral quarter-turn render samples its top-right.
    let composed = render_adjusted(dir.path(), "fine.png", &source, "fine-quarter.png", |r| {
        PhotoRecipe {
            fine_rotate: 45.0,
            quarter_turns: 1,
            ..r
        }
    });
    let quarter_only = render_adjusted(dir.path(), "fine.png", &source, "quarter-only.png", |r| {
        PhotoRecipe {
            quarter_turns: 1,
            ..r
        }
    });
    assert!(
        composed.get_pixel(87, 50)[0] < 90,
        "composed right-centre {:?}",
        composed.get_pixel(87, 50).0
    );
    assert!(
        quarter_only.get_pixel(87, 50)[0] > 165,
        "quarter-only right-centre {:?}",
        quarter_only.get_pixel(87, 50).0
    );

    // Out-of-range angle rejected.
    let source_path = dir.path().join("fine.png");
    let output = dir.path().join("fine-invalid.png");
    assert!(photo_lab::render(
        source_path.to_str().unwrap(),
        output.to_str().unwrap(),
        PhotoRecipe {
            fine_rotate: 90.0,
            ..recipe()
        },
        PhotoFormat::Png,
        None
    )
    .is_err());
    assert!(!output.exists());
}

#[test]
fn perspective_vertical_converges_the_top_edge_and_neutral_is_identity() {
    let dir = tempfile::tempdir().unwrap();
    // White rectangle inset from all edges on black.
    let source = RgbaImage::from_fn(160, 120, |x, y| {
        if (40..120).contains(&x) && (20..100).contains(&y) {
            Rgba([255, 255, 255, 255])
        } else {
            Rgba([0, 0, 0, 255])
        }
    });
    let white_width = |image: &RgbaImage, y: u32| {
        (0..image.width()).filter(|x| image.get_pixel(*x, y)[0] > 200).count()
    };
    let neutral = render_adjusted(dir.path(), "persp.png", &source, "persp-neutral.png", |r| r);
    let keystone = render_adjusted(dir.path(), "persp.png", &source, "persp-up.png", |r| {
        PhotoRecipe {
            perspective_vertical: 1.0,
            ..r
        }
    });
    // Neutrally the rectangle is 80 px wide at both sample rows.
    assert_eq!(white_width(&neutral, 30), 80);
    assert_eq!(white_width(&neutral, 90), 80);
    // +vertical: verticals converge — near the top the rectangle is
    // measurably narrower than near the bottom.
    let top = white_width(&keystone, 34);
    let bottom = white_width(&keystone, 86);
    assert!(
        top + 8 < bottom,
        "top width {top} must converge vs bottom width {bottom}"
    );
}

#[test]
fn sharpen_increases_checker_amplitude_and_nr_reduces_variance() {
    let dir = tempfile::tempdir().unwrap();
    let checker = RgbaImage::from_fn(64, 64, |x, y| {
        let value = if (x + y) % 2 == 0 { 85 } else { 175 };
        Rgba([value, value, value, 255])
    });
    let amplitude = |image: &RgbaImage| {
        i16::from(image.get_pixel(21, 20)[0]) - i16::from(image.get_pixel(20, 20)[0])
    };
    let stddev = |image: &RgbaImage| {
        let values: Vec<f64> = image.pixels().map(|p| f64::from(p[0])).collect();
        let mean = values.iter().sum::<f64>() / values.len() as f64;
        (values.iter().map(|v| (v - mean).powi(2)).sum::<f64>() / values.len() as f64).sqrt()
    };
    let neutral = render_adjusted(dir.path(), "detail.png", &checker, "detail-neutral.png", |r| r);
    let sharpened = render_adjusted(dir.path(), "detail.png", &checker, "detail-sharp.png", |r| {
        PhotoRecipe {
            sharpen_amount: 2.0,
            sharpen_threshold: 0.0,
            ..r
        }
    });
    assert!(
        amplitude(&sharpened) > amplitude(&neutral) + 15,
        "sharpened amplitude {} vs neutral {}",
        amplitude(&sharpened),
        amplitude(&neutral)
    );
    // A high threshold gates the same edges off entirely.
    let gated = render_adjusted(dir.path(), "detail.png", &checker, "detail-gated.png", |r| {
        PhotoRecipe {
            sharpen_amount: 2.0,
            sharpen_threshold: 1.0,
            ..r
        }
    });
    assert_eq!(gated.as_raw(), neutral.as_raw());

    let denoised = render_adjusted(dir.path(), "detail.png", &checker, "detail-nr.png", |r| {
        PhotoRecipe {
            luminance_nr: 1.0,
            ..r
        }
    });
    assert!(
        stddev(&denoised) < stddev(&neutral) * 0.6,
        "NR stddev {} vs neutral {}",
        stddev(&denoised),
        stddev(&neutral)
    );

    // Colour NR blends 1px red/green chroma toward the local mean.
    // The pair is isoluminant under Rec.709 (pure red luma 0.2126;
    // green 148/255 encodes to ~0.297 linear × 0.7152 ≈ 0.2126), so
    // the neighbour gap is chroma, which colour NR replaces while
    // preserving luminance.
    let color_checker = RgbaImage::from_fn(64, 64, |x, _| {
        if x % 2 == 0 {
            Rgba([255, 0, 0, 255])
        } else {
            Rgba([0, 148, 0, 255])
        }
    });
    let neighbour_gap = |image: &RgbaImage| {
        let mut total = 0i32;
        for x in 0..63u32 {
            let a = image.get_pixel(x, 32).0;
            let b = image.get_pixel(x + 1, 32).0;
            for c in 0..3 {
                total += i32::from((i16::from(a[c]) - i16::from(b[c])).abs());
            }
        }
        total
    };
    let color_neutral =
        render_adjusted(dir.path(), "cnr.png", &color_checker, "cnr-neutral.png", |r| r);
    let color_nr = render_adjusted(dir.path(), "cnr.png", &color_checker, "cnr-on.png", |r| {
        PhotoRecipe {
            color_nr: 1.0,
            ..r
        }
    });
    assert!(
        neighbour_gap(&color_nr) < neighbour_gap(&color_neutral) / 2,
        "colour NR gap {} vs neutral {}",
        neighbour_gap(&color_nr),
        neighbour_gap(&color_neutral)
    );
}

#[test]
fn white_balance_and_mono_and_grading_apply_at_their_stages() {
    let dir = tempfile::tempdir().unwrap();
    let grey = RgbaImage::from_pixel(64, 64, Rgba([120, 120, 120, 255]));
    let warm = render_adjusted(dir.path(), "wb.png", &grey, "wb-warm.png", |r| {
        PhotoRecipe {
            temp: 1.0,
            ..r
        }
    });
    let warm_pixel = warm.get_pixel(32, 32).0;
    assert!(warm_pixel[0] > warm_pixel[2] + 15, "{warm_pixel:?}");
    let tinted = render_adjusted(dir.path(), "wb.png", &grey, "wb-tint.png", |r| {
        PhotoRecipe {
            tint: 1.0,
            ..r
        }
    });
    let tinted_pixel = tinted.get_pixel(32, 32).0;
    assert!(tinted_pixel[1] > tinted_pixel[0] + 8, "{tinted_pixel:?}");

    // Mono mixer: channels collapse to one luma, and boosting the red
    // weight brightens a pure-red pixel vs cutting it.
    let halves = RgbaImage::from_fn(64, 32, |x, _| {
        if x < 32 {
            Rgba([210, 30, 30, 255])
        } else {
            Rgba([30, 210, 30, 255])
        }
    });
    let mono = |name: &str, weights: [f32; 6]| {
        render_adjusted(dir.path(), "mono.png", &halves, name, |r| {
            PhotoRecipe {
                mono_enabled: true,
                mono_weights: weights,
                ..r
            }
        })
    };
    let mono_neutral = mono("mono-neutral.png", [0.0; 6]);
    let red_pixel = mono_neutral.get_pixel(16, 16).0;
    assert_eq!(red_pixel[0], red_pixel[1]);
    assert_eq!(red_pixel[1], red_pixel[2]);
    let boosted = mono("mono-red-up.png", [1.0, 0.0, 0.0, 0.0, 0.0, 0.0]);
    let cut = mono("mono-red-down.png", [-1.0, 0.0, 0.0, 0.0, 0.0, 0.0]);
    assert!(
        boosted.get_pixel(16, 16)[0] > cut.get_pixel(16, 16)[0] + 10,
        "red-up {:?} vs red-down {:?}",
        boosted.get_pixel(16, 16).0,
        cut.get_pixel(16, 16).0
    );

    // Grading wheels (sliders): a shadows red tint moves dark pixels
    // only; a highlights blue tint moves bright pixels only.
    let bands = RgbaImage::from_fn(60, 60, |_, y| {
        let value = [35u8, 120, 240][(y / 20) as usize];
        Rgba([value, value, value, 255])
    });
    let shadow_tint = render_adjusted(dir.path(), "grade.png", &bands, "grade-shadow.png", |r| {
        PhotoRecipe {
            grading: PhotoGrading {
                shadows: [1.0, 0.0, 0.0],
                ..Default::default()
            },
            ..r
        }
    });
    let dark = shadow_tint.get_pixel(30, 10).0;
    let bright = shadow_tint.get_pixel(30, 50).0;
    assert!(dark[0] > dark[1] + 8, "dark {dark:?}");
    assert_eq!(bright[0], bright[1]);
    let highlight_tint =
        render_adjusted(dir.path(), "grade.png", &bands, "grade-highlight.png", |r| {
            PhotoRecipe {
                grading: PhotoGrading {
                    highlights: [0.0, 0.0, 1.0],
                    ..Default::default()
                },
                ..r
            }
        });
    let bright = highlight_tint.get_pixel(30, 50).0;
    let dark = highlight_tint.get_pixel(30, 10).0;
    assert!(bright[2] > bright[0] + 8, "bright {bright:?}");
    assert_eq!(dark[0], dark[2]);
}

#[test]
fn png16_export_is_16_bit_tagged_srgb_and_legacy_json_defaults_neutral() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("depth.png");
    RgbaImage::from_fn(32, 32, |x, y| Rgba([(x * 8) as u8, (y * 8) as u8, 128, 255]))
        .save(&source)
        .unwrap();
    let output = dir.path().join("depth16.png");
    photo_lab::render(
        source.to_str().unwrap(),
        output.to_str().unwrap(),
        recipe(),
        PhotoFormat::Png16,
        None,
    )
    .unwrap();
    let decoded = image::open(&output).unwrap();
    assert!(matches!(decoded, image::DynamicImage::ImageRgba16(_)));
    assert_eq!(decoded.dimensions(), (32, 32));
    let bytes = std::fs::read(&output).unwrap();
    for chunk in [b"sRGB".as_slice(), b"gAMA".as_slice(), b"cHRM".as_slice()] {
        assert!(bytes.windows(4).any(|w| w == chunk), "missing {chunk:?}");
    }
    // The 8-bit PNG path stays 8-bit (and is tagged the same way).
    let output8 = dir.path().join("depth8.png");
    photo_lab::render(
        source.to_str().unwrap(),
        output8.to_str().unwrap(),
        recipe(),
        PhotoFormat::Png,
        None,
    )
    .unwrap();
    assert!(matches!(
        image::open(&output8).unwrap(),
        image::DynamicImage::ImageRgba8(_)
    ));
    assert!(std::fs::read(&output8)
        .unwrap()
        .windows(4)
        .any(|w| w == b"gAMA"));

    // Legacy JSON (none of the new keys) loads every new field neutral,
    // and a brush mask with strokes loads with its points intact.
    let legacy: PhotoRecipe = serde_json::from_value(serde_json::json!({
        "crop": {"left": 0.0, "top": 0.0, "width": 1.0, "height": 1.0},
        "quarter_turns": 0,
        "flip_horizontal": false,
        "flip_vertical": false,
        "exposure": 0.0,
        "contrast": 0.0,
        "saturation": 0.0,
        "warmth": 0.0,
        "masks": [{
            "shape": "brush", "center_x": 0.5, "center_y": 0.5, "size": 0.06,
            "angle": 0.0, "feather": 0.5, "exposure": 1.0, "opacity": 1.0,
            "strokes": [{"points": [[0.2, 0.3], [0.4, 0.3]]}, {"erase": true, "points": [[0.3, 0.3]]}]
        }]
    }))
    .unwrap();
    assert_eq!(legacy.fine_rotate, 0.0);
    assert_eq!(legacy.temp, 0.0);
    assert_eq!(legacy.sharpen_amount, 0.0);
    assert!(!legacy.mono_enabled);
    assert!(legacy.grading.is_neutral());
    assert_eq!(legacy.masks[0].strokes.len(), 2);
    assert!(legacy.masks[0].strokes[1].erase);
    assert_eq!(legacy.masks[0].strokes[0].points[1], [0.4, 0.3]);

    // Invalid new-field values are rejected without output.
    for invalid in [
        PhotoRecipe { temp: 2.0, ..recipe() },
        PhotoRecipe { tint: f32::NAN, ..recipe() },
        PhotoRecipe { sharpen_amount: 3.0, ..recipe() },
        PhotoRecipe { luminance_nr: -0.5, ..recipe() },
        PhotoRecipe { perspective_vertical: 1.5, ..recipe() },
        PhotoRecipe {
            mono_weights: [2.0, 0.0, 0.0, 0.0, 0.0, 0.0],
            ..recipe()
        },
        PhotoRecipe {
            grading: PhotoGrading {
                shadows: [0.0, 0.0, 2.0],
                ..Default::default()
            },
            ..recipe()
        },
    ] {
        let invalid_out = dir.path().join("invalid-new.png");
        assert!(photo_lab::render(
            source.to_str().unwrap(),
            invalid_out.to_str().unwrap(),
            invalid,
            PhotoFormat::Png,
            None
        )
        .is_err());
        assert!(!invalid_out.exists());
    }
}
