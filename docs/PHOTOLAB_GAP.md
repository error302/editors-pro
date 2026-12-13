# PhotoLab vs. pro photo editors — honest gap analysis

Question from the product owner: **can someone abandon Lightroom, Snapseed or another
editor and use Editors Pro instead, and what can we do better with AI?**

Method: every PhotoLab claim below was checked against the working tree
(`lib/features/photo_lab/**`, `engine/src/photo_lab.rs`, `engine/src/decoder/still_image.rs`,
`docs/EDITING_AUDIT.md`, `docs/PROGRESS.md`). Competitor capabilities are general product
knowledge, not repo-verifiable, and are stated conservatively. No feature is credited that
the code does not implement.

---

## 1. What PhotoLab does today

| Capability | What actually exists | Evidence |
|---|---|---|
| Tone | Exposure (-3..3), contrast, highlights, shadows, whites, blacks, vibrance, clarity, texture, vignette, grain. Edits are luminance-weighted deltas and heuristics, not true highlight reconstruction. | `photo_recipe.dart:625-774`; `photo_lab.rs:504-510`, `1447-1473`, `1477-1487`, `1528-1534` |
| Colour | Saturation, warmth, Temp/Tint (linear WB gains), vibrance. | `photo_recipe.dart:776-814`; `photo_lab.rs:300-306`, `1377-1385` |
| Curves / HSL | Master + R/G/B Catmull-Rom curves (max 8 points) and an 8-band HSL mixer (hue/sat/lum). | `photo_recipe.dart:419-616`; `photo_lab.rs:359-412`, `453-476`; `photo_editor_screen.dart:1274-1447` |
| Masks | Radial, linear and brush (paint + erase) masks, max 8. Per-mask exposure, opacity, contrast, saturation, warmth. Brush caps: 64 strokes / 200 points. Mask coordinates do not follow the straighten/perspective warp. | `photo_recipe.dart:157-302`, `816`; `photo_lab.rs:106-201`, `676-733`, `1060-1063`; `photo_editor_screen.dart:1523-1676` |
| Retouch | Clone spots only (max 12): tap a source, tap a target, soft-edge blend of copied pixels. No heal, content-aware fill, or patch synthesis. | `photo_recipe.dart:305-349`, `817`; `photo_lab.rs:948-991`; `photo_editor_screen.dart:980-999`, `1054-1107` |
| Crop / geometry | Crop rect, 90° turns, flips, fine straighten (-45..45), keystone perspective H/V. Ratio chips Original..9:16 plus freeform sliders. | `photo_recipe.dart:1-78`; `photo_lab.rs:579-640`, `1064-1113`; `photo_editor_screen.dart:1922-2061` |
| Detail | Unsharp sharpen (amount/radius/threshold) and luma/chroma NR built on box-blur grids. The code explicitly does not claim edge-aware NR. | `photo_recipe.dart:855-862`; `photo_lab.rs:1256-1473` (note at `1413-1416`) |
| B&W | Six-weight mono mixer (R/G/B/Y/C/M), normalized Rec.709 base. | `photo_recipe.dart:864-867`; `photo_lab.rs:316-330`, `1386-1393` |
| Grading | Three-zone (shadows/mid/highlights) RGB tints as grouped sliders. No wheels. | `photo_recipe.dart:869-873`; `photo_lab.rs:268-291`, `338-357`, `1400-1407`; `photo_editor_screen.dart:1485-1521` |
| Presets | 5 built-in looks, up to 50 saved, portable JSON import/export, per-look preview thumbnails. Presets capture 4 adjustments + curves + HSL + tone controls only. | `photo_look_store.dart:11-68`, `71-210`; `photo_editor_screen.dart:1678-1842`; documented gap `EDITING_AUDIT.md:95` |
| Batch | Apply a preset to a multi-selection; sync adjustments from a source photo (tone/WB/detail/B&W/grading/curves/HSL; geometry/masks stay per-photo) with progress and failure retention. | `photo_lab_screen.dart:120-309`; `photo_project_repository.dart:211-269` |
| RAW | Camera RAW (CR3/CR2/NEF/ARW/DNG/ORF/RW2/RAF/PEF) is accepted but edits the **embedded JPEG preview** only. No demosaic, no 14-bit data, no camera profile. Raw badge is honest in list and editor. | `still_image.rs:21-25`, `107-127`, `260-286`; `photo_lab.rs:922-929`, `1045-1048`; `photo_editor_screen.dart:431-446` |
| Export | JPEG q94, PNG-8, PNG-16. PNG gets normative sRGB/gAMA/cHRM chunks. Saved to the Gallery only; no size, quality, metadata, watermark or colour-space options. EXIF is dropped. | `photo_render_service.dart:16-28`, `66-86`; `photo_lab.rs:993-1032`, `1541-1639` |
| Histogram | 128-bin R/G/B + luma from the displayed preview, stride-sampled to 65k px, Rec.601, debounced, honest-empty on failure. | `photo_histogram.dart:1-96`; `photo_editor_screen.dart:171-216`, `2178-2227` |
| Library | One project folder per photo with `project.json`; search, All/Edited/RAW filters, grid/list, delete. No ratings, flags, keywords, albums or faces. | `photo_project_repository.dart:53-326`; `photo_lab_screen.dart:14`, `75-87`, `642-733` |
| Workflow | Non-destructive recipe, save/reopen, undo/redo (50 steps, in-memory), compare-original, auto tone. | `photo_editor_screen.dart:74-107`, `218-280`, `493-691`; `photo_auto_tone.dart:62-137` |
| AI | Local: rule-based prompt parser and histogram auto tone. Cloud: text-only OpenAI suggestion that returns four slider values; the photo is never sent; consent dialog before the request. | `photo_edit_plan.dart:84-111`; `openai_photo_suggestions.dart:37-91`; `openai_edit_client.dart:95-204`; `photo_editor_screen.dart:330-408` |

Engine limits and pipeline facts that matter for the verdict:

- Source cap is **24 MP** (`MAX_PHOTO_PIXELS`, `photo_lab.rs:8`); masks 8, clone spots 12.
- Editing preview is capped at **960 px** (`photo_render_service.dart:46`), thumbnails 512.
- The render path decodes the source to **8-bit RGBA** (embedded RAW preview or JPEG) and
  upcasts to 16-bit for math (`photo_lab.rs:1045-1048`, `1116`). PNG-16 in and out is the
  only true high-bit-depth path. 16-bit output does not recover data an 8-bit input lost.
- Rendering is **single-threaded** (rayon is an engine dependency, `engine/Cargo.toml:35`,
  but `photo_lab.rs` never uses it) and **re-decodes the whole file on every preview**
  (`photo_render_service.dart:88-114`; `photo_lab.rs:1045-1048`). For RAW that re-reads the
  entire file, up to 256 MB, per slider move (`still_image.rs:266`).

---

## 2. Where it already replaces X

**Snapseed (free, Google) — replaces for many users, not all.**
PhotoLab matches or beats Snapseed on the core colour workflow: per-channel curves, a real
8-band HSL mixer, radial/linear/brush masks with four adjustment types, 16-bit PNG export,
non-destructive project saving, presets and batch. Snapseed still wins on healing quality
(its patch-style heal is far better than 12 translated clone spots), selective control-point
masks, one-tap creative looks, text, frames, double exposure and expand. A user who wants
"fix this JPEG and save a copy" can switch; a user who wants Snapseed's quick creative
toolbox cannot fully.

**Lightroom (mobile + Classic) — does not replace.**
For casual JPEG colour work PhotoLab is usable, but Lightroom's core reasons to exist are
untouched: true RAW demosaic with camera profiles, catalog/DAM, AI masks, generative remove,
denoise/super-resolution, lens profiles, HDR/pano merge, colour management and soft proofing,
print and cloud sync. Nothing in PhotoLab handles a shoot, only a photo.

**Darkroom (iOS/macOS) — does not replace, and does not compete on those platforms.**
Darkroom has full RAW/ProRAW, depth-aware masks, iCloud sync and a mature non-destructive
library. On Apple platforms Darkroom wins; on Android and Windows, where Darkroom does not
run, Editors Pro is the one that is present at all.

**Polarr (cross-platform) — does not replace.**
Polarr offers RAW via a camera pipeline, layers, luminance/colour/depth masks, watermarking,
batch, and several AI features. PhotoLab's colour engine is comparable for JPEG, but the RAW,
layers and output options are missing.

**Apple Photos — does not replace as a library; replaces for basic edits.**
Apple Photos is a system DAM with full RAW decode, faces/people, Memories, iCloud, AI Clean Up
/ Extend, print and HDR/P3 display. PhotoLab is a better *editor* of a single JPEG on the
colour side, but it is not a library and cannot replace the Photos app as a home for a
library.

Summary: **it is a credible Snapseed replacement for many users and a credible "edit one
JPEG properly" tool everywhere, but it is not yet a Lightroom, Darkroom, Polarr or Apple
Photos replacement.**

---

## 3. Where it cannot replace them yet

Ranked by how much each blocks abandonment of a leading editor:

1. **True RAW demosaic + camera colour science (P0 blocker).** Only the embedded JPEG
   preview is edited (`still_image.rs:107-127`). No 12/14-bit pipeline, no camera profile,
   no highlight recovery. Anyone shooting RAW stays in Lightroom/Darkroom/Polarr. This is
   the single biggest gap.
2. **Catalog / DAM and durable history (P0 blocker).** The "library" is folders with
   `project.json` (`photo_project_repository.dart:53-326`): no ratings, flags, keywords,
   albums, smart collections, faces, stacks, or cloud sync. Undo is 50 in-memory steps
   (`photo_editor_screen.dart:254-258`), not a persistent history.
3. **Colour management (P0/P1).** No input ICC, no Display-P3 output, no soft proofing.
   The pipeline is sRGB 8-bit (`COLOUR_PIPELINE.md:26-30`, `49-51`); P3 tagging is explicitly
   deferred (`photo_lab.rs:993-1001`). Colour-critical work (print, wide gamut) cannot be
   trusted.
4. **AI masks (P1).** Masks are manual radial/linear/brush only (`photo_recipe.dart:80`,
   `photo_lab.rs:71-77`). No subject, sky, face, object or depth masks, which Lightroom,
   Polarr and Apple Photos all have.
5. **Healing/removal quality (P1).** Clone-only copy with a soft edge
   (`photo_lab.rs:948-991`). No content-aware fill, no generative remove, no object removal.
6. **Lens corrections in PhotoLab (P1).** The engine already has Brown-Conrady distortion,
   CA and vignette profiles (`engine/src/effects/lens_correction.rs:1-145`, 8 built-ins) but
   PhotoLab never calls them. Also no camera/lens auto-detect (EXIF is read only for
   orientation, `still_image.rs:150`).
7. **High-bit-depth / wide-gamut pipeline and HDR output (P1).** Decode is 8-bit
   (`photo_lab.rs:1116`); no HDR merge, tone mapping or Ultra HDR.
8. **Merge/stack tools (P1/P2).** No HDR merge, panorama, focus stacking, long-exposure
   stacking or super-resolution.
9. **Output options (P1).** Gallery-only export, no resize, quality, metadata preservation,
   watermark, file naming, colour-space choice or export presets
   (`photo_render_service.dart:16-28`, `66-86`).
10. **Print / soft proof / book / slideshow (P2).** Nothing exists.
11. **Performance on large files (P1).** 24 MP cap (`photo_lab.rs:8`), single-threaded
    render, full re-decode per preview (`photo_render_service.dart:88-114`), no proxy/smart
    preview cache. This is what a 45-100 MP workflow feels like at once.
12. **Mask/warp registration (P2).** Masks stay in original framing and ignore the warp
    (`photo_lab.rs:1060-1063`), so straighten/perspective plus masks can drift.
13. **Preset completeness (P2).** Presets miss WB, detail, mono and grading
    (`EDITING_AUDIT.md:95`).
14. **Creative extras (P2).** No text, frames, double exposure, face/portrait tools,
    creative filter packs.

---

## 4. AI advantage

The strategic opening is **offline-first AI that premium apps meter as cloud credits**, plus
**consent-gated cloud** for the heavy generative work. Today the app has no on-device ML
runtime (no tflite/onnx dependency in `pubspec.yaml`), so "offline AI" is heuristics
(`photo_auto_tone.dart`, `photo_edit_plan.dart`) until one is added. That runtime is the
prerequisite for the items below, not a detail.

### (a) Offline, on-device

- **Semantic masks (subject / sky / face / object).** Unlocks one-tap professional masking
  instead of painting. Feasibility: **M-L** (small segmentation model + runtime). Hooks:
  extend `PhotoMaskShape` and `PhotoMask` (`photo_recipe.dart:80-302`,
  `photo_lab.rs:71-201`); reuse the dense weight grid and `sample_grid` from `BrushField`
  (`photo_lab.rs:669-733`); UI entry in `_addMask` (`photo_editor_screen.dart:1656-1670`).
- **Learned denoise / detail-aware sharpening.** Beats the box-blur NR the code admits is not
  edge-aware (`photo_lab.rs:1413-1416`). Feasibility: **M** for a small model, **L** for
  competitive quality. Hooks: the blur-grid pre-pass and `adjust` detail stage
  (`photo_lab.rs:1273-1473`), recipe fields `luminance_nr`/`color_nr`/`sharpen_*`.
- **Auto tone / auto white balance that is scene-aware.** Already histogram-based
  (`photo_auto_tone.dart:62-137`); extend with EXIF + scene classifier for smarter output.
  Feasibility: **S**. Hooks: `computePhotoAutoTone`, `_autoTone` (`photo_editor_screen.dart:222-252`).
- **Auto-straighten / horizon + auto perspective.** Unlocks one-tap geometry. Feasibility:
  **S-M**. Hooks: existing `fineRotate` / `perspective*` fields and warp stage
  (`photo_lab.rs:579-640`).
- **Auto-cull / best-of-burst / eyes-open.** Unlocks culling a shoot without a cloud round
  trip, which Lightroom charges for/automates in the cloud. Feasibility: **M-L** (face +
  sharpness metrics). Hooks: `photo_lab_screen.dart` library list and
  `photo_project_repository.dart` metadata; store derived scores beside `project.json`.
- **Face grouping / people search in the library.** Feasibility: **L** (face detect +
  embeddings + index). Hooks: library filters (`photo_lab_screen.dart:75-87`) and the project
  record (`photo_project_repository.dart:300-326`).
- **Sky-aware grading / relight / portrait-aware B&W.** Reuses segmentation + existing
  grading and mono mixers (`photo_lab.rs:316-357`). Feasibility: **M**.
- **Lens-profile auto-detect from EXIF.** Not ML but a cheap win that reuses the existing
  `lens_correction` module. Feasibility: **S-M**.
- **Guided-filter clarity/texture.** No ML needed; a better local-contrast operator.
  Feasibility: **S**. Hook: `box_blur_grid` (`photo_lab.rs:515-543`).
- **On-device object removal (small inpainting model).** Feasibility: **L**; hook
  `apply_clone_spots` (`photo_lab.rs:948-991`) and the retouch UI.

### (b) Consent-gated cloud

- **Generative fill / expand (outpainting).** Unlocks content-aware removal, expand, sky
  replacement. Feasibility: **M** (API work) once consent UX exists. Hooks:
  `openai_edit_client.dart` (currently text-only Responses API), the consent dialog and mode
  gate in `_suggest` (`photo_editor_screen.dart:330-361`,
  `ai_providers.dart:8-18`), and a new recipe step consumed by `photo_lab.rs`.
- **Heavy upscale / denoise / deblur.** Feasibility: **M-L**; hooks: export path
  (`photo_render_service.dart:66-86`) as a post-render step.
- **AI curation/captioning/keywording for the library.** Feasibility: **M**; hooks: project
  metadata and library search. Requires a vision-capable model, not the current text-only plan.
- **Cloud RAW demosaic as a stopgap.** Instead of shipping a full RAW pipeline first, send
  the RAW for demosaic when the user consents. Feasibility: **M-L**; hooks: `still_image.rs`
  RAW path and the consent/mode gate. It is a compromise, not the P0 fix.

Feature request from the owner's framing: the honest "AI advantage" today is
**privacy plus offline heuristics** (the photo never leaves the device for the existing
suggestion feature, `openai_photo_suggestions.dart:52-58`), and the *potential* advantage is
**on-device semantic AI without a subscription credit meter**. That potential is unrealized
until an on-device model runtime exists.

---

## 5. Prioritized roadmap

| Pri | Item | Why | Impact | Effort | Offline-native |
|---|---|---|---|---|---|
| P0 | True RAW demosaic + camera profiles | Without it, every RAW shooter stays elsewhere | Very high | L | Yes |
| P0 | Persistent edit history + richer library metadata (ratings, flags, keywords, albums) | Turns "a photo editor" into a workflow; protects work | High | M | Yes |
| P0 | Proxy/smart-preview cache + multithreaded render, raise 24 MP cap | Slider lag and file caps are felt immediately | High | M | Yes |
| P1 | Input ICC + Display-P3 output + soft proof | Colour-critical work cannot be trusted | High | M | Yes |
| P1 | Wire existing lens correction into PhotoLab + EXIF lens detect | Engine already has the math; big perceived-quality win | High | S-M | Yes |
| P1 | On-device semantic masking (subject/sky/face) | Table-stakes AI in Lightroom/Polarr/Photos | Very high | M-L | Yes |
| P1 | Content-aware heal/remove (start with patch-based, then learned) | Current clone-only retouch is the weakest tool | High | M-L | Yes |
| P1 | Export options: resize, quality, metadata, watermark, colour space, presets | Pro output path | Medium | S-M | Yes |
| P1 | 16-bit/float pipeline end-to-end, HDR merge | Recovers highlights the 8-bit path loses | Medium | L | Yes |
| P2 | Panorama / focus stack / long-exposure stack | Common Lightroom workflows | Medium | M | Yes |
| P2 | Auto-cull + face grouping | Offline AI Lightroom meters | Medium | M-L | Yes |
| P2 | Preset completeness (WB/detail/mono/grading) | Known gap; batches already carry them | Low | S | Yes |
| P2 | Mask/warp registration, mask reorder/invert | Correctness polish | Low | S-M | Yes |
| P2 | Creative extras (text, frames, double exposure) | Competes with Snapseed's fun factor | Low | M | Yes |
| P2 | Generative fill/expand, heavy upscale (cloud, consent-gated) | What premium apps charge for | Medium | M | No (consent) |
| P2 | Print / soft proof / book | Completes a pro workflow | Low | L | Yes |

**Bottom line.** Today PhotoLab is a capable JPEG editor with a real colour engine, presets,
batch and a privacy-preserving AI hint. It can replace Snapseed for many users. It cannot
replace Lightroom, Darkroom, Polarr or Apple Photos until RAW, catalog/history, colour
management and AI masks land. The AI opportunity is to own the *offline, on-device*
version of what the leaders meter as cloud credits, which starts by adding an on-device
model runtime.
