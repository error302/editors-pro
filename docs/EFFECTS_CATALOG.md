# Editors Pro — Effects Catalog

**Status** What the engine implements today. An effect is listed only when it
has a real pixel implementation and a deterministic test.

## Filters (21 + keying)

| Effect | Category | Parameters (default) |
| --- | --- | --- |
| Brightness | Color | brightness (0, −1…1) |
| Contrast | Color | contrast (0, −1…1) |
| Saturation | Color | saturation (1, 0…3) |
| Hue | Color | hue (−180…180°) |
| Temperature | Color | temperature (0, −1…1) |
| Grayscale | Stylize | intensity (1) |
| Sepia | Stylize | intensity (1) |
| Invert | Stylize | — |
| Vignette | Stylize | intensity (0.5), radius (0.5) |
| Posterize | Stylize | levels (6, 2…16) |
| Blur | Detail | blur radius (0…20) |
| Sharpen | Detail | sharpness (0…2) |
| Halation | Optics | threshold (0.65), radius (8), intensity (0.5) |
| Chromatic Aberration | Optics | aberration (0.4, 0…2) |
| Tilt Shift | Optics | blur (0.5), focus (0.5) |
| Film Grain | Analog | grain (0.35), grain size (1.5) |
| VHS | Digital | vhs (0.5) |
| Glitch | Digital | glitch (0.4) |
| Light Leak | Light | intensity (0.5), color (0.2) |
| Duotone | Creative | amount (1), palette (0.25) |
| Bleach Bypass | Creative | bleach (0.6) |
| Chroma Key | Keying | chroma-key configuration |

## Looks (16)

Clean, Cinematic, Vintage, Dramatic, Cool, Warm, Noir, Soft Film, Neon Nights,
VHS '89, Dreamscape, Bleach, Miniature, Datamosh, Film Stock.

## Planned (not implemented)

Camera movement (handheld/impact shake, crash zoom, whip pan), motion blur and
trails, anamorphic flare, bokeh, dust/rain/snow/sparks, double exposure,
kaleidoscope, selective colour, frame echo, displacement, CRT distortion.

These will be added only with a real renderer implementation, parameters and a
regression test. Time-dependent effects will use deterministic seeds derived
from the timeline timestamp so preview and export match.
