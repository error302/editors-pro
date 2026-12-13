# Editors Pro — Video competitive gap

**Date:** 14 December 2026
**Scope:** the video editor only (PhotoLab is excluded except where it shares the engine).
**Question:** can someone abandon CapCut, VN, LumaFusion, DaVinci Resolve or Adobe Premiere for Editors Pro, and what can we do better, especially with AI?
**Evidence:** every claim is from the source tree or a named doc. `path:line` is relative to the repo root. Where a feature is a subset of a competitor's, the subset boundary is stated.

**Short answer:** not yet, except for manual editors coming from VN-class apps. The engine is genuinely pro-shaped (multi-track, trim modes, audio mix/EQ/compressor/ducking, scopes, proxies, LUT/LGG, OTIO export). The consumer AI layer (auto captions, background removal, effect/template/sound libraries) and several pro finishing layers (time-based multicam, keyframe coverage, HDR, tracking, stability at length) are missing.

## 0. How this was assessed

- Capabilities were read from the Rust engine and the Flutter feature code, not from marketing copy or screenshots.
- A feature counts as "present" only when it is reachable from the app and wired into the render/export path. Modules that exist but are not wired are listed separately and are not counted.
- Subsets are labelled as subsets (example: OTIO export is an honest subset with an embedded unsupported-feature list, `docs/EDITING_AUDIT.md:92`; frame-blend slow motion is a crossfade, not motion interpolation, `engine/src/timeline/clip.rs:50-58`).
- Device evidence is quoted only where the repository records it. Many items are host-verified only; `docs/FEATURE_MATRIX.md:8-21` defines those levels.
- Competitor feature sets are described from general knowledge of the products, not from their code. The comparison is about category expectations, and each verdict names the gap that decides it.

## 1. What the editor does today

| Group | Capability | Evidence | Honest limit |
| --- | --- | --- | --- |
| Timeline / multitrack | Video / Audio / Text / Effect tracks, unlimited track add | `engine/src/timeline/track.rs:14-22`, `engine/src/api/mod.rs:665-676` | Track properties exist; per-clip visibility does not (see multicam) |
| Timeline / multitrack | Overlay / picture-in-picture on its own overlay track | `engine/src/api/mod.rs:711-719`, `lib/features/editor/widgets/overlay_layout_panel.dart` | Layout is keyed to transform keyframes; no mask-based PiP |
| Timeline / multitrack | Layer compositing (source-over alpha) | `engine/src/renderer/mod.rs:383-392` | 22 blend modes are defined (`engine/src/effects/compositing.rs:11-34`) but the timeline composite path uses plain alpha, not those modes |
| Timeline / multitrack | Undo / redo over timeline commands | `engine/src/timeline/command.rs`, `lib/features/editor/providers/editor_provider.dart:560-575` | Command coverage is per-operation; not every mixer/project setting is a command (master volume is a plain setter, `docs/EDITING_AUDIT.md:78`) |
| Timeline / multitrack | Markers (several types) | `engine/src/effects/markers.rs`, `lib/features/editor/widgets/markers_panel.dart` | Persisted in `.epp` only since the persistence audit (`docs/EDITING_AUDIT.md:96`) |
| Trimming | Split, trim in/out, ripple delete, roll, slide, slip | `engine/src/timeline/advanced_trim.rs:1-40`, `lib/features/editor/providers/editor_provider.dart:803-952` | Single-track ripple only, no cross-track sync-lock (`advanced_trim.rs:22`); no J/K/L shuttle (`:23`) |
| Transitions | 32 renderable types + Cut (fade, dissolve, wipes, slides, zoom, spin, mosaic, dips, covers, circle/diagonal/clock wipes, barn doors, letterbox, diamond, blinds, checkerboard, cross iris) | `engine/src/effects/transitions.rs:13-52`, rendered through `engine/src/renderer/mod.rs:35-94` | Each cut is capped at half of either clip (`engine/src/timeline/track.rs:184-194`); no transition presets/templates |
| Effects / filters | 35 native filter types incl. grain, halation, VHS, tilt-shift, glitch, duotone, pixelate | `engine/src/effects/filters.rs:16-56`, pipeline `engine/src/effects/mod.rs:230-304` | No sticker/Lottie layer; the library is small versus consumer apps |
| Effects / filters | ~48 looks/presets, effect stack ordering, bypass, comparison | `engine/src/effects/preset.rs`, `lib/features/editor/widgets/effect_catalog.dart` | The preset count is the ceiling; no marketplace |
| Effects / filters | Chroma key, lens correction, noise reduction, LGG, stabilization | `engine/src/effects/mod.rs:254-298` | Stabilization is translation-only with a 10% centre crop (`docs/PROGRESS.md:98`); masks are not in the render path (below) |
| Effects / filters | Masks (rect / ellipse / Bezier / luma / chroma / depth, feather, expand, boolean modes) | `engine/src/effects/masking.rs:13-30,270` | `EffectType::Masking` is not handled by `EffectsPipeline` (`engine/src/effects/mod.rs:299-301`) and no UI exposes it |
| Text / captions | Text clips: font, size, colour, background box, outline, shadow, anchor, animation (fade, typewriter, pop, slide, bounce) | `engine/src/effects/text_render.rs:64-77,132-157`, rendered in `engine/src/renderer/mod.rs:394-422` | 4 embedded font faces only (`text_render.rs:9-14`); no rich-text runs, no per-word styling |
| Text / captions | Captions via SRT/VTT import, edit, export, and add-to-timeline as text clips | `lib/features/editor/widgets/auto_caption.dart:15-27`, `lib/features/editor/providers/transcription_provider.dart:8-28` | No speech recognition. The engine's `transcribe()` is a simulator (`engine/src/audio/transcription.rs:15-18,438-439`) and no UI calls it |
| Speed / retime | Multi-segment speed curves, 5 easing types, presets, ripple-retimed duration | `engine/src/timeline/speed_curve.rs:11-25`, `lib/features/editor/widgets/speed_curve_editor.dart` | Variable ramps are rejected by trim/split source math (`engine/src/timeline/clip.rs:221-231`) |
| Speed / retime | Frame-blend slow motion (real neighbour timestamps) | `engine/src/timeline/clip.rs:50-58`, `engine/src/api/mod.rs:125` | Crossfade, not motion interpolation; 1080p debug ~200-300 ms/frame (`docs/EDITING_AUDIT.md:93`) |
| Speed / retime | Pitch-locked audio at constant speed (WSOLA) | `engine/src/timeline/clip.rs:36-44`, `engine/src/audio/time_stretch.rs` | Variable speed curves fall back to tape pitch shift |
| Multicam | Switch active angle = whole-timeline track visibility/mute | `lib/features/editor/providers/editor_provider.dart:1249-1305` | No time-based angle cuts; needs per-clip visibility (`docs/EDITING_AUDIT.md:101`) |
| Multicam | Audio-sync two angles by FFT cross-correlation, confidence-gated, one undo step | `engine/src/analysis/audio_sync.rs`, `lib/features/editor/providers/editor_provider.dart:1317-1377` | Sync only; the full multicam group/cut-point model (`engine/src/effects/multicam.rs:1-245`) is not wired to the app |
| Audio / mixing | Per-track volume, pan, solo, mute, lock; master fader; 8-band EQ + HP/LP; real compressor; ducking; loudness; peak/RMS meters | `engine/src/audio/mixer.rs`, `engine/src/audio/effects.rs:462`, `engine/src/audio/ducking.rs:82`, `engine/src/analysis/loudness.rs`, `lib/features/editor/widgets/audio_mixer_panel.dart` | No automation-envelope UI, no VST/AU, no surround, no audio-only export. Meters are not true-peak |
| Audio / mixing | Waveform display, beat detection, silence analysis | `engine/src/audio/waveform.rs`, `engine/src/analysis/beat_detect.rs:79`, `engine/src/analysis/clip_audio.rs:11-40` | Beat detection is spectral-flux only, mono, no downbeats (`beat_detect.rs:12-17`) |
| Scopes | Real waveform, RGB parade, vectorscope, histogram from the composed frame; BT.709 full-range | `engine/src/analysis/scopes.rs`, `lib/features/editor/widgets/color_scopes_panel.dart`, `docs/PROGRESS.md:82` | Not live during playback (debounced, STALE badge) |
| Proxies | Background 360p/480p/720p proxies, single native worker, cache controls, preview-only adoption | `lib/features/editor/providers/proxy_provider.dart:32`, `engine/src/proxy/generator.rs`, `engine/src/api/mod.rs:998-1001` | Proxy of a rotated source previews sideways (`docs/EDITING_AUDIT.md:101`) |
| Colour | LUT import/apply/intensity, ASC-CDL lift/gamma/gain, colour match, auto balance, legalizer | `engine/src/effects/lut.rs`, `engine/src/api/mod.rs:1081-1089`, `engine/src/effects/color_grading.rs`, `engine/src/analysis/auto_enhance.rs` | LUT is engine-global, not per-clip (`docs/EDITING_AUDIT.md:59`); no HDR/wide-gamut end-to-end |
| Export / interchange | H.264/H.265/VP9/AV1 codecs; MP4/WebM/MOV/AVI/GIF containers; 720p/1080p/4K/social presets; batch queue | `engine/src/export_engine/mod.rs:169-174,223-229`, `engine/src/export_engine/batch.rs`, `lib/features/export/providers/export_provider.dart:483-526` | UI exposes only H.264/H.265 and MP4/MOV (`lib/features/export/presentation/export_screen.dart:516-544`); AAC stereo/mono only (`encoder.rs:1119`); 8-bit YUV420P output |
| Export / interchange | OTIO subset export (gaps, warps flagged, transitions, markers) and portable `.epp`+media archive with CRC | `engine/src/project/otio_export.rs`, `engine/src/project/archive.rs`, `lib/features/export/presentation/export_screen.dart:105-138` | OTIO is an honest subset with an embedded unsupported list (`docs/EDITING_AUDIT.md:92`); not round-trip tested in Premiere/Resolve |
| Export / interchange | Project `.epp` save/load, snapshots/version history, Google Drive file sync | `engine/src/project/`, `lib/features/projects/presentation/snapshot_browser_dialog.dart`, `lib/core/services/google_drive_sync.dart` | Drive sync is backup/sync of project files, not real-time collaboration |
| Templates | 10 built-in templates (Social, Cinematic, Tutorial, Vlog, Business, Celebration, Reel, Product, Travel, Quick Tutorial) with media/text slots | `engine/src/template/mod.rs:183+`, `lib/features/templates/providers/template_provider.dart` | Text slots become Text-track clips; the template audit records a rendering gap for them (`docs/EDITING_AUDIT.md:77`) |

### Present in the engine but not wired to the app

| Module | What it implements | Why it is not counted |
| --- | --- | --- |
| `engine/src/effects/retiming.rs` | 7 ramp interpolations, block-matching optical flow, motion-compensated interpolation | Only referenced by tests and re-exports; the shipped retime is frame blending (`docs/EDITING_AUDIT.md:93`) |
| `engine/src/effects/multicam.rs` | Multicam groups, angles, cut points, angle transitions | No bridge API or UI; the app only switches whole tracks (`editor_provider.dart:1249-1305`) |
| `engine/src/effects/masking.rs` | Shape/luma/chroma masks with feather and boolean composition | `EffectsPipeline` has no Masking arm (`engine/src/effects/mod.rs:299-301`) |
| `engine/src/effects/nested_sequence.rs` | Nested sequence model and manager | No API/UI usage outside its own tests |
| `engine/src/effects/color_space.rs` | 13 transfer functions, ACES primaries, PQ/HLG | Used only by `color_grading`; not in the decode/export path |
| `engine/src/effects/motion_tracking.rs` | Centroid point tracker; planar/camera are documented stubs | Only a single-point FFI entry; no UI, no effect binding |

Also present but not central to the video comparison: PhotoLab (separate surface), project snapshots, batch export of the open project only (`lib/features/editor/widgets/batch_export_queue.dart`), safe-zone overlays, filmstrip thumbnails, duplicate-media reuse, missing-media relink.

## 2. Where it already replaces X

### CapCut (mobile-first; desktop is closer to a pro NLE)

**Verdict: does not**, for CapCut's core audience.

- CapCut's pull is auto captions, background removal, stickers, a music/sound library, templates and a very large effect set. Captions here are SRT/VTT import only (`auto_caption.dart:15-27`) and there is explicitly no AI background removal (`lib/features/settings/settings_screen.dart:579`).
- No bundled music or sound library: `assets/` contains only branding, fonts and icons.
- No sticker renderer is proven (`docs/FEATURE_MATRIX.md:98`); 10 templates versus a marketplace (`engine/src/template/mod.rs:183`).
- Editors Pro wins for users who want manual multi-track editing, real EQ/compressor/ducking, scopes, LUT/LGG and proxies. That is a real but narrower audience than CapCut's.

### VN

**Verdict: for many users**, not all.

- The core manual set is matched or exceeded: split/trim/ripple/roll/slide/slip (`advanced_trim.rs`), speed curves, text animation, transitions, overlays, per-track audio and colour tools.
- The audio/colour/scopes/proxy layer is deeper than VN's.
- VN still wins on auto captions, effect/transition breadth, the music library and template ecosystem, so a VN user who relies on those will not switch.

### LumaFusion

**Verdict: does not.**

- Closest peer on ambition, but LumaFusion has time-based multicam switching, link/group, keyframes on many parameters, HDR/wide-gamut, title templates and a mature, stable mobile timeline.
- Editors Pro has the engine primitives but not the workflows: angle switching is whole-track (`editor_provider.dart:1249-1305`), keyframes cover five properties (`engine/src/timeline/keyframe.rs:266-272`), and link/group is absent (`docs/FEATURE_MATRIX.md:38-39`).

### DaVinci Resolve

**Verdict: does not.**

- Resolve is a node-based colour system with HDR, Fusion compositing, Fairlight audio, collaboration and professional codecs.
- Editors Pro's scopes + LGG + LUT is a useful subset, not a replacement. Masks are not even in the render path here (`engine/src/effects/mod.rs:299-301`), and export is 8-bit BT.709.

### Adobe Premiere (desktop)

**Verdict: does not.**

- Missing HDR, effect-parameter keyframes, masks in the render path, nesting, adjustment layers, motion tracking, professional codecs, collaboration and the plugin ecosystem.
- The interchange story is real but one-way-ish: OTIO export is a documented subset (`docs/EDITING_AUDIT.md:92`), not a parity round trip.

### Adobe Premiere (mobile)

**Verdict: does not.**

- Premiere mobile has auto captions, text-based editing, templates and cloud; those are exactly the gaps here.
- Manual timeline depth is competitive; the AI/consumer layer is not.

## 3. Where it cannot replace them yet

Ranked by how much each one blocks a user from abandoning a leader.

1. **No speech-to-text captions (blocks CapCut, VN, Premiere mobile, Resolve).**
   Caption entry points only import SRT/VTT; the native `transcribe()` is a simulator (`engine/src/audio/transcription.rs:15-18,438-439`).
   Short-form creators rely on auto captions more than on any single feature, and text-based editing depends on the same transcript.

2. **No background removal / subject segmentation (blocks CapCut, VN).**
   Settings states there is no AI background-removal engine (`lib/features/settings/settings_screen.dart:579`); chroma key is the only matte tool.
   A green screen is not the workflow most mobile users have.

3. **No time-based multicam (blocks LumaFusion, Premiere, Resolve).**
   Angle switching is whole-timeline track flags (`editor_provider.dart:1249-1305`) because clips have no per-clip visibility (`docs/EDITING_AUDIT.md:101`).
   The engine already has a multicam group/cut-point model (`engine/src/effects/multicam.rs`); wiring it is mostly a visibility + bridge problem.

4. **Keyframe and mask coverage (blocks LumaFusion, Resolve, Premiere).**
   Keyframes exist for position x/y, scale, rotation and opacity only (`engine/src/timeline/keyframe.rs:177-190,266-272`); effect parameters, mask shapes and colour controls cannot be animated.
   Masks are not applied in the render pipeline (`engine/src/effects/mod.rs:299-301`), so even static masks do nothing today.

5. **Performance and stability at length (blocks everyone).**
   The one measured 4K 18 s → 1080p export took ≤102 s charged, i.e. ~0.18× realtime (`docs/EDITING_AUDIT.md:19`); 4K frames are ~32 MiB each (`docs/PERFORMANCE.md:21`).
   Long-duration A/V sync and large-project memory are unmeasured (`docs/KNOWN_ISSUES.md:113-118`), and x86-64 export is unplayable (`docs/KNOWN_ISSUES.md:12-21`).
   Nobody abandons a leader for slower renders and unmeasured long timelines.

6. **HDR / wide-gamut colour management and professional codecs (blocks Resolve, Premiere, LumaFusion).**
   `color_space` defines 13 transfer functions, ACES primaries and PQ/HLG (`engine/src/effects/color_space.rs:1-39`) but is only used by `color_grading`; decode/export is 8-bit BT.709.
   HDR tone mapping and BT.2020 conversion remain listed engine gaps (`docs/EDITING_AUDIT.md:101`); no ProRes/DNxHR/video RAW encode; AV1 software decode is missing (`docs/PROGRESS.md:117`).

7. **Motion tracking and advanced compositing (blocks Resolve, Premiere, LumaFusion).**
   `motion_tracking` is a documented stub with a centroid tracker only (`engine/src/effects/motion_tracking.rs:3-14`); planar and 3D tracking do not exist.
   Nested sequences and the macro system exist as modules (`engine/src/effects/nested_sequence.rs`) but are not wired into the app.

8. **No true frame interpolation (blocks Resolve, Premiere, CapCut).**
   Optical-flow estimation and interpolation are implemented in `engine/src/effects/retiming.rs:181-265` but only referenced by tests.
   The shipped retime is frame blending (`docs/EDITING_AUDIT.md:93`), which ghosts on fast motion.

9. **Small effect / template / sound / sticker ecosystem (blocks CapCut, VN).**
   35 filters, ~48 looks, 32 transitions, 10 templates, no sticker renderer and no bundled music (`engine/src/effects/filters.rs:16-56`, `engine/src/template/mod.rs:183`, `docs/FEATURE_MATRIX.md:98`).
   Library breadth is a content-operations problem as much as an engineering one.

10. **No link/group editing (blocks Premiere, LumaFusion).**
    No native command or UI (`docs/FEATURE_MATRIX.md:38-39`).
    Basic for interviews, music videos and any synced audio.

11. **No collaboration (blocks Resolve, Premiere).**
    Google Drive sync moves project files (`lib/core/services/google_drive_sync.dart`); there is no shared session, comment, or conflict merge.
    The Drive conflict dialog was removed because the engine strategy is unimplemented (`docs/EDITING_AUDIT.md:75`).

12. **Audio automation, plugins and surround (blocks Resolve, Premiere).**
    An envelope path exists but automation UI and export parity are unverified (`docs/FEATURE_MATRIX.md:112`); no VST/AU, no >2-channel export (`engine/src/export_engine/encoder.rs:1119`).

13. **Consumer polish and title/motion-template ecosystem (blocks CapCut, VN, Premiere mobile).**
    Motion templates are unproven (`docs/FEATURE_MATRIX.md:96`); keyboard-over-grid and other UI issues remain (`docs/KNOWN_ISSUES.md:68-74`).

## 4. AI advantage

Today's AI is thin. `SmartEdit` parses a typed request locally (`lib/features/editor/services/smart_edit_plan.dart`), analyses real source audio for silence trims and beat cuts (`engine/src/analysis/clip_audio.rs:11-40`), and can optionally ask an OpenAI-compatible model for a split/trim proposal behind a consent dialog (`lib/features/editor/services/openai_smart_edit.dart`, `smart_edit_panel.dart:100-119`). A BYOK provider layer with a capability registry exists (`lib/features/ai/domain/ai_provider.dart`). There is **no on-device ML runtime** in the dependency set (`pubspec.yaml`, `engine/Cargo.toml`); any on-device model means adding one (whisper.cpp / sherpa-onnx / ort / tflite via FFI).

### (a) Offline, on-device

| Opportunity | What it unlocks | Feasibility | Existing hooks it would use |
| --- | --- | --- | --- |
| Speech-to-text captions | Auto captions, text-based editing (delete words), filler-word removal, karaoke captions, translation source | **M-L** — bundle a small ASR model (40-150 MB), Rust FFI runtime, word timestamps | PCM from `engine/src/audio/decoder.rs`; replace the simulator at `engine/src/audio/transcription.rs:416-439`; cue model in `transcription_provider.dart`; text clips via `add_text_clip` (`engine/src/api/mod.rs:2786`); SmartEdit plan/undo path |
| Scene / shot detection | Auto-split at shots, chapter markers, rough cut, smarter B-roll | **S-M** — histogram/SSIM differences on decoded frames | `engine/src/decoder/`, `engine/src/analysis/`, markers (`engine/src/effects/markers.rs`), split commands |
| Smart reframe / subject tracking | Automatic 9:16 / 1:1 reframes for social | **M-L** — face/person detector plus smoothing | `engine/src/effects/motion_tracking.rs` (stub to upgrade), transform keyframes (`engine/src/timeline/keyframe.rs`), `fit_to_canvas` in `engine/src/renderer/mod.rs:427` |
| Auto ducking | Music ducks under speech without manual config | **S** — ducking DSP already exists; needs voice-activity detection | `engine/src/audio/ducking.rs:82`, `engine/src/audio/mixer.rs` |
| Silence / filler removal | Tight talking-head and podcast edits | **S** (silence already ships) — extend with ASR filler detection | `engine/src/analysis/clip_audio.rs:40`, `SmartEditPlan` review/apply |
| Auto B-roll suggestion | Suggest inserts from the media bin at keywords or scene changes | **M-L** — needs scene detection, transcript and media indexing | Media library APIs in `engine/src/api/mod.rs`, markers, overlay `add_overlay` |
| Beat detection / beat-sync | Magnetic beat snapping, auto-cut on beats, templates that cut to music | **S** (already ships in analysis) — surface it on the timeline | `engine/src/analysis/beat_detect.rs:79`, `clip_audio.rs:29`, markers |
| Voice isolation / audio NR | Cleaner dialogue | **M** — RNNoise-class model is small | Audio mix path (`engine/src/audio/mixer.rs`), noise-reduction precedent in the video pipeline |

### (b) Consent-gated cloud

| Opportunity | What it unlocks | Feasibility | Existing hooks / guardrail |
| --- | --- | --- | --- |
| Generative video fill / extend / outpainting | Reframe to a new aspect, remove objects, extend shots | **L** — provider-dependent, cost per render | Export frame path (`engine/src/api/mod.rs:1844`), `lib/features/ai/` adapters (Replicate, fal, OpenAI, ...), consent pattern `smart_edit_panel.dart:100-119` |
| Heavy upscale / restoration | 4K masters from 1080p, denoise/deblur | **M-L** | Export pipeline; post-pass on rendered frames; provider layer |
| Cloud ASR (accuracy / languages) | Captions where the on-device model is weak | **S-M** | Same caption hooks as (a); send audio only with explicit consent |
| Generative music / SFX / TTS | Royalty-free beds, voiceover, sound design | **M** | AI provider capability flags (`ai_provider.dart:499-544`), audio import path |
| LLM edit assistant (already partial) | Conversational editing beyond split/trim | **S-M** | `openai_smart_edit.dart`, `SmartEditPlan.fromProvider` (validated schema) |

**Guardrails that already exist:** the user must hold a BYOK key, the execution mode gates connected calls (`aiExecutionModeProvider`, `lib/features/ai/providers/ai_providers.dart:20`), and the SmartEdit consent dialog states exactly what is sent and that media stays on device (`smart_edit_panel.dart:100-119`). Any generative-video feature must reuse that pattern.

**Do not claim yet:** "AI captions", "AI background removal", "subject tracking" or "AI slow motion". The first two do not exist, and the last two are stubs or unwired (sections 1 and 3).

## 5. Prioritized roadmap

| Priority | Item | Why | Impact | Effort | Offline-native |
| --- | --- | --- | --- | --- | --- |
| **P0** | On-device ASR captions + text-based editing | The single biggest reason short-form creators stay on CapCut/VN/Premiere mobile | High | L | Yes |
| **P0** | Time-based multicam (per-clip visibility) | Turns a demo into a real multicam editor; unlocks LumaFusion/Premiere switchers | High | M | Yes |
| **P0** | Wire masks into the render path; keyframe effect params | Closes the credibility gap between "pro engine" and everyday compositing | High | M | Yes |
| **P0** | Link/group clips | Basic expectation for interview and music edits | High | S-M | Yes |
| **P0** | Long-timeline performance + export throughput | ~0.18× realtime measured; users will not abandon a leader for slower renders | High | M-L | Yes |
| **P1** | Background removal / subject segmentation | Table stakes on CapCut/VN | High | L | Yes |
| **P1** | Smart reframe (subject tracking) | Auto 9:16 is a default expectation | High | M | Yes |
| **P1** | Scene detection + auto B-roll | Big time saver; feeds templates | Med-High | M | Yes |
| **P1** | Optical-flow retime (wire the existing code) | Real slow motion instead of ghosting blend | Med | M | Yes |
| **P1** | HDR / wide-gamut output + BT.2020 tone map | Blocks pro users; module foundations already exist | Med-High | L | Yes |
| **P1** | Auto ducking from VAD | Cheap win on an existing DSP | Med | S | Yes |
| **P1** | Sticker renderer + bundled music/sound library + template marketplace | Closes the consumer-ecosystem gap | High | L | Partly (library storage) |
| **P1** | Cloud generative fill/upscale behind consent | Differentiator, but only safe after P0 trust | Med | L | No (consent-gated) |
| **P2** | Planar tracking / camera solve | Pro compositing | Med | L | Yes |
| **P2** | Collaboration (shared sessions, comments, merge) | Enterprise/team pull | Med | L | No |
| **P2** | Nested sequences / adjustment layers | Pro structure | Med | M | Yes |
| **P2** | Pro codecs (ProRes/DNxHR/RAW video) + AV1 software decode | Finishing interchange | Med | M-L | Yes |
| **P2** | AI music / TTS / SFX generation | Content creation, not editing | Low-Med | M | No |
| **P2** | 3D / Fusion-class compositing | Only if the product aims at Resolve | Low | XL | Yes |

**Sequencing logic:** P0 items are the ones a user would name when asked "why did you go back?". P1 items deepen the moat (AI that works offline, pro finishing). P2 items are market-expansion bets that should not delay P0 trust.

**Explicitly not scheduled:** anything that depends on a cloud render for the core edit/preview/export path. The recorded product decision keeps core editing offline and native, with cloud AI only as an opt-in premium layer (`docs/PROGRESS.md:66`).

## Appendix: evidence index by area

- Timeline/edit model: `engine/src/timeline/{mod,clip,track,edit,command,keyframe,speed_curve,advanced_trim}.rs`
- Render/composite: `engine/src/renderer/mod.rs`, `engine/src/effects/{mod,transitions,filters,compositing,masking}.rs`
- Colour: `engine/src/effects/{color_grading,color_space,lut,legalizer}.rs`, `engine/src/analysis/{scopes,auto_enhance}.rs`
- Audio: `engine/src/audio/{mixer,effects,ducking,decoder,time_stretch,waveform,transcription}.rs`, `engine/src/analysis/{loudness,beat_detect,clip_audio,audio_sync}.rs`
- Export/interchange: `engine/src/export_engine/{mod,encoder,hardware_encoder,batch}.rs`, `engine/src/project/{otio_export,archive}.rs`
- App surfaces: `lib/features/editor/**`, `lib/features/export/**`, `lib/features/templates/**`, `lib/features/ai/**`
- Status docs: `docs/EDITING_AUDIT.md`, `docs/PROGRESS.md`, `docs/FEATURE_MATRIX.md`, `docs/KNOWN_ISSUES.md`, `docs/PERFORMANCE.md`
