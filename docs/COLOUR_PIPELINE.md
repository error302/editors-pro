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

## Matrix/range policy (decode → proxy → preview → scopes → export)

Implemented in `engine/src/decoder/color_scaler.rs`, the single
definition every scaler follows. A raw libswscale `sws_getContext`
always assumes BT.601 limited-range (see `libswscale/utils.c`
`sws_init_single_context`), so without this policy tagged BT.709 or
full-range sources decoded with the wrong matrix.

- **Decode (YUV→RGBA):** honour the decoded frame's colour-space and
  colour-range tags (BT.709 / BT.2020 / SMPTE 240, JPEG/full vs
  MPEG/limited, `YUVJ*` formats imply full). Untagged sources fall
  back to height>576 → BT.709, else BT.601; limited range.
- **Proxy (YUV→YUV):** preserve the source matrix/range, tagged on
  the proxy bitstream, so preview decodes proxies with the same
  coefficients export uses on originals. Proxies generated before
  this policy are untagged and keep the old guessed decode until
  regenerated.
- **Preview:** PNG (paused) and JPEG (playback/thumbnails) carry
  plain sRGB-encoded RGBA with no ICC/gamma chunk; Flutter displays
  them as sRGB. No gamma conversion anywhere in the chain.
- **Scopes:** full-range BT.709 luma/chroma computed from the same
  working RGBA (`engine/src/analysis/scopes.rs`).
- **Export (RGBA→YUV420P):** BT.709 limited-range, from both the
  swscale path (`sws_setColorspaceDetails` pinned) and the scalar
  fallback (`convert_rgba_to_yuv420p`, same coefficients). The
  encoder context and frames are tagged BT.709/MPEG (primaries and
  transfer BT.709 on frames) so the bitstream declares the matrix
  the pixels were encoded with.

Not handled (device confirmation needed): BT.2020 primaries are
matrix-converted but not gamut-converted to sRGB primaries by
libswscale's coefficient tables, and HDR (PQ/HLG) sources are not
tone-mapped. SDR BT.709 phone footage — the common case — is exact.

## Resolution and scaling policy

- **Playback preview:** long-edge cap derived from the measured
  viewport size × devicePixelRatio, clamped 720..1280
  (`previewLongEdgeForDisplay` in `preview_viewport.dart`), instead
  of a hard 720. Paused/seeked frames are full-canvas PNGs.
- **Downscaling:** anti-aliased staged resize
  (`resize_rgba_antialiased`): repeated 2×2 box prefilter while the
  ratio is >=1.5x, then centre-aligned bilinear. Used by the
  compositor's canvas fitting + export resize (shared
  preview==export path), preview JPEG encode, filmstrip tiles and
  effect thumbnails. Proxy transcode uses swscale `AREA`.
  Same-size decode/export colour conversions keep bilinear
  (scaling flags are irrelevant at 1:1).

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
