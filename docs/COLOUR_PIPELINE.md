# Editors Pro — Colour Pipeline

**Status** Documents the current implementation and the intended order. Items
marked *(planned)* are not implemented yet.

## Processing order (current)

1. **Decode** source media to RGBA frames (FFmpeg / MediaCodec), one layer per
   visible clip at the playhead (`engine/src/api/mod.rs::get_frame`).
2. **Per-clip effect chain** in effect `order`
   (`engine/src/renderer/mod.rs::prepare_video_layer` →
   `EffectsPipeline::apply`). Filter effects (brightness, contrast, saturation,
   hue, temperature, optics, analog, digital, light, creative) run here.
3. **Fit to canvas** (`fit_to_canvas`), then **keyframe transform**
   (position, scale, rotation) and **opacity**.
4. **Layer compositing** bottom-to-top onto the project canvas with
   straight-alpha blending (`compose_canvas_layers`).
5. **Active LUT** *(applied in `get_frame` when set)* with intensity.
6. **Encode** the composed RGBA frame (preview shows it; export writes it).

Audio is mixed independently: sources → envelope/EQ/pan → ducking → mix →
meters; the master fader is applied at playback.

## Colour spaces

- Working space is 8-bit RGBA (sRGB primaries) through the CPU effect path.
- Linear-light conversion exists for the PhotoLab exposure/tonemap math
  (`engine/src/effects/color_space.rs`), not yet for the video effect chain.
- *(planned)* Explicit source → working → display transform with an input
  colour-space declaration per asset, and HDR tone mapping on output.

## LUT policy

- **Technical LUTs** transform a known camera encoding (e.g. Log) into a
  working or display space. They must only be applied to footage actually shot
  in that encoding; applying S-Log3 to Rec.709 footage is a documented mistake.
- **Creative LUTs** are artistic looks, applied after technical conversion.
- Imported `.cube` files are validated (size, dimensions, numeric range) before
  use; missing LUTs are reported and never silently skipped.
- Manufacturer LUTs are imported by the user; Editors Pro does not
  redistribute third-party LUT assets.

## Looks and grading

- Looks are filter-effect groups tagged `look:` with `__look_intensity`.
  Replacing a look preserves manual adjustments.
- Colour Studio *(planned)*: exposure, contrast, highlights/shadows/whites/
  blacks, temperature/tint, saturation/vibrance, curves, HSL, lift-gamma-gain,
  colour wheels and shot matching, plus histogram / waveform / parade /
  vectorscope computed from real frame data.

## Scopes

`engine/src/analysis/scopes.rs` computes waveform, vectorscope and histogram
from actual frame data and is exposed through the bridge. They must never be
decorative.

## Guardrails

- Preview and export share one effect path; a Flutter colour overlay is never
  counted as an effect.
- Presets are original transformations, not copies of proprietary film stocks.
- Presets are tuned against varied footage and reviewed for crushed blacks,
  clipped highlights and unnatural skin tones.
