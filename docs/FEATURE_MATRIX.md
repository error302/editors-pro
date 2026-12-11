# Editors Pro — Feature Matrix

**Snapshot** 11 December 2026
**Evidence sources** host runs in [PROGRESS.md](PROGRESS.md),
`docs/ANDROID_EDITOR_AUDIT_2026-11-21.md`, `docs/EDITING_AUDIT.md`, and the
source tree.

## Status legend

| Mark | Meaning |
| --- | --- |
| ✅ | Device-verified on the named Android build/device |
| 🟢 | Host-verified by automated tests; device walkthrough not repeated on this source |
| 🟡 | Implemented in source; not yet verified end-to-end |
| 🟠 | Partial implementation or known coverage gap |
| 🔴 | Simulated or not wired to real media; must not be advertised as complete |
| ⬜ | Missing |

Device evidence below is historical (Galaxy S22, Android 15, ARM64; 16 KB
x86-64 emulator) unless a row explicitly cites the current host run. No Android
device was attached during the 6 December 2026 session.

## Video Studio

| Feature | Status | Evidence / boundary |
| --- | --- | --- |
| Android content-URI import (video/audio/image) | ✅ | S22 walkthrough; `StorageIntegration.kt` |
| Direct Android gallery multi-select + real media cards/thumbnails | 🟢 | Photo Picker remains the immediate gallery; `MediaAssetGrid` renders real decoded thumbnails/duration/resolution with bounded background generation. Current-build device walkthrough pending |
| Background high-resolution preview proxies | 🟢 | Single native worker, stale-result rejection, preview-only adoption and reopen reuse; export forces originals. Pending-count badge over preview + Settings cache controls. Rust proxy tests pass; device timing pending |
| Filmstrip thumbnails / duplicate reuse / missing-media relink / import progress | 🟢 | Tiles at real timestamps; sampled-hash duplicate reuse; relink by stable ID; per-file progress overlay. Host tests pass; device walkthrough pending |
| Composed preview from Rust renderer | ✅ | S22 decoded preview/export parity on fixtures |
| Split at playhead | ✅ | Native + S22 |
| Trim start/end, ripple delete | ✅ | Mobile toolbar; native workflow tests |
| Roll and slide edits | 🟡 | Native tests; mobile walkthrough open |
| Reorder, duplicate, delete clips | 🟡 | Toolbar + native commands; not all gesture paths device-verified |
| Replace clip source | ✅ | Packaged S22 fixture: Undo/Redo/save/reopen and decoded export; installed UI walkthrough pending |
| Clip gain 0–200 % and clip mute | ✅ | Decoded AAC measured half gain and 0.00000 mute; installed UI walkthrough pending |
| Link/unlink audio | ⬜ | No native command or UI found |
| Clip/track grouping | ⬜ | Not implemented |
| Track lock and clip lock | 🟡 | Model + UI; enforcement coverage partial |
| Multi-layer overlays with placement/opacity | ✅ | S22 overlay fixture survived Undo/Redo/save/reopen |
| Transform/scale/rotate keyframes | 🟠 | Keyframe graph UI exists; preview/export parity not fully evidenced |
| Frame stepping and ruler scrub | 🟡 | Timeline UI exists; exact-frame device check open |
| Track visibility/mute | ✅ | Audio mute verified in decoded output; video visibility native |
| Snapping | 🟡 | Implemented; gesture evidence limited |
| Speed curves | 🟡 | Native speed commands; UI/replace interaction restricts variable-speed replacement |
| Undo/redo for edits | ✅ | S22 walkthroughs across split, overlays, replacement, clip audio |
| Save/reopen project | ✅ | S22 and native round trips |
| Import/autosave/recovery under interruption | ✅ | S22 force-stop at 81/540 frames; relaunch surfaced retry and published 540 frames |
| ARM64 H.264/AAC export | ✅ | S22 decoded to EOF, stereo AAC |
| x86-64 H.264/AAC export | 🔴 | Platform encoder stalls on 16 KB emulator; recoverable timeout returns and cleans staging, no playable file |
| Encoder-timeout recovery in app UI | 🟡 | Native timeout verified (≈9.6 s); foreground-service teardown/retry walkthrough open |
| Gallery publication and private-copy cleanup | ✅ | S22 MediaStore path + checksum/cleanup evidence |
| Low-storage/disk-error handling | 🟠 | Guards exist; device matrix incomplete |
| Long-duration A/V sync | 🟠 | 100 ms chunk mixing tested; long-duration device run open |

## Home and project library

| Feature | Status | Evidence / boundary |
| --- | --- | --- |
| Project grid (2 cols phone / 3 tablet / 4 wide) | 🟢 | Widget tests at phone/tablet sizes |
| Full-width New video tile (no FAB over content) | 🟢 | `device-home-after2.png` on SM-S901U; `app_test` |
| Evenly spaced quick tools (PhotoLab, Presets, Search) | 🟢 | Device screenshot; no clipped chips at 393 dp |
| New Project bottom sheet | 🟢 | Widget tests, keyboard-aware padding |
| Borderless project tiles, cropped 16:9 artwork, metadata on canvas | 🟢 | Device screenshot; `BoxFit.cover` in gallery only |
| Thumbnail / duration / edited date / overflow | 🟢 | Project card |

## Design system and editor shell

| Feature | Status | Evidence / boundary |
| --- | --- | --- |
| Canonical tokens (`studio_tokens.dart`) | 🟢 | Used by dock, Effects, timeline, header, home |
| Motion primitives (`studio_motion.dart`) | 🟢 | Press squash/spring, staggered entrance, segmented pill, 48 dp targets, reduced-motion aware |
| Effects Studio visual library (Looks / Visual FX / Stack / Saved) | 🟢 | Widget tests + `effects-looks/visual-fx-393x852.png`; device walkthrough open |
| All Tools searchable drawer | 🟢 | 15 destinations mapped to real panels; `all-tools-393x852.png` |
| Single contextual dock with All tools | 🟢 | `editor-dock-393x852.png`; `editor_workspace_test` tap sizes ≥ 48 dp |
| Complete header timecode, never truncated | 🟢 | `FittedBox` + threshold, adaptive test at 640 × 360 @1.5 text |
| Timeline stays usable with inspector open (132 dp) | 🟢 | Adaptive workspace tests |
| Per-effect graded thumbnails | 🟠 | Tiles show the clip's real frame; canvas is the graded preview |
| Persisted effect favourites / recents | 🟠 | Session-scoped only |

## Effects, transitions, color, text

| Feature | Status | Evidence / boundary |
| --- | --- | --- |
| Brightness/looks/manual grading | ✅ | S22 graded fixture |
| Distinctive effects (grain, halation, chromatic aberration, VHS, light leak, duotone, bleach bypass, tilt-shift, glitch, posterize) | 🟢 | 21 native filters + 8 new looks; deterministic pixel-change tests; device preview check pending |
| Preview playback rate | 🟡 | 66 ms cap removed (16 ms tick + in-flight suppression); single AV clock, serialized transitions, ready proxies feed preview while export uses originals; phone timeline auto-fits zoom with smooth 30%-anchor follow. ~1× measured on S22; repeat monotonic check with new APK pending |
| Real scopes (waveform/vectorscope) | 🟢 | `engine/src/analysis/scopes.rs`, bridge `computeScopes`, wired in editor |
| LUT import/apply | 🟡 | Native LUT path; device preview/export parity unqualified |
| Per-clip color controls and recipes | 🟢 | Native effect recipe + tests |
| Fade/dissolve transition | ✅ | S22 decoded blended midpoint; shared compositor |
| Directional wipe / horizontal slide | 🟡 | Native transition implementations/tests; full device parity matrix open |
| Other advertised transition families | 🟠 | Inventory vs renderer support must be reconciled before advertising |
| Text overlays | ✅ | S22 rendered text in export |
| Editable titles/motion templates | 🟠 | Text editing exists; motion templates not proven |
| Subtitle import/export and timing after speed changes | 🟠 | Partial; not verified end-to-end |
| Stickers | ⬜ | No renderer integration proven |
| Chroma key/masks/compositing beyond overlays | 🟠 | Some native pieces; not all exposed/verified |
| Stabilization/tracking/optical flow | ⬜ | Not implemented |

## Audio

| Feature | Status | Evidence / boundary |
| --- | --- | --- |
| Stereo import and AAC export | ✅ | S22 distinct tones at 48 kHz, silence outside clips |
| Per-track volume, mute, solo, pan | 🟢 | Native mixer + tests; device mix walkthrough open |
| Per-clip volume/mute | ✅ | Decoded S22 fixture |
| Per-track EQ bands + HP/LP | 🟢 | `apply_interleaved_eq` real DSP; native tests; device parity open |
| Compressor | 🔴 | UI simulates gain reduction on a timer; settings are not applied to samples |
| Noise reduction | 🔴 | UI state only; no native noise-reduction DSP found |
| Fades and volume automation | 🟠 | Envelope path exists; full automation UI/export parity unverified |
| Voiceover ducking (sidechain) | ✅ | S22 amplitudes 0.4280 → 0.1118 → 0.4269; live inspector walkthrough open |
| Loudness (LUFS/RMS/true peak) | 🟢 | `engine/src/analysis/loudness.rs`; `get_current_loudness` polled by UI |
| Real per-track/master peak-RMS meters | 🟢 | Native `measure_audio_meters` + `get_current_meters` with a monotonic sequence so paused playback decays; phone + desktop toggles; Semantics values; 15 mixer + 7 widget tests; device visual check pending |
| Beat detection workflow | 🟢 | Native beat timing tests; UI/device evidence partial |
| A/V synchronization across 100 ms chunks | 🟢 | Native audio channel tests; long-run device check open |

## PhotoLab

| Feature | Status | Evidence / boundary |
| --- | --- | --- |
| Standalone project browser and recipes | 🟢 | PhotoLab test suite |
| Crop, quarter-turn, flip | ✅ | Native + S22 |
| Exposure/contrast/saturation/warmth | ✅ | Native preview/export parity; linear-light math |
| Nondestructive original preservation | ✅ | Original-byte hash checks |
| Clone retouch with alpha preservation | ✅ | S22 both ABIs retained destination alpha |
| Linear/radial masks, feathering, stacking | 🟢 | Native tests; device touch walkthrough open |
| Batch color presets | 🟢 | Native/test coverage; partial-failure UX open |
| High-resolution JPEG/PNG export | 🟢 | Native tests; 24 MP import cap, metadata stripped |
| RAW/HDR import and full color management | ⬜ | Explicitly out of current scope |
| Gallery export of edited photos | ✅ | S22 Gallery path tested separately from native render assertions |
| Local text-shortcut photo suggestions | 🟢 | Typed adjustments, preview-safe, one undo step |
| Optional OpenAI photo suggestions | 🟡 | Mock transport covered; live requires owner key/model |

## AI and SmartEdit

| Feature | Status | Evidence / boundary |
| --- | --- | --- |
| Secure BYOK credential storage | 🟢 | Android backup exclusion; redaction tests |
| OpenAI client and settings | 🟡 | Implemented; live provider not validated this session |
| Video SmartEdit typed plan/review/apply | 🟢 | Mock/native batch tests; device walkthrough open |
| One-transaction undo for SmartEdit batch | 🟢 | Native tests |
| Local SmartEdit audio analysis | 🟠 | Rust analyzes real source audio and proposes reversible edge trims and beat cuts |
| Real speech transcription | 🔴 | All production caption entry points reject requests until a speech model is integrated |
| Editable captions from real transcription | 🔴 | Depends on real transcription |
| Optional model packs and Model Centre | ⬜ | Pending pinned model artefacts, licensing records and device tests |
| Additional providers/models | ⬜ | Not implemented |

## Platform, release, and operations

| Feature | Status | Evidence / boundary |
| --- | --- | --- |
| Debug-signed release APK build | ✅ | Historical hash `7F1824AF…E609`; rebuild required after current changes |
| APK verifier (signature, 16 KB ELF/ZIP alignment) | ✅ | 26 libraries across ARM64/x86-64 |
| FFmpeg LGPL profile + patch stamps | 🟢 | Both ABI stamps matched patch hash; freshness must be rechecked |
| Owner release signing / AAB | ⬜ | Owner-controlled; not produced |
| Google Play Billing, entitlements, ads and Creative Store | ⬜ | Product IDs and release gates in [MONETIZATION.md](MONETIZATION.md) |
| Play Store listing, Data safety, content rating | ⬜ | Requires owner inputs |
| CI workflow | 🟠 | Exists; current green status not verified this session |
| Crash/ANR telemetry with consent | ⬜ | Not implemented |
| Accessibility (TalkBack/contrast/touch targets) | 🟠 | Widget coverage partial; real-device audit pending |
| Localization/RTL | 🟠 | Multiple ARB locales exist; full UI/RTL audit pending |

## Honesty rules for this matrix

- Do not move a row to ✅ without a named device, build hash, fixture, and
  decoded-output assertion.
- A passing widget test proves UI logic, not media output.
- A passing native fixture proves the engine, not the installed app path.
- Simulated rows (🔴) stay visible until the real implementation lands.
