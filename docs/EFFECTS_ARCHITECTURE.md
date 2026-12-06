# Editors Pro — Effects Architecture

**Status** Active. Describes the canonical effect path shared by preview, export,
thumbnails and serialization.

## One processing path

Every effect is a native Rust `Effect` on a clip:

```
Flutter Effect Studio
  └─ EditorNotifier.addEffect / setEffectParameter / setFilterLook
       └─ bridge_api → ffi_dispatch
            └─ EditorsProEngine (clip.effects: Vec<Effect>)
                 ├─ Preview:  renderer.prepare_video_layer → EffectsPipeline::apply
                 └─ Export:   same EffectsPipeline (shared compositor)
```

- `engine/src/effects/filters.rs` owns the filter catalog (`FilterType`),
  parameter schemas and pixel implementations.
- `engine/src/effects/mod.rs` (`EffectsPipeline`) applies enabled effects in
  `order`, skipping disabled ones and zero-intensity looks.
- Flutter never renders an effect as an overlay. It only edits the native
  effect chain and displays the native preview.
- Looks are ordinary filter effects whose id starts with `look:`; membership
  is explicit (`is_look_effect`), never inferred from a name.

## Effect definition fields

The current registry (`FilterType`) declares, per effect:

| Field | Where |
| --- | --- |
| Stable identifier | `FilterType` enum variant (serialized `snake_case`) |
| Display name | `FilterType::display_name` |
| Category | `FilterType::category` (Adjust, Color, Stylize, Optics, Analog, Camera, Digital, Light, Creative) |
| Icon key | `FilterType::icon` |
| Parameter schema, defaults, min/max, step | `FilterType::default_parameters` |
| Preview + export renderer | `FilterType::apply_to_frame` (single implementation) |
| Determinism | Hash-based noise (`noise01`) instead of RNG state |

`EffectParameter` carries `name`, `display_name`, `value`, `min_value`,
`max_value`, `default_value`, `step`. The same schema is serialized into the
project and returned by `get_filter_catalog` / `get_clip_effects`.

## Current filter set (21)

Adjust: Brightness, Contrast, Saturation.
Color: Hue, Temperature.
Stylize: Grayscale, Sepia, Invert, Vignette, Blur, Sharpen, Posterize.
Optics: Halation, Chromatic Aberration, Tilt Shift.
Analog: Film Grain.
Digital: VHS, Glitch.
Light: Light Leak.
Creative: Duotone, Bleach Bypass.

Plus Chroma Key (keying), appended by `get_filter_catalog`.

## Looks

`FilterPreset::built_in_presets()` composes filters with parameter overrides.
`to_effects_with_intensity` scales each override toward its neutral value,
stamps `__look_intensity`, and prefixes ids with `look:<preset>:<uuid>` so a
look can be replaced as one unit without disturbing manual adjustments.

## Rules for adding an effect

1. Add the enum variant and every match arm (`display_name`, `category`,
   `icon`, `default_parameters`, `apply_to_frame`, `all_filters`).
2. Keep the implementation deterministic and alpha-preserving.
3. Add a test asserting the effect changes pixels and is deterministic.
4. Add a look preset only if it composes existing filters meaningfully.
5. Do not count an effect as done until it renders in preview and export.

## Known gaps

- No per-effect thumbnail renderer yet; the catalog is text-first.
- Categories are only partially exposed to Flutter.
- Reordering the effect stack is available in the engine (`order`) but has no
  UI yet.
