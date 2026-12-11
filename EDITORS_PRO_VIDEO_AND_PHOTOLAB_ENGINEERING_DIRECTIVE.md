# EDITORS PRO — PROFESSIONAL VIDEO EDITOR & PHOTOLAB
## Binding implementation supplement: cinematic video, Lightroom-class photo development, and real creative previews

**Product:** Editors Pro · Nurheli Solutions  
**Repository:** https://github.com/error302/editors-pro  
**Target:** Existing Android application; preserve Flutter + Rust + FFmpeg/GPU architecture after verifying actual implementation.  
**Companion specification:** `EDITORS_PRO_MASTER_PLAN.md` (sections 4.4, 6–11, 13–19, 25–27 in particular).  
**Prepared:** 2026-12-11  
**Purpose:** Deliver a complete, polished editing experience, not a feature demonstration. This supplement deepens editing and resource quality requirements. It does not supersede unrelated billing, account, AI, publishing, security or release directives.

> **Agent directive:** Read the master plan and this supplement in full. Audit actual code and the running application before editing. Preserve existing projects, formats, features and uncommitted changes. Implement the highest-priority incomplete vertical slice, verify it end to end, and continue. Do not stop at a plan, mockup, UI-only widget or a list of potential filters. Do not claim equivalence to Lightroom, CapCut or a professional desktop editor until measured. No paid hosting, cloud rendering or new paid dependencies without explicit owner approval.

## 1. Product vision and non-negotiable definition of done

Editors Pro has two first-class editing experiences: **Video Studio** for filmmakers and videographers, and **PhotoLab** for photographers. Both must feel like parts of the same premium product, but PhotoLab must never be a video timeline with a still image inside it. Beginners can achieve attractive results with a few taps; professionals can control the actual processing parameters, colour spaces, masks, curves, audio and export. Preserve Quick Edit and Pro Studio entry points if they already exist; both must use the same authoritative project semantics.

Competitive references are workflow targets, not assets to copy: Lightroom mobile for nondestructive photo development, photo profiles, masking, optics, HDR, presets and batch editing; DaVinci Resolve for scopes and grading; CapCut and VN for quick resource discovery, transitions and editing speed; Final Cut for media-first organization. Editors Pro must use its own branding, original resources, and verified licences. Do not import proprietary preset names, shaders, fonts, screenshots or effects as application assets.

A feature is complete only when a user can discover it, understand it, apply it to appropriate media, see an accurate preview, change its parameters, undo/redo it, save and reopen a project, and export the correct result. The UI must report unsupported inputs or hardware honestly. A successful API call, a pretty card, a compile, or a passing mock test alone is not completion.

## 2. Phase zero — verify the existing project

Inspect actual branch and commit, working tree, `AGENTS.md`, project docs, Flutter routes/state, Rust crates, FFI interfaces, GPU code, FFmpeg build configuration, existing project schema and effect registry. Build and run current tests; record command, result, date and commit. Identify which filters/codecs/accelerators are actually compiled and available on Android, not merely listed in upstream documentation. Identify source metadata handling, timebase, audio mixing, preview and export paths, and how photo operations are currently stored. Check actual screenshots of Video Studio, PhotoLab, Effects, LUTs, export and every professional inspector. Reproduce the earlier Effects-page failure (only intensity controls visible; important tools hidden by scrolling) if still present. Trace from UI selection to native processing to exported pixels or audio. Record causes, not assumptions.

Create `docs/EDITING_AUDIT.md` with a capability matrix: resource/tool, route, native implementation, preview path, export path, persistence, existing tests, actual device evidence, known bugs, priority. Distinguish missing, incomplete, implemented, automated-tested, device-verified and hardware-blocked. Preserve existing user changes and working implementations. Avoid parallel competing engines. If a new native dependency is necessary (e.g. RAW decoder), document alternatives, licence, ABI support, packaging size and why current architecture cannot meet the need. Treat all dimensions and targets below as proposed implementation contracts, not claims about current app performance.

## 3. Visual system — binding workspace rules

Keep Editors Pro's existing logo and blue identity. Use dark neutral editing surfaces to avoid tinting perceived image colour. Do not rebrand with neon cyan or copy iOS system fonts. Adopt the master plan's licensed Inter or equivalent, high contrast, compact grouped controls and restrained glass navigation. Primary background `#0B0C0F`; panels `#16181D`; elevated `#24272E`; text `#F5F5F7`; secondary `#989DA8`; Editors Blue `#328BFF`. Use neutral checkerboard for alpha, black/neutral grey canvas surrounds selectable by user. Status colours are not photo adjustment colours.

- Ordinary screen margins 16 dp; compact inspector spacing 8–12 dp; section gaps 12–20 dp. Cards radius 12–16; sheet radius 24–28; toolbar radius 12–16. Thin separators, not heavy outlined boxes. Avoid gradient backgrounds in grading tools; use colour gradients only to explain colour parameters.
- Workspace title 16–18 sp; panel section title 14–16; row label 12–14; metadata 11–12 where readable; numeric values tabular. Avoid oversized headlines in editing workspaces. Use consistent line icons with tooltips and accessible names. Minimum ordinary touch target approximately 48 dp even for smaller icons; precision graph handles can have expanded hit regions.
- Use a compact top bar, an unobstructed media preview, and one contextual inspector. Do not stack redundant permanent toolbars. In video, retain the timeline and playback row; in PhotoLab, retain image zoom and compare. Sheets expand rather than permanently obscure content. Use SafeArea, insets, keyboard-aware sizing, dynamic text scale, Android back handling, reduced motion and TalkBack. No fake iPhone notch/status bar.
- Prefer spring-like sheet transitions and short 150–250 ms interactions (tune on device), haptic feedback on meaningful events only, and opaque fallback for slow GPUs/reduced transparency. Do not animate blur over decoded video every frame. Use bounded blur on static navigation only. Do not hide critical tools in an undiscoverable horizontal strip; use labelled categories and All Tools search.

### 3.1 Video Studio — phone wireframe (structural, not fake screenshot)

```text
┌──────────────────────────────────────┐
│ ‹  Project title     ↶  ↷   Export  │  48–56 dp app bar
├──────────────────────────────────────┤
│                                      │
│         CONTENT PREVIEW              │  fit actual aspect ratio
│       (neutral canvas border)        │  handles only in edit mode
│  9:16                       Expand  │
├──────────────────────────────────────┤
│ 00:12.040   |‹   ▶   ›|   00:27.950 │  compact playback + timecode
├──────────────────────────────────────┤
│       00:00     00:04      00:08    │  ruler + markers
│ V1 │ [real thumbnails][clip B]      │
│ T1 │       [Title layer ◇]          │  ◇ = actual keyframe
│ A1 │ [waveform voice][wave music]   │
│    │             │ playhead         │
├──────────────────────────────────────┤
│ Edit  Audio  Colour  Effects  Tools │  context-aware categories
└──────────────────────────────────────┘
```

On a roughly 393 × 850 logical-pixel phone, use remaining height after insets: initially allocate about 45–52% of flexible editor body to preview and 32–40% to timeline; remaining height to playback and compact controls. These are flexible ratios, not hardcoded device dimensions. When inspector opens, reduce preview or timeline proportionately, show a minimum usable timeline with playhead and selected track, preserve transport. When space is too small, allow a deliberate full-screen inspector and a clear return-to-editor action. Drag divider to resize preview/timeline; restore chosen ratio on reopen. Full-screen preview hides editor chrome with an obvious exit. In landscape/tablet, use a left media/asset pane if space allows, central preview/timeline and right 280–360 dp inspector (adaptive). Collapse side panels on narrower layouts. Keep track headers aligned while timeline scrolls horizontally.

### 3.2 PhotoLab — photo library and detail view

Library is a real photo catalog, not a secondary tool hidden inside New Video. Provide Albums, All Photos, Recently Edited, Favorites, ratings/flags and imported RAW filter; search by filename/date/camera where local metadata exists. Use an adaptive 3-column gallery on ordinary phones, 2 on narrow screens, 4+ on tablets, with thumbnail crop only (never crop exported photo). Tap opens detail; long press enters batch selection. Keep photo counts, actual RAW badges, edited badges, metadata, sort and selection accessible. Add import action from Android Photo Picker/SAF; add album, duplicate edit version, remove from catalog without deleting original, and explicit source deletion only when authorized. Use local index and privacy-safe metadata. No mandatory account.

```text
┌──────────────────────────────────────┐
│ ‹  IMG_0428.DNG     ↶  ↷    Export  │
│ RAW • 24 MP        Versions    ⋯    │  compact optional info
├──────────────────────────────────────┤
│   [optional real RGB histogram]     │  toggle / clipping controls
│                                      │
│        FULL PHOTO PREVIEW            │  pinch zoom / pan / 1:1
│        actual edited image           │
│                                      │
│    Original / Edited      Fit  100% │
├──────────────────────────────────────┤
│ Presets  Crop  Light  Colour  Masks │  top-level categories
│         ↑ More / All Tools          │
├──────────────────────────────────────┤
│ LIGHT                          Reset │
│ Exposure      ───●────       +0.35EV │  real live adjustment
│ Contrast      ───●────          +12  │
│ Highlights    ─●──────          -38  │
│ Shadows       ─────●──          +24  │
│ Whites        ───●────           +5  │
│ Blacks        ──●─────           -8  │
│         [Tone Curve ▸]               │
└──────────────────────────────────────┘
```

When no inspector is open, photo preview dominates (roughly 65–75% of flexible content); expanded inspector occupies the lower 35–55% while leaving a useful image view. Use one row of top categories and All Tools, not separate permanent tabs for every slider. Opening Light, Colour, Detail, Effects, Optics, Geometry, Blur, Masking, Retouch or Layers swaps the same sheet. On tablet/landscape, pin inspector right and retain a large preview. Optional thumbnail filmstrip supports previous/next photo without losing current edits. Maintain zoom when switching categories. Fit button recentres; 100% means source-pixel inspection with appropriate device scaling. Compare supports hold-to-original, split-view draggable divider, side-by-side where space allows, and compare to selected saved version. Original comparison bypasses creative edits without accidentally changing stored source. Never use a stock image as the current photo preview.

### 3.3 Creative Library — same design for photos and video

```text
┌──────────────────────────────────────┐
│ ─────────     Creative Library   ×  │
│ 🔍 Search name, mood, tag…            │
│ Filters | FX | LUTs | Transitions | …│  explicit More/All category list
│ Cinema   Portrait   Film    Night   │
│ [None] [actual preview] [actual prev]│
│ Original   Teal & Amber ✓  Soft Film│
│ [actual]    [actual]       [actual] │  3-column adaptive grid
│ Noir        Editorial     Coastal   │
│ Browse      Favorites     My assets │
│ Selected: Teal & Amber        Reset │
│ Amount             ─────●──     75% │
│ Compare       ☆ Favorite    Apply  │
└──────────────────────────────────────┘
```

Implement compact (recent/quick choices), expanded (full browse plus visible media preview where feasible), and full-screen modes. Grid uses 4:3 or square thumbnails, 8–12 dp gaps, readable 11–13 sp labels and a thin blue selected outline/check. Adaptive 2 columns at narrow widths, 3 ordinary, 4+ tablet. Show actual pack name, installed/downloading states, premium crown only where applicable, compatibility reason, meaningful empty state and progress/error retry. Selecting a tile temporarily renders it; Apply commits one history transaction; Cancel restores prior state. Compare is instant and nondestructive. Parameter changes debounce native work and cancel stale previews; never show last result from a different selected clip. If nothing is selected, prompt to select media; if no resource exists, show empty state rather than an orphan intensity slider. Keep original tools discoverable through context tabs: Edit, Colour, Effects, Audio, Motion/Keyframes, Speed, Text, Timeline/Markers, Compositing, Transitions, All Tools. Let users pin favorites and search tool names.

## 4. Shared imaging/rendering contracts — solve this before feature expansion

Use a canonical, versioned edit graph whose operations are stored as typed data rather than imperative UI state. Preserve source files unchanged. Video and photo may have distinct project models but must share compatible resource definitions, colour processing and render semantics. Audit and extend existing models; do not blindly replace them with the example below.

```text
SourceAsset(id, fingerprint, URI, mediaType, dimensions, orientation,
            sourceColor, bitDepth, codec, timeBase, duration, metadata)
EditNode(id, operationId, operationVersion, typedParams, enabled,
         maskRef?, scope, timeRange?, keyframes?, dependencyRefs)
PhotoVersion(id, parent?, sourceId, orderedGraph, crop, masks, metadata)
Clip(id, assetId, sourceIn, sourceOut, timelineStart, speedMap,
     trackId, transform, effectGraph, audioGraph)
RenderRequest(projectRevision, timeOrRegion, outputColor, quality,
              size, cancellationId, purpose)
RenderResult(revision, frameOrFile, warnings, diagnostics)
```

Stable IDs, exact timestamps/rational timebases, finite bounded parameters, versioned migrations and immutable edit snapshots. Native processing owns pixels and audio; Flutter owns interaction and displays actual output textures. Avoid full frame copies across FFI for every gesture; use native texture/handles and bounded lifetimes with explicit disposal. Keep original, preview, proxy, thumbnail and final output distinct. A proxy is never a replacement for export source. Use deterministic random seeds and canonical time for temporal effects. Record algorithms and versions so projects remain reproducible after updates. Detect missing resource versions and offer migration or recovery, not silent substitution. Use transactional command history, drag coalescing, redo, and atomic save/recovery. No arbitrary code in preset files or AI plans.

### 4.1 Colour management and numerical correctness

Define input transfer function, primaries, matrix/range (video), profile (photo), alpha interpretation, working colour space and output intent. Read actual metadata; warn about missing or contradictory metadata and permit explicit overrides with recorded provenance. Convert once at each required boundary. Do not interpret Log as Rec.709, full range as limited, or HDR as ordinary SDR. Audit GPU/CPU parity and colour tags. Prefer linear-light operations for physically based blending, compositing and exposure; use explicitly defined perceptual/display-referred domains for artistic curves, HSL and creative LUTs. Define where sharpening, blur and local adjustments occur and ensure consistent results. Use float/half-float or adequate precision through processing; avoid repeated 8-bit quantization and clipping between nodes. Dither at appropriate final quantization boundaries when supported.

Reference pipeline (adapt and document actual implementation): decode + orientation/RAW development → input colour conversion → working-space exposure/WB and foundational correction → local masks and grading → creative look/LUT in expected domain → composite/effects (with declared order and alpha semantics) → output transform/tone mapping → output resizing/sharpening/encoding. Geometry, lens corrections and masks must use an explicitly defined coordinate space; avoid resampling more than necessary. Some operations intentionally differ by domain, so do not flatten the pipeline into arbitrary sliders. Technical input LUT precedes its dependent grade; creative LUT is not a camera transform. Provide SDR Rec.709 video and sRGB photo paths first, then explicitly verified P3/HDR/Log workflows. HDR metadata, reference white, peak luminance, gamut mapping and tone map policy must be tested. If HDR export cannot be supported, offer clearly labelled SDR conversion rather than broken output. Never claim all devices support HDR/4K.

Scopes must calculate real statistics from the actual active frame or edited photo, with explicit domain/range. Photo RGB/luminance histogram, shadow/highlight clipping overlays; video waveform (luma), RGB parade, vectorscope and histogram. Downsample for real-time scopes with clear preview indication; use full-resolution sample checks for final verification. Test known ramps, grey cards, colour bars, RGB primaries and clipping values. No random decorative chart. Use reference image fixtures and independent expected outputs. Define tolerance per operation and working space; bit-exact identity path when feasible, measured bounded differences for alternate backends.

## 5. PhotoLab — full photographic development, not a collection of filters

PhotoLab owns a standalone catalog, photo edit history, masks, RAW workflow, versions, and full-resolution export. Develop all the following panels. Each panel must have useful defaults, reset per parameter/group, direct numeric entry, neutral/zero indicator, meaningful units, haptic snap at neutral where appropriate, reversible drag transaction, real preview, and help text where semantics are not obvious. Sliders may use nonlinear mappings; label actual units. Never map unrelated controls to the same underlying brightness/saturation function.

| Panel | Mandatory controls and expected behavior |
|---|---|
| Profiles | Neutral, natural, vivid, monochrome, supported camera profiles; separate profile/input transform from editable look; strength where meaningful; preserve edit slider values |
| Light | Exposure in EV, contrast, highlights, shadows, whites, blacks, auto tone with preview, RGB/master and per-channel curves, clipping warnings |
| Colour | Temperature/tint; WB eyedropper on neutral region; as-shot WB for supported RAW; vibrance, saturation, monochrome channel mix, HSL mixer, targeted adjustment |
| Colour grading | Shadow/midtone/highlight/global hue-saturation-luminance wheels, balance, blending, reset; optional calibrated skin-tone protection |
| Effects | Texture, clarity, dehaze, grain amount/size/roughness, vignette amount/midpoint/roundness/feather/highlight protection, glow/diffusion where implemented |
| Detail | Sharpen amount/radius/detail/masking; luminance denoise and detail; chroma denoise and edge/detail preservation; 100% detail comparison |
| Optics | Lens distortion, vignetting correction, lateral chromatic aberration, verified lens profiles with manual fallback |
| Geometry | Crop, aspect, rotate, flip, straighten, vertical/horizontal perspective, guided lines, scale/aspect/offset, crop-to-valid area |
| Masks | Brush, linear gradient, radial gradient, luminance and colour ranges, subject/sky/person/background where validated; add/subtract/intersect/invert |
| Retouch | Clone, heal, red-eye, spot/dust removal, local object removal where supported, restore/refine |
| Lens blur | Focus region, depth visualization, blur amount, bokeh shape where valid, foreground/background refinement, manual mask fallback |
| Layers | Optional advanced raster/text/adjustment layers, transforms, masks, opacity and blend modes; separate from Lightroom-like development mode |
| Presets | Profiles vs parameter presets vs LUTs, preview and strength, groups, favorites, import/export, selective copy/paste and batch apply |

### 5.1 RAW and high-quality image decoding

Accept JPEG/PNG/WebP first and verified HEIF/HEIC, TIFF, DNG and camera RAW families (CR2/CR3, NEF, ARW, RAF, ORF, RW2) only for actual supported decoder/camera combinations. Do not label all RAW files supported simply because extension recognized. Consider existing decoder or LibRaw behind a narrow audited native binding; confirm licence/build/package impact. Show embedded thumbnail quickly, then replace with actual developed RAW preview; do not present embedded JPEG as editable sensor data. Parse orientation, active sensor area, black/white levels, CFA/demosaic, white balance, camera matrix/profile and bit depth. Use calibrated metadata or documented fallback and warn if unavailable. For RAW use high precision; for JPEG do not imply recovered clipped sensor detail. Highlight recovery should be limited to available information, with optional reconstruction honestly described. Handle embedded ICC profiles and EXIF orientation consistently. For unsupported variants, return actionable failure or allow separate rendered JPEG import if available and clearly labelled.

Use preview image pyramid/tiles and region decoding where valid; bound full resolution allocations. Example: a 48 MP RGBA float32 buffer alone is ~768 MB before masks/intermediates, so avoid multiple full-size allocations. At fit zoom use suitable mip, at 100% request visible tiles; export full-resolution tiles with halo/overlap for local operators and proper global statistics, avoid seams and coordinate errors. If global operators cannot safely tile, choose a documented bounded strategy or reject unsupported size. Preserve source identity and fingerprint. Never overwrite originals.

### 5.2 Light, colour and curves — engineering semantics

Exposure: multiply linear-light samples by 2^EV in defined working space (before output mapping), not additive brightness. Test ±1 EV on unclipped ramps. White balance: RAW channel gains or a defined chromatic adaptation path; on rendered images expose relative warmth/tint and avoid claiming recovered camera Kelvin. Contrast: documented pivot and tone curve with stable neutral identity. Highlights/shadows/whites/blacks: localized tone-range mapping with continuous transitions and guardrails against clipping/halos. Vibrance: selective saturation with bounded skin/high-saturation handling; saturation: explicit chroma scaling. HSL bands: overlapping smooth hue weighting, wrap at 0/360, avoid discontinuities and hue shifts at low saturation. Monochrome mix changes luminance contributions and is separate from desaturation. Curves: editable control points in normalized domain, monotone x ordering, endpoints, spline interpolation without unintended overshoot; allow intentional artistic nonmonotonic y with controlled bounds. Show real before/after histogram and channel selector. Colour wheels: hue angle, saturation radius, luminance control; neutral at centre; documented weighting by luminance with smooth crossfade. Confirm changes on diverse skin tones and colour charts, not one landscape.

### 5.3 Texture, clarity, detail and optics

Texture targets finer-scale local detail; clarity targets broader midtone contrast; dehaze uses an actual haze/contrast model with conservative bounds and colour compensation, not three identical contrast sliders. Implement sharpening with edge-aware unsharp or supported equivalent, radius in source-relative units and masking based on real edges. Separate luminance noise and chroma noise reduction; edge-preserving methods and temporal/model alternatives only when verified. No fake AI denoise. Show detail loupe at 100%, split comparison and sharpening mask preview. Grain: seeded noise shaped by luminance, adjustable scale/roughness, consistent preview/export at corresponding resolution. Vignette is based on image/crop coordinates and adjustable falloff; distinguish from optics correction. Lens correction uses calibrated parameters or verified lens database only with redistribution permission. Manual distortion model with valid-domain checks; lateral CA corrects channel alignment, not artistic RGB split. Perspective transforms use validated homography and source-to-destination inverse sampling; expose crop and transparent edges. Geometry edits must reproject masks/retouch coordinates or maintain them in stable source space. Guided correction accepts real lines and rejects degenerate geometry; never guess camera calibration silently.

### 5.4 Selective masks — professional workflow

Mask list must be a real editable stack, not a baked image. Each entry stores ID, name, ordered mask components, operation (add/subtract/intersect), local adjustment graph, visibility, version and source-space geometry. Provide manual brush with size, feather, flow, density, erase and zoom-aware strokes; linear/radial gradients with draggable handles and feathering; colour and luminance range with eyedropper, range/falloff sliders and preview. AI subject/sky/person/background masks use a validated local segmentation model or explicitly authorized BYOK provider; support refine brush, edge feather, expand/contract, inversion, recompute when source changes, and clear uncertainty. Hair and transparent objects require careful matting; do not promise perfect segmentation. Cache masks as suitable precision raster or geometry, keep source identity and transform. Local adjustments include exposure, contrast, highlights, colour, temperature/tint, saturation, texture, clarity, sharpness, noise and dehaze where valid. Compose masks with defined alpha semantics (e.g. union via max or declared probabilistic blend, subtract clamp, intersection multiply/min by documented rule). Preserve ordering and avoid accidental global application.

```text
MASKING                             Done
[+ New mask]    Overlay: red / off
▸ Subject 01     [thumb]   eye   ⋯
  + Subject detection
  - Brush (hair edge refinement)
▸ Sky 01         [thumb]   eye   ⋯
▸ Foreground     [thumb]   eye   ⋯
Selected: Subject 01
Exposure        ────●────      +0.4 EV
Temperature     ───●─────      +5
Texture         ───●─────      +8
[Add] [Subtract] [Intersect] [Invert]
```

On phone, show selected mask overlay on photo, with adjustable opacity and contrasting colours; overlay is UI diagnostic and must not export. Show mini mask thumbnails generated from actual coverage. Provide mask-only view, toggle visibility and original compare. New masks remain editable after save, crop, reopen and full-resolution render. Test empty/full masks, edges, overlapping masks, rotation, crop, repeated brush strokes and cancellation.

### 5.5 Retouch, object removal and realistic portrait processing

Clone stamp samples a user-selectable source patch and composites via feathered mask; heal blends local colour/texture with target surroundings using a documented algorithm. Show source/target handles, size and feather, opacity, restore/delete and selection list. Spot removal supports small defects, dust and blemishes. Red-eye should correct chroma in detected/user-selected region without global hue changes. Local inpainting (e.g. validated patch-based implementation) works for modest areas; large complex object removal requires suitable model and honest quality limitations. Optional generative fill uses explicit provider consent, costs and separately editable outputs; never upload images silently. Portrait tools may include selective skin texture reduction, blemish correction, eye/teeth corrections with user-controlled masks; default neutral, preserve skin texture and facial identity, avoid automatic body/face reshaping. Each operation must preserve source and be removable. Lens blur uses actual depth or manual focus mask with graded transitions, occlusion-aware blur if available and controls for blur strength/focus range/bokeh/refine. Do not label global Gaussian blur as depth-aware blur. Provide manual fallback without an API key.

### 5.6 Presets, profiles, versions and professional batch editing

Preset browser groups: Essentials, Natural, Portrait, Wedding, Editorial, Film, Documentary, Street, Landscape, Travel, Black & White, Night, Product, User presets. Profiles are foundational colour renderings; creative presets are parameter sets; LUTs are colour mappings. Explain this difference in the UI. Preset thumbnails use the same image and crop under matched conditions. Preview strength interpolates supported continuous parameters in their declared domains; define discrete toggles, masks and noninterpolable settings explicitly, never blindly scale all fields. Save custom preset with selectable parameter groups and optional version. Import `.cube` separately; consider interoperable XMP subset with explicit supported-field mapping and report ignored fields (do not claim full Lightroom compatibility). Export an original versioned Editors Pro preset format with validation, licence and resource dependencies. Presets cannot execute code. Do not bundle copyrighted Adobe presets or scrape competitors.

Allow snapshot versions with label, timestamp and thumbnail, duplicate variant, compare, restore and rename. Batch selection: copy/paste chosen adjustments, apply preset, sync selected parameter groups, reset selected edits, bulk export, cancel. Never copy source-specific crop, healing positions or masks across unrelated images by default; provide explicit handling and recompute AI masks only when authorized. Batch export shows per-file progress, independent errors, retry failed, cancellation, and no overwrite. Catalog ratings/flags and albums remain local. EXIF metadata editor shows actual date/camera/lens/ISO/aperture/shutter, optionally remove GPS and private metadata on export; don't fabricate missing data. Provide sidecar/project backup with edit graph and assets. If import permissions disappear, relink with fingerprint and explicit mismatch handling.

### 5.7 Photo export and HDR

Export JPEG (quality and sRGB default), PNG (alpha where valid), WebP (validated lossy/lossless modes), TIFF/16-bit output where compiled and tested; HEIF/HDR/Ultra HDR only when actual encoder and metadata path is verified. RAW export means original RAW copy or supported nondestructive sidecar, not claiming arbitrary edited RGB can become original sensor data. Support original dimensions, long edge, explicit size, aspect preservation, output sharpening, colour profile, optional watermark, metadata privacy, naming pattern, storage location, estimate, and batch queue. Preserve orientation correctly, embed actual colour profile/metadata, validate decoded output, show thumbnail and dimensions. Never replace source. Offer clear SDR fallback with deliberate tone mapping. If printer-oriented soft proofing or wide-gamut export is added, require real ICC transforms and supported profiles; don't advertise CMYK or print-proofing without tests. Export should work offline, with full quality independent of fit-resolution preview.

## 6. Video Studio — complete filmmaking workflow

### 6.1 Ingest, media bins and source preparation

Use existing importer; show Albums/Videos/Photos/Audio, multiple selection, thumbnails, duration, resolution, frame rate, HDR/Log metadata only when detected, file type, and unsupported states. Preserve original timebase, variable frame rate timestamps, rotation and colour metadata. Support source trim and clip range before insertion; add media bins, folders, favorites, search, relink, duplicate reference (not duplicate huge files). Use Android Photo Picker/SAF with persisted access where valid or user-approved project copies. Detect missing assets and present relink. For high resolution/long GOP media, generate optional proxies, track proxy/source mapping using timestamps and correct orientation, warn about storage, and use originals for export. Separate canvas ratio, preview resolution and export resolution. Don't reinterpret media frame rate simply to match export FPS.

### 6.2 Timeline and editing tools

Use exact project timebase/rational timestamps and explicit frame rate output policy. Store source in/out, timeline start, speed map, transitions, dependencies and track IDs separately. Implement and validate trim, split at playhead, ripple delete, insert, overwrite, duplicate, slip, slide, replace, move, multi-select, group, lock, mute, solo, visibility, track reorder and selection. Define snapping to playhead, clip edges, markers and keyframes with tolerance in screen pixels converted to timeline units. Allow snap toggle. Define what ripple affects (linked groups, locked tracks, sync audio) and avoid accidental shifts. Trim handles and duration labels appear only on selected clip; thumbnails cached from actual timeline sample positions. Waveforms generated from PCM peaks/RMS, not random patterns. Virtualize tracks/time range, separate fixed track headers, time ruler, scroll/zoom and playhead from expensive preview texture rebuilds. Display timecode with no truncation; distinguish elapsed time from frame timecode, support frame step and appropriate drop-frame labeling only if implemented. Empty track add button, undo/redo and history, auto-save, crash recovery, project archive, media relink.

Marker management: add at playhead, edit name/notes/colour, navigate next/previous, show on ruler, optional clip-relative markers, snap. Persist marker domain (sequence vs source clip), define movement under ripple, trim and speed changes. Beat markers are derived from real audio analysis, editable, never advertised as automatically accurate for every track. Track-level transitions and fades have explicit duration and handles. If clips lack overlap/source handles, offer trim or valid transition alternative rather than freezing arbitrary frames silently. On long-press show contextual trim/copy/remove menu. Avoid permanent Split/Trim buttons when audio or colour inspector open.

### 6.3 Compositing and motion

Support transform (position, scale, rotate, anchor, flip, crop), fit/fill/stretch only with explicit user choice, opacity, blend modes, picture-in-picture, image overlays, adjustment layers, nested sequences when justified, alpha compositing and layer order. Masks: circle, rectangle, linear, custom path/brush, feather, invert, animated shape and tracking where validated. Chroma/luma key: sampling controls, threshold, softness, spill reduction, matte inspection. Premultiplied vs straight alpha must be declared and handled at each boundary. Test transparent PNGs, antialiased edges, overlapping translucent layers and differing colour spaces. Motion tracking uses actual feature/object tracking, confidence and keyframe correction; allow relock/retrack when target lost. Stabilization uses motion estimation and controlled crop/warp; show crop impact and handle intentional camera motion. Rolling shutter repair is advanced/optional and requires evidence. Motion presets combine real animation nodes, not preview-only transforms.

Keyframes: per-property lanes, diamond add at playhead, previous/next, duplicate, copy/paste, multi-select, drag with snapping, linear/hold/ease/custom Bézier. Store parameter units and clip/time domain; define interpolation of rotations (short/long path), clamping and angle wrap. Graph editor uses actual curve samples and editable tangents; prevent invalid time order. Support transforms, opacity, effects, grading, masks and audio gain where meaningful. Provide keyframe markers in timeline and panel. Validate first/last keyframe behavior and edit persistence, and avoid creating unintended keyframes on every slider change unless auto-key is explicitly enabled.

### 6.4 Speed, retiming and cinematic motion

Constant speed, reverse, freeze, time remap curves, smooth ramps, speed presets, pitch preservation where supported, frame blending and optical flow only with real implementations. Show source and result duration, valid speed range, preview graph and output frame policy. Integrate speed as time mapping: for positive playback, output duration is integral of source-time differential divided by speed (with explicit mapping convention); reverse/freeze need separate mapping, do not divide by zero. Maintain deterministic source time lookup, A/V sync, clip-relative keyframes and transition edges. Preserve audio pitch using suitable time-stretch when selected; document limits and provide mute option when unsupported. Distinguish frame duplication, frame blending and motion-compensated interpolation; show artifacts warnings, scene-cut protection and fallback. Test 0.5×, 2×, ramps, reverse, VFR, long audio and clip boundaries. No placeholder speed curves that change only preview rate.

### 6.5 Colour Studio for cinematography

Share validated PhotoLab colour primitives where appropriate, but expose clip/track/adjustment-layer/sequence grades and scope context. UI tabs: Input, Primary, Curves, HSL, Wheels, LUTs, Scopes, Match, Stack. Quick grade presets remain in Creative Library. Show source colour tag, working/output transform and overrides, input LUT and creative LUT separately. Primary correction: exposure, WB, lift/gamma/gain, contrast/pivot, saturation, highlight/shadow and legal range visualization. Curves and Hue-vs-Hue/Sat/Luma with targeted eyedropper. Wheels layout: three wheels across on sufficiently wide panels, 1–2 at a time on narrow phones, with expanded mode and separate luminance slider. Scope display uses real active rendered frame; scope toggle, channel selection, scale, pause and expanded view. Shot matching: compare reference still vs current shot, suggest bounded exposure/colour correction and let user approve; avoid assuming automatic match works across lighting. Save grade as preset, copy/paste selected nodes, bypass individual grade, compare A/B and still references. Skin-tone guide in vectorscope is reference, not demographic classification or requirement to force all skin to a single hue. Test SDR/Log/HDR fixtures and mixed-format timeline. Camera technical LUT selection must require matching camera gamma/gamut.

### 6.6 Audio Studio — real sound engineering

Use canonical audio graph and sample timestamps. Audio track mixing with master, per-track fader, mute, solo, pan, real peak/RMS meters, clipping/peak hold, gain envelopes, fades, crossfades, audio extraction, voiceover, beat detection, audio sync and ducking. Parametric EQ includes high-pass/low-pass, shelves, bell bands, frequency Hz, gain dB and Q; graph displays actual biquad response, draggable frequency/gain and separate Q control. Validate stable coefficient limits, Nyquist, sample rate and interpolation to avoid pops. Compressor threshold/ratio/attack/release/knee/makeup, limiter, noise gate, de-esser, noise reduction and loudness normalization; display actual detector and gain reduction when available. Target loudness presets clearly labelled guidance; measure integrated loudness and true peak with a verified implementation, not arbitrary percentage volume. Provide stereo/mono routing behavior, resampling policy, latency compensation for lookahead and AI processing, and cancellation. Local noise reduction must not invent speech or silently remove desired audio. Audio effect previews must be audible and match exports; provide dry/wet comparison. Use licensed sounds, no commercial music bundled without rights. Record microphone only with permission.

### 6.7 Captions, titles and delivery-ready graphics

Manual captions and optional local transcription or authorized connected AI; actual word/segment times tied to source and mapped through edits. Correctly split subtitle intervals on cuts, maintain sync on speed changes, editable text/timing, style all or selected segment, import/export SRT/WebVTT, multilingual fonts/fallback shaping, line wrapping, readability and safe areas. Animated word highlighting uses actual word timing or explicitly labelled estimated alignment. Title and graphic templates consist of editable text, vector/raster layers, animation and effects, not flattened images. Include position/alignment, font/size/weight, letter spacing, line height, stroke/shadow, background, opacity, keyframes, motion presets and reusable brand kits. Render identical layout between preview and output at target resolution; avoid clipped descenders and glyphs; test Arabic/Swahili/English and emoji where supported. Optional thumbnail editor generates editable layers and exports real images. Keep TikTok/YouTube CreatorFlow independent; actual export validated before handoff. No automatic publishing without explicit user action.

## 7. Creative resource catalogue — actual engineering, not decorative thumbnails

Implement a single registry with stable resource ID/version, kind, category, tags, supported media, parameter schema/defaults/range/units, compatible domains, preview renderer, export renderer, temporal needs, required capabilities, asset dependencies, checksum, entitlement, licence and fallback policy. Registry is the authoritative source for creative library, inspectors, renderer, serialization and SmartEdit. Dynamic parameters generated from schema with custom panels for curves/wheels/masks. Detect incompatible selected media and explain; never substitute unrelated effects. User custom presets reference real resource IDs and versions. Installed core resources work offline. Optional downloads require consent, actual byte sizes, checksum, version, safe extraction, licence and cache management. Do not execute downloaded arbitrary native code. Prevent pack path traversal and decompression bombs. AI must only select real available resource IDs and valid commands.

### 7.1 Original cinematic looks (initial curated set)

Design at least 24 differentiated looks after base colour correctness. Targets below describe artistic direction, not proprietary film-stock emulation. Build from original tone curves, colour matrices, selective chroma and highlight/shadow shaping. Each must include a before/after comparison, adjustable strength, neutral identity at zero, natural skin-tone checks, gamut checks, and tested indoor/low-light/landscape/portrait reference footage.

| Collection | Original look ideas | Intended visual behavior |
|---|---|---|
| Cinema | Teal & Amber, Golden Cinema, Cold Steel, Night Drama, Soft Cinema, Neutral Film | Controlled contrast, warm/cool separation, graceful highlight roll-off |
| Analog | Analog 35, Vintage 16, Soft Print, Faded Summer, Documentary Film, Warm Negative | Subtle fade, colour bias, film-inspired contrast; grain separate optional node |
| Portrait | Natural Skin, Luxury Editorial, Warm Wedding, Dreamscape | Preserve natural skin texture and hues; gentle contrast and soft highlights |
| Travel | Coastal Blue, Desert Gold, Tropical Green, Mountain Mist | Protect sky/water/foliage detail, avoid oversaturation and clipped skies |
| Night | Neon Nights, Midnight Blue, Urban Chrome, Violet Haze | Keep shadow detail, control neon chroma, avoid tinting all skin |
| Mono | Classic Noir, Silver Portrait, Soft Mono, High Contrast Mono | Different channel mixes and tonal response, not just saturation zero |

Generate original `.cube` LUTs when useful (17/33/65 grids subject to performance); validate header, size/count, domain, finite values, ordering, input/output colour expectations, interpolation and identity. Reject malformed/oversized files, unsupported 1D/combined variants with clear errors; support variants only after explicit implementation. Test trilinear or tetrahedral interpolation against independent reference. Apply strength as documented mix in consistent domain. Cache imported bytes securely and include in project portability. Technical camera conversions from official sources can be imported by users, not redistributed without licence. Use representative source frames and accurate LUT thumbnails, not different stock photos per look.

### 7.2 Visual effects: initial 40 verified effects, then expand

The initial catalogue is complete when at least 40 **distinct, functioning** effects are verified on appropriate media. If existing verified effects count, retain them. Do not count different names for the same parameter preset as different algorithms. The mature target may exceed 100, but quality gates apply to every resource. Implement in families with reusable primitives; verify each algorithm and output. Below is a roadmap, not a claim they already exist.

| Family | Effects | Processing/parameters |
|---|---|---|
| Cinema optics | Bloom, halation, soft diffusion, anamorphic streak, lens flare, vignette, chromatic aberration, lens distortion | Highlight threshold, radius, intensity, colour tint, direction, falloff, distortion strength; bounded bright pass + blur, spectral/channel displacement, radial warp |
| Film texture | Fine grain, gate weave, film flicker, scratches, dust, film burn, print fade | Deterministic seeded noise, luminance-dependent grain, temporal sampling, procedural scratches, transform, opacity, ramp duration |
| Blur/focus | Gaussian, directional, radial, zoom, tilt-shift, selective defocus | Kernel radius, angle, focal region, feather, edge mode; separable blur where appropriate; no fake optical-flow blur |
| Motion | Handheld shake, impact shake, crash zoom, camera drift, frame echo, motion trails | Seed, amplitude, frequency, damping, zoom compensation, temporal sample spacing; actual previous frames for echo/trails |
| Digital | RGB split, glitch, scanlines, VHS, CRT warp, pixelate, mosaic, displacement | Pixel/chroma shift, time and region mask, procedural pattern, block size, scan frequency, edge policy |
| Light/atmosphere | Light leaks, exposure flash, glow, bokeh overlay, rain, snow, sparks, fog | Deterministic procedural or licensed assets, density, speed, direction, blur, blend, opacity; actual time dependence |
| Creative | Duotone, monochrome mix, posterize, kaleidoscope, double exposure, selective colour | Palette mapping, quantization, mirrored sampling, secondary asset reference, hue range, softness |

Implement truthful effect scope (image, video clip, timed overlay, transition, adjustment layer). Temporal effects need real time samples and deterministic frame index; seek should produce the same frame as sequential playback. Handle start/end boundaries, variable source FPS, memory cap and missing history; do not show random output on repeated seek. Grain scale and blur radius are resolution-aware. For compositing, declare blend mode, alpha and whether operation needs linear or display-referred values. Animated effects allow timeline duration and keyframed parameters. Include warnings for flashing/strobing effects, no autoplay of high-flash previews and accessible reduction controls. PhotoLab excludes temporal-only resources or uses an explicit supported still variant. Use a safe reference test corpus and keep licensing manifest.

### 7.3 Transition library

Initial target 24 verified transitions across essentials (cut, dissolve, fade black/white, dip), directional (wipe, slide, push), motion (zoom, spin, whip pan, blur), film (burn, light leak), masks (iris, split reveal), creative (glitch, luma wipe, perspective warp) and other distinct validated variants. Every transition blends two real sources, duration/easing/direction/edge parameters, clear A/B thumbnail preview and real export. Define transition alignment, timeline overlap and handles, frame sampling and alpha. Test first and last transition frames match expected adjacent clips, zero-duration cut, very short clips, mixed dimensions, rotation and source colour. Provide apply-to-all matching boundaries only with confirmation. Do not create fake transitions by adding a full-screen overlay that hides both clips.

### 7.4 Other resources

Original typography and animated titles, editable lower thirds, captions, shapes, stickers, overlays, audio EQ/mixer presets, speed/motion presets, masks, brand assets, editable templates. All are actual editable data and renderer commands. Sound previews use real audio. Fonts must have redistribution rights; preserve fallback glyphs. Templates are versioned project fragments with required media placeholders, clear durations and safe import; never overwrite projects. Package a quality core set offline; introduce optional packs only after registry/download integrity and entitlement rules work. Do not use proprietary CapCut/Adobe assets or free-download-only assets without redistribution rights.

## 8. The preview system — this is how the library becomes premium

Preview quality is a product feature, not decoration. Use one reference still for comparison within a photo filter collection, one consistent before/after pair for video looks, and a small reusable set of licensed or original clips for motion effects and transitions. Include diverse examples: natural portrait across skin tones, daylight landscape, indoor mixed light, low light, high dynamic range, fine texture, moving subject, and transparent graphics. The user can switch the reference to selected source media; do not transfer their footage to an external service for previews. All displayed thumbnails and videos must be generated using the real resource implementation and parameters. Never show unrelated stock photos as the output of a filter. Use original source images or documented redistribution rights, not screenshots of other apps.

### 8.1 Resource card specifications

- Filter/look/LUT: one real result frame, matched framing and exposure, name below, optional small strength indication, favorite/premium badge only as needed. None/Original uses the identical unprocessed source. Selected border 1.5–2 dp Editors Blue with check; do not wash out images with large overlays.
- Animated visual FX: poster frame and small motion indicator. Tapping shows a 1–3 second representative real loop or selected clip preview; only selected/actively viewed card animates. No flashing autoplay. If native renderer cannot generate preview, show honest preview-unavailable state and retry, not a fake image.
- Transition: A/B source pair and actual animated result; visually distinct icons for direction when useful, duration below selected card only. Use licensed reference footage when there is no selected boundary and label it as sample.
- Text animation: actual rendered sample word and animation, typography styles use actual font. Audio: play/pause, duration, waveform from real sample, avoid concurrent preview playback. Template: rendered cover and optional short preview generated from actual editable template.
- User imports: indicate source, installed and compatibility status; invalid assets show clear errors. Downloadable packs display bytes, version, progress and offline availability. No fake download spinner. Core resources render without download.

### 8.2 Real preview generation pipeline

```text
Resource registry + selected parameters + asset revision + render context
           │
           ├── representative image/clip or current user-selected source
           │
           ├── decode/cache source at appropriate proxy resolution
           │
           ├── canonical renderer with resource ID/version and parameters
           │
           ├── output colour conversion to actual preview display profile
           │
           └── thumbnail / short loop / live texture / audio sample
```

A cache key includes source fingerprint, source frame/timestamp, resource ID/version, parameter hash, colour transform, crop/orientation, preview size, renderer version, and mask dependencies where applicable. Cache immutable results; invalidate affected keys when project revision or resource changes. Separate bundled reference previews (generated offline in build tooling), user-specific previews (generated locally) and active playback. Prioritize active preview, visible tiles, nearby tiles, then background prefetch. Cancel jobs when scrolling off-screen or switching source/panel; reject stale result revisions. Disk cache bounded by user storage budget, in-memory LRU bounded by measured device capacity. Deduplicate jobs. Do not regenerate all tiles on every slider movement. Use placeholders only while actual result is loading, with real error state and retry. Avoid predecoding every video thumbnail into memory. Generate animated previews at suitable low resolution and frame rate; use actual temporal evaluation. Keep playback clock independent of thumbnail generation. Freeze or pause playback explicitly if required for a heavy operation, and restore state, rather than letting sound drift.

Provide offline precomputed reference tiles for the core pack so first-open library is usable immediately. Provide switch labelled “Sample / My media” when viewing filter previews. For user's selected frame, keep the same frame across comparisons; refresh on intentional scrub/timestamp change with cancellation. If before/after differs because crop, zoom or unrelated edits are changed, it is not a valid preview. Test that changing intensity or effect changes pixels and that zero intensity is identity where defined. Use native rendering path or a mathematically equivalent verified renderer. If GPU and FFmpeg differ, fix semantics or constrain unsupported path instead of accepting mismatch. Exports always use source-resolution processing, not cached thumbnails.

### 8.3 Additional binding inspector wireframes

**Colour grading** (phone expanded sheet):

```text
COLOUR STUDIO                       Done
Input | Primary | Curves | Wheels | More
[Source: Rec.709] [Output: Rec.709]  ▸
[ real waveform / RGB parade ]  Expand
  Shadow wheel   Midtone wheel   Highlight
     (○)             (○)            (○)
     ─●─             ─●─            ─●─
Balance ─────────●─────────          0
[Bypass] [Copy grade] [Save preset]
```

On narrow devices show one wheel plus Shadows/Midtones/Highlights selector, not three unusably small wheels. Graph interactions include numeric alternatives. Scope traces are rendered from actual frame data; all decorative sample graphs in design fixtures must be excluded from production. Scope panel may collapse to recover preview space.

**Effects stack:**

```text
EFFECT STACK                 + Add effect
≡  Bloom        40%       eye   ⋯
≡  Analog Grain 15%       eye   ⋯
≡  Teal & Amber 70%       eye   ⋯
Selected: Bloom                     Reset
Threshold  ─────●── 0.75
Radius     ──●───── 12 px (source-relative)
Intensity  ───●──── 40%        ◇ keyframe
[Compare]  [Save stack preset]     [Done]
```

Reorder via drag or accessible move buttons; bypass selected or all; use real stack order in native render. Use a common inspector state machine (closed/browsing/previewing/committed/error) with clearly defined Apply/Cancel/Done semantics. One undo action per committed resource or drag, no dozens of history entries from intermediate previews. The UI is not complete until every action invokes the correct native operation and persists.

**Detail/Retouch**: show photo at zoomed inspection point, small original/edited loupe or split compare, brush size, feather, opacity, source pin and target region on actual image, retouch operation list below. **Speed:** graph with source/timeline axes explicitly labeled, duration before/after, preset strip and pitch switch. **EQ:** frequency axis logarithmic, gain dB vertical, actual response curve, band handles and numeric controls. **Mixer:** track fader, real meter, pan, mute/solo, master meter, clipping reset; vertical faders in expanded mode, compact horizontal rows on small screens. **Markers:** ruler with coloured marker pins and searchable name/time list. **Keyframes:** property selector, current-time diamond, real editable interpolation curve and frame navigation. These layouts must be implemented with real controls, not static pictures.

## 9. Performance, storage, reliability and device support

Use Flutter profile/release mode for measurement and native traces for decode/encode/GPU. Keep UI responsiveness independent of native worker jobs. Coalesce slider changes and scrub requests; drop stale work, never queue every drag event indefinitely. Keep Rust/native processing off UI isolate; bound worker pools, use safe FFI handles, texture lifetime, explicit ownership and cancellation. Avoid repeated full buffer copies and redecoding. Use RepaintBoundary where measured useful, lazy slivers/virtualized timelines, selective state subscriptions. Avoid expensive saveLayer/blur during playback; test opaque fallback. Profile thermal behavior, battery and long-running jobs. Support low-memory recovery, pause background generation, lower preview resolution or proxies with explicit quality indicator; never silently lower export quality.

Define device capability matrix based on actual decoder/encoder, API level, RAM, GPU and supported colour paths. Query native capabilities; reject invalid configurations before rendering; offer supported alternative. Test Galaxy S22 and a representative mid-range phone, narrow widths 320/360/393/412 dp, large text, landscape/tablet. Record exact device and OS, source media, selected effects, resolution, FPS and thermal state. Initial performance goals (not existing benchmarks): 60 Hz interface interactions where supported, p95 UI frame time near 16.7 ms for ordinary navigation on S22; first cached library content within 250 ms of opening, simple adjustment preview p95 under 150 ms on fit-size image, 1080p30 uncomplicated playback with low dropped-frame ratio, and no OOM/crash during validated 24 MP/48 MP photo or 10-minute timeline tests. Measure cold vs warm, complex effects separately, and report actual figures. Do not mark device-tier support until measured. For 48 MP RAW, avoid multiple full-size float buffers; use tiling or explicit memory-limited pipeline. Document honest lower-tier preview limits. Ensure export uses correct resolution even if preview is 540p. Keep temporary output separate and atomically finalize on successful validation, clean on cancellation/failure, handle storage full/revoked permissions. Preserve original files and project recovery.

## 10. Video export, verification and delivery

Export options: canvas/source/custom dimensions, aspect, supported FPS (24/25/30/50/60 and other verified), codec (H.264/AAC baseline; HEVC/AV1 only where verified), bitrate/quality, colour intent, supported HDR, audio sample rate/channels, filename/location, estimated storage. Presets for vertical short, YouTube landscape, social square, high-quality archive; use actual supported device settings. Never default 120 FPS or 4K simply for marketing. Distinguish rendering, encoding, muxing and final validation progress; support cancellation, retry and background operation only where platform permits. Validate output file using native probe/decode: duration, frame dimensions, pixel format, colour tags, audio streams, sample rate, timestamp monotonicity, playback viability and A/V sync. Check representative frames and effects; test transitions, masks, alpha and text rendering. On failure show meaningful error; do not show export success just because process exited. Support saving to device and existing CreatorFlow without changing social integration contracts. Optional quality inspector detects actual silent/clipped audio, missing media, unintended black frames, out-of-range colour or caption safe areas, with editable corrections; no fake inspection.

## 11. Local AI, offline operation and premium boundaries

Keep core photo/video processing offline without account or key; optional commercially licensed local models for segmentation, background removal, tracking, depth, captions, denoise and smart reframing. Detect capability and installed model; offer explicit download size, memory needs, model version and delete. BYOK provider abstraction remains; only models with verified required capability can handle a task. Never send private media without explicit consent or expose keys. AI actions must map to typed validated edit nodes, available resource IDs and parameters; show proposed edits, preview, confirm, rollback; do not invent filters or arbitrary code. Local deterministic algorithms need no cloud AI label. Never use founder/gifted entitlements to fund unlimited remote inference. Preserve existing entitlement service and premium controls, actual access decisions, preview permissions and offline cache; do not implement a second premium system or bypass it. Keep useful free features. Do not let missing API approvals or billing work block fixing local editing. No new paid service without approval.

## 12. Verification matrix — required tests, not optional suggestions

Use original/licensed fixtures and independent expected results, not only snapshots from same implementation. Record exact commit, test commands, artifact path and device evidence. Golden UI snapshots validate layout but cannot validate processing. For numerical tests establish operation-specific tolerances and record domain, quantization and backend. Compare identical source frames at corresponding time/size and colour transform; do not demand exact equivalence between different resolution blur kernels without a defined scaling policy. For deterministic CPU reference use tight tolerances; GPU/encoder comparison must account for expected encoding loss and use appropriate pixel metrics plus visual checks. Avoid a single arbitrary SSIM threshold for every effect. Inspect reference images and rendered outputs.

| ID | Workflow or test | Acceptance evidence |
|---|---|---|
| P01 | Neutral JPEG/DNG edit, no-op grade | Correct source decoding, orientation and colour; neutral operation identity within defined tolerance |
| P02 | Linear exposure ramp ±1 EV | Correct ratio before clipping/output transfer; no unintended alpha changes |
| P03 | RAW white balance and recovery | As-shot metadata applied; correct RAW path; unsupported camera rejected honestly |
| P04 | Curves, HSL and wheels | Channel isolation, smooth boundaries, correct hue wrap, no unintended clipping, actual graph |
| P05 | Brush, gradient, range, AI mask | Overlay corresponds to actual coverage; isolated local adjustment; refine/invert/reopen/export |
| P06 | Crop/geometry then mask/retouch | Coordinates consistent after rotate/crop, correct clone source, no export overlay |
| P07 | Detail and optics | Real edge/denoise differences; no halos beyond agreed tolerance; lens corrections validated |
| P08 | 24/48 MP photo | Fit and 100% preview, no OOM on supported tier, full-res export, no tile seams |
| P09 | HDR/wide gamut | Known ramps/metadata, correct output conversion, honest fallback on unsupported device |
| P10 | 30-image batch and versions | Selective sync, source-specific masks excluded unless chosen, independent errors, original files intact |
| P11 | Preset/LUT import | Valid cube including identity; malformed/oversized rejected, unsupported XMP fields reported |
| V01 | Trim/split/ripple/relink | Known frame sequence and clip time positions; locked track and sync rules maintained |
| V02 | Multitrack overlays/text/masks | Correct compositing/alpha, transform and z order in preview and export |
| V03 | Keyframes and speed | Exact time mapping, expected interpolation endpoints, stable A/V alignment, VFR/reverse/freeze cases |
| V04 | Transitions | Correct source handles and A/B sampling; predictable duration; endpoints match |
| V05 | Audio EQ/mixer | Tone sweep matches filter response; mute/solo/pan correct; meter real; no unintended clipping |
| V06 | Captions and markers | Accurate persisted timing, correct mapped positions after cut and retime, exported captions readable |
| V07 | Cinematic grade | Known colour chart, scopes actual values, technical LUT validated, preview/export parity |
| V08 | Temporal effects | Same time+seed yields consistent seek/play/export frame, correct start/end behavior |
| V09 | 10-minute timeline | Smooth supported preview, no crash, correct duration, validated export; record performance |
| V10 | Export interruption | Cancel, low storage, app restart; original/project intact; partial file never marked success |
| R01 | Resource browser | Browse/search/favorite, accurate previews, no orphan slider, real selection and cancel/apply |
| R02 | Every visible effect | Registry, actual output, parameter extremes, neutral/bypass, reorder, persistence and undo |
| R03 | Preview cache | No stale source/revision, disk/memory bounds, interrupted generation and repeated scroll |
| R04 | Offline | Cold launch with bundled resources, photo/video export without network, optional AI unavailable handled |
| U01 | Responsive screens | No overflows, cutouts, keyboard covering buttons, critical hidden tools, TalkBack and scaled text |
| U02 | Physical device | Actual screenshots/screen recording, touch feedback, timeline scrub, live effects, thermal and performance |
| S01 | Imported assets and data | Invalid files, malicious pack paths, unsupported shader/format, revoked URI, no arbitrary code |
| S02 | Project migration | Existing project open/save/export, resource versions retained, atomic rollback and source preservation |

Effect-level test manifest: each resource ID, algorithm/version, fixture, parameter set, expected behavior, output sample, pixel/audio metrics, preview/export result, licence and status. Do not mark the whole catalogue complete if only a subset tested. UI capture set: Studio, Video Studio default/expanded, Effects browse/selected/stack, LUT import, Colour curves/wheels/scopes, speed ramp, EQ/mixer/markers/keyframes, PhotoLab gallery/detail/light, mask overlay/stack, healing loupe, RAW info, HDR warning, batch editing, photo/video export, error/empty states, narrow and tablet layouts. Screenshots must be actual implementation captures; design wireframes are not evidence. Put visual evidence in `docs/evidence/editing/` or existing evidence convention, with commit/device metadata. For each screen verify content hierarchy, readable labels, actual thumbnails, accessibility, and no fake controls.

## 13. Implementation sequence — vertical slices that really work

Do not open ten partially implemented workstreams just to increase feature counts. Complete a coherent slice with UI, processing, persistence, previews, exports and tests, then continue. Existing verified features can satisfy milestones; do not rebuild them. Dependency order below overrides only the editing-specific sequence in older directives. Fix blockers earlier when evidence requires it.

| Phase | Implementation | Exit criteria |
|---|---|---|
| E0 | Audit, build, baseline, screenshot capture and capability matrix | Actual running baseline or recorded blocker, reproducible tests, prioritized gaps |
| E1 | Fix Effects/Filters/LUT browser and hidden tools; shared design tokens and inspector | Existing functional resources discoverable, real previews, context selection, undo, export checks |
| E2 | Canonical edit/resource graph, colour metadata/SDR pipeline and native preview contracts | Stable IDs, migration, identity/colour tests, no stale preview, preserved projects |
| E3 | PhotoLab catalog, RAW/JPEG import, light/colour/curves, crop, preset/versions and full-res export | Complete photographic development workflow, real histogram, verified RAW subset, batch baseline |
| E4 | Selective masks, detail, optics, retouch and lens blur | Manual workflow fully functional offline; AI variants capability-gated; full-res/coordinate tests |
| E5 | Video timeline accuracy, speed, keyframes, transitions/compositing, audio | Verified cuts, sync, time mapping, real mixer/EQ and multitrack export |
| E6 | Cinematic resource catalogue and professional Colour Studio | At least 40 distinct verified effects target, 24+ curated looks, 24 transitions target, real scopes, preview manifest |
| E7 | Advanced PhotoLab batch/HDR/RAW expansion and advanced video workflows | Camera/device-specific support matrix, HDR/SDR correctness, batch/export reliability |
| E8 | Optimize, accessibility, end-to-end benchmark and release candidate | Physical-device evidence, fixed regressions, honest feature matrix, documented blockers and release checks |

At every phase: run relevant Flutter analyze/tests, Rust/native tests, Android build, actual device/emulator smoke and rendering tests. Do not commit credentials, licensed test material without permission, private media or large generated caches. Preserve public interfaces where appropriate; migrations have backups and round-trip tests. If a requested advanced feature is unimplemented, keep it out of production until verified, or explicitly label unavailable with reason; never ship half-baked placeholders as working. This is not permission to remove previously working functionality.

## 14. Competitive benchmark and release gates

Test comparable workflows using the same input where lawful, same output size/format and same device or clearly documented alternatives. Lightroom-style photo benchmark: import DNG → correct exposure/WB → HSL/curves → subject mask + sky mask → heal blemish → optical/perspective correction → compare/version → sync selected edits to a set → export full-resolution colour-managed JPEG. CapCut-style video benchmark: import three clips → trim/split → select visual filter with preview → transition → captions → EQ → export vertical 1080p. Professional video benchmark: mixed frame rates and colour metadata → technical conversion → grading/scopes → keyframed mask → speed ramp → track mix → export. Compare task time, taps, visible discoverability, preview latency, export speed, output quality (human review and documented measurements), retention of details/colour, crash-free completion and offline functionality. Do not market “better than Lightroom” or “better than CapCut” as established fact without evidence. Use benchmark gaps to select work.

Release acceptance is a complete, testable product: no generic filter mapped to multiple unrelated controls; no stock-preview deception; no fake scopes; no live-preview-only effects; no unknown image resampling or colour tags; no corrupted originals; no hidden critical tools; no unstable export; no new paid hosting. Verify actual model, codec, asset and library licences and app-store compliance. Current master plan governs billing, social publishing, release signing and related responsibilities. Don't expose unsupported hardware options as working. Document specific limitations and user-visible fallbacks.

## 15. Documentation and next-agent handoff

Create/update existing documentation rather than duplicating stale sources:

- `docs/EDITING_AUDIT.md` — actual code and device baseline.
- `docs/UI_DESIGN_SYSTEM.md` — screen hierarchy, layout breakpoints, exact tokens and visual evidence.
- `docs/PHOTO_PIPELINE.md` — RAW support, colour transforms, masks, retouch, geometry, tiles, output formats.
- `docs/VIDEO_PIPELINE.md` — timebase, retiming, compositing, audio, proxy and export semantics.
- `docs/COLOUR_PIPELINE.md` — explicit domains, metadata, LUT order, HDR and validation.
- `docs/EFFECTS_CATALOG.md` and `docs/ASSET_LICENSES.md` — resource manifest, verified outputs and redistribution permissions.
- `docs/PREVIEW_ARCHITECTURE.md` — actual cache keys, priorities, generation, concurrency and parity.
- `docs/FEATURE_MATRIX.md`, `docs/PERFORMANCE.md`, `docs/PROGRESS.md` — authoritative evidence, completed milestones, failures, exact next task.

End each session with the actual changed paths, commit/working tree status, build and test commands/results, screenshots/output artifacts where available, remaining bugs and blockers, and the next concrete task. No inflated counts or fake completion. Record design deviations and reasons; don't silently replace the binding layout. Do not modify unrelated application modules without a demonstrated dependency. Keep the master plan and this supplement together.

## 16. Technical references to consult during implementation

Official reference documentation checked during preparation (2026-12-11). These are behavior and implementation references, not evidence that Editors Pro has implemented the listed capabilities. Verify the currently installed versions and applicable licences before integrating code. Do not copy proprietary assets or assume a documented feature is available on every Android device.

- Adobe Lightroom mobile workspace: https://helpx.adobe.com/uk/lightroom/mobile/get-started/workspace-overview.html
- Adobe Lightroom mobile light and colour: https://helpx.adobe.com/lightroom/mobile/adjust-light-and-color/adjust-light-in-photos.html and https://helpx.adobe.com/lightroom/mobile/adjust-light-and-color/adjust-colors.html
- Adobe Lightroom profiles and HDR: https://helpx.adobe.com/lightroom/mobile/adjust-light-and-color/apply-profiles.html and https://helpx.adobe.com/lightroom/mobile/adjust-light-and-color/edit-hdr-photos.html
- Adobe Lightroom masking: https://helpx.adobe.com/uk/lightroom/mobile/masks-and-selective-adjustments/masking-tools.html
- Adobe Lightroom details and lens blur: https://helpx.adobe.com/lightroom/mobile/adjust-light-and-color/adjust-details.html and https://helpx.adobe.com/lightroom/mobile/adjust-light-and-color/apply-lens-blur.html
- Adobe Lightroom presets and healing: https://helpx.adobe.com/ae_en/lightroom/mobile/work-with-presets/create-update-delete-presets.html and https://helpx.adobe.com/ph_fil/lightroom/mobile/heal-clone-and-remove/replace-areas-using-the-heal-tool.html
- FFmpeg filter reference (audit actual compiled filters): https://ffmpeg.org/ffmpeg-filters.html
- Android Media3 Transformer (optional supported complementary native path, not automatic architecture replacement): https://developer.android.com/media/media3/transformer and https://developer.android.com/media/media3/transformer/supported-formats
- LibRaw RAW decoding and supported cameras: https://www.libraw.org/about and https://www.libraw.org/supported-cameras
- Flutter performance guidance: https://docs.flutter.dev/perf/best-practices

## 17. Start now — exact instruction for the coding agent

Read `EDITORS_PRO_MASTER_PLAN.md`, `EDITORS_PRO_VIDEO_AND_PHOTOLAB_ENGINEERING_DIRECTIVE.md` and the current progress/architecture documentation in full. Treat this supplement as the binding editing-specific implementation and visual specification. Audit the real code and running app, preserve existing features and projects, identify the highest-priority incomplete editing milestone, then implement it immediately. Start with resource discovery, actual preview-to-export processing and colour correctness if not already verified. Build PhotoLab as a complete independent photography workflow and Video Studio as a professional filmmaking workspace. Every visible tool must produce real, validated output and match the premium screen layouts. Do not write another plan instead of implementing. Do not provision paid services, invent test results or ship placeholders. Build, test, capture the actual UI and rendered output, update documentation, and continue from the next incomplete milestone.
