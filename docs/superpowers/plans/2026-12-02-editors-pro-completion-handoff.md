# Editors Pro Completion Handoff

**Prepared** 2 December 2026  
**Workspace** `C:\Users\user\Desktop\EDITORS-PRO`  
**Observed branch** `codex/android-apk-build-fix` at `a0b20f14` with a substantial working-tree diff  
**Product specification** [Editors Pro master engineering prompt](<C:/Users/user/.codex/attachments/b17292d4-f2a8-4adb-8257-b5a1e9f0985a/Pasted text.txt>)

**Goal** Build and verify an original Android production studio that can carry a creator from footage and photos through editing, review, and delivery. Video Studio, PhotoLab, and optional AI Studio must work together. Manual editing must be usable offline without an account, API key, or forced watermark.

**Architecture** Flutter and Riverpod own interaction, project navigation, and job presentation. Rust owns timeline edits, effects, rendering, and durable project state. Kotlin owns scoped import and publication, Android lifecycle integration, and platform capabilities. FFmpeg and Android MediaCodec supply codec paths. Extend these boundaries through working vertical slices.

**Handoff to the next agent** Read the master prompt, this file, and the latest entries in [the live Android audit](../../ANDROID_EDITOR_AUDIT_2026-11-21.md) before editing. Start at the first open work item in Phase 1 after refreshing Phase 0. Work through Phases 0–8. For each slice, wire the user action, verify it changes actual media, exercise persistence and undo where applicable, and capture the result. Update the live audit with the artifact hash, platform, test command, fixture, and outcome. Carry a concrete external dependency forward while completing independent work.

## Operating rules

- Work from the current checkout. Check `git status --short --branch`, `git diff --stat`, `git diff --cached --stat`, and active build processes first. The working tree contains implementation from several sessions. Preserve tracked, staged, untracked, and user-owned work. Coordinate one writer for shared source. Use a narrow path allowlist for staging if a commit is requested.
- Build the app users can open. A library function, a mocked widget, a provider returning success, and an alignment check each establish different facts. Mark only the verified behavior as complete.
- Keep project and source media intact on failures, cancellations, migrations, and retries. Preserve IDs, backward compatibility, and normal entry points. Migrate old projects through the standard loader. Keep native edit and render semantics shared by preview and export.
- Use an original visual system. Use Pinterest and competitor workflows for inspiration when doing the requested redesign. Keep the preview, playhead, timeline, and editing tools accessible together. Put frequent editing operations near the timeline and put adjustments in a scrollable dock.
- Treat test media as disposable. Generate small synthetic fixtures in uniquely named host and device directories. Remove exact test paths after verification, including project fixture copies, pulled media, unused screenshots, and byte-identical duplicate APKs. Keep source assets, user projects, shared files, and valuable test logs. Use an exact allowlist and resolved-path check for recursive cleanup. Audit unrelated storage read-only unless exact targets are authorized.
- Keep API keys and provider tokens out of code, logs, fixtures, screenshots, and handoff notes. Use synthetic media for provider testing unless the user authorizes a clearly described upload. Keep signing keys owner-controlled.
- Maintain the repository's pinned Android toolchain and FFmpeg licensing profile. Check the current SDK and official release requirements when approaching Play submission. Do not bypass the build freshness guard or replace the media stack with a different license profile.

## Resume from this state

| Item | Evidence and current action |
| --- | --- |
| Installed S22 build | The exact debug-signed APK at `build/app/outputs/flutter-apk/app-release.apk` has SHA-256 `7F1824AFF285A268D89ECCB09E4F80A843F01C693D47B49D7ECD32233323E609`. The in-place install matched the hash, data directory, and first-install time. The S22 was in use, so no foreground walkthrough was performed for this build. |
| Proven video workflows | Earlier S22 walkthroughs covered direct split and trim, undo and redo, save/reopen, manual grading, multiple overlays with independent layout and opacity, verified H.264 export, Gallery publication, and removing the private copy while preserving the Gallery checksum. Treat each as evidence for the fixture in the audit. |
| 16 KB x86-64 runtime | The test APK cold-launched. Full layered H.264/AAC timed out on the 16 KB emulator. Direct NDK tests reproduced the same Android H.264 component stall with four inputs queued and no output. It occurred with aligned and unaligned heights, two frame rates, and YUV420P and NV12 via FFmpeg. This isolates the affected component on that runtime. |
| Codec timeout change | The exact APK cold-launched on the 16 KB x86-64 emulator. Its packaged native engine returned the recoverable encoder error in 9.6 seconds, deleted staging, left no final video, and still rendered the edited preview. The foreground-service recovery UI, retry through the app, and playable H.264/AAC on supported x86-64 devices remain open. See `build/feature-audit/clip-edit-audio-x86-16kb-apk.log`. |
| FFmpeg build and APK packaging | Both pinned FFmpeg builds matched the patch fingerprint. The exact APK passed signature verification and 16 KB ELF and ZIP alignment checks for 26 libraries across both ABIs. The duplicate APK, temporary ARM64 backup, device media fixtures, and disposable emulator were removed. The isolated brightness benchmark rerun passed both tests. |
| Replace source and clip audio | The packaged ARM64 fixture verified source replacement through Undo/Redo, save/reopen, preview, and a decoded 159-frame H.264 export with two overlays. Decoded stereo AAC verified half-volume and clip mute. PhotoLab clone and alpha passed on both ABIs. The normal installed-app walkthrough of these controls remains open. See `build/feature-audit/clip-edit-audio-s22-apk.log`. |
| Voiceover ducking | The current source mixes a timed voice sidechain, lowers the background, preserves the voice, and reads and saves the inspector setting. The Windows native suite passed 1,020 library tests and three audio integrations, including chunked mixing and save/reopen. The focused Flutter inspector test and the 464-test ducking baseline passed. The native S22 AAC fixture measured music amplitude of 0.4280 before voiceover, 0.1118 during voiceover, and 0.4269 afterward. See `build/feature-audit/audio-ducking-s22.log` and `engine/tests/audio_channel_test.rs`. A live inspector walkthrough remains open on the current build. |
| General automation | The previous packaged baseline passed 463 Flutter tests and Flutter analysis with zero errors and warnings. Analyze and test the latest source again. The Windows Rust library suite is built without optional codec features. Use a separate Android FFmpeg run for encoded-media claims. |

If a running process is gone, check its terminal output, modification times, container exit status, and both ABI stamps before deciding to resume or rebuild. The build wrapper must find the current patch hash in `engine/ffmpeg-android-lgpl/lib/arm64/mediacodec-patch.sha256` and `engine/ffmpeg-android-lgpl/lib/amd64/mediacodec-patch.sha256`. Check both stamps against `Get-FileHash scripts/ffmpeg-mediacodec-stall-timeout.patch`. A hash stamp plus a playable export and a verified APK are separate gates.

## Code map

| Area | Main files and checks |
| --- | --- |
| Editor and timeline | `lib/features/editor/presentation/editor_screen.dart`, `providers/editor_provider.dart`, `widgets/editor_toolbar.dart`, `widgets/timeline_panel.dart`, `widgets/mobile_clip_tools.dart`, `widgets/inspector_panel.dart`, and `widgets/overlay_layout_panel.dart` below `lib/features/editor`. Rust commands live in `engine/src/timeline` and `engine/src/api/mod.rs`. Check `engine/tests/clip_edit_workflow.rs`, `mobile_clip_dispatch_test.rs`, and `canvas_composition_test.rs` in the same test directory. |
| Effects, transitions, color, and audio | `engine/src/effects`, `engine/src/renderer/mod.rs`, `engine/src/audio/mixer.rs`, `engine/src/audio/ducking.rs`, and `engine/src/api/effect_recipe.rs`. Flutter surfaces include `effect_catalog.dart`, `transition_picker.dart`, and `color_scopes_panel.dart` in editor widgets. Check `engine/tests/audio_channel_test.rs` and `saved_render_state_test.rs`. |
| Persistence | `lib/core/services/project_repository.dart`, `lib/features/projects/providers/project_provider.dart`, `engine/src/project/mod.rs`, and `engine/src/project/format.rs`. Use saved project round trips and a clean preview-engine instance. |
| Export and Android storage | `lib/features/export`, `lib/core/services/export_job_journal.dart`, `lib/core/services/export_staging_recovery.dart`, `engine/src/export_engine`, and `android/app/src/main/kotlin/com/editorspro/editors_pro/StorageIntegration.kt`. Verify content URI ingestion, staging, final publication, and recovery. |
| PhotoLab | `lib/features/photo_lab/presentation/photo_editor_screen.dart`, `photo_lab_screen.dart` in the same directory, `lib/features/photo_lab/data/photo_recipe.dart`, `photo_project_repository.dart`, `photo_look_store.dart`, and `engine/src/photo_lab.rs`. Tests live in `test/features/photo_lab` and `engine/tests/photo_lab_test.rs`. |
| Optional AI and SmartEdit | `lib/core/services/openai_edit_client.dart`, `lib/features/photo_lab/presentation/photo_ai_settings_screen.dart`, `lib/features/editor/services/openai_smart_edit.dart`, `smart_edit_plan.dart` in the same directory, and `lib/features/editor/widgets/smart_edit_panel.dart`. Native dispatch is in `engine/src/api/ffi_dispatch.rs` and the Dart bridge in `lib/src/rust/api/bridge_api.dart`. |
| Build and QA | `scripts/build_android_release.ps1`, `scripts/build_ffmpeg_android.ps1`, `scripts/build_ffmpeg_android.sh`, `scripts/verify_android_apk.ps1`, `scripts/test_android_audio.ps1`, `scripts/verify_android_overlay_export.py`, and `.github/workflows/ci.yml`. The release checklist lives in `docs/SUBMISSION_READINESS.md`. Its historical failures need current evidence. |

## Phase 0 · Establish the working baseline

- [ ] Confirm the latest checkout, device inventory, available storage, signed APK hash, and live build state. Pair with the main Wireless debugging connection endpoint only if the connection is gone. Pairing credentials never belong in logs or Markdown. Avoid foreground input while the owner uses the phone.
- [ ] Read sections 1–23 of the master prompt. Maintain an acceptance ledger for every named feature and gate with a status, normal entry point, test fixture, and evidence. Start with the concrete baseline above and reconcile newer build logs.
- [ ] Reproduce Windows host tests, Flutter analysis and tests, and a known Android workflow before changing major architecture. Keep prior ABI, signing, and native safety gates intact.

**Exit gate** A new agent can identify the exact installed build, checkout, active work, and tested limits without relying on prior chat history.

## Phase 1 · Finish the core editing and reliability loop

- [ ] Finish app-level encoder recovery. The fresh package and bounded native failure checks passed. On the affected runtime, also drive the regular export UI and verify foreground-service release, project preservation, and retry without an empty or partial MP4.
- [ ] Prove playable H.264/AAC export for supported x86-64 devices using a known-good codec runtime or a reviewed compatible fallback. Keep the failing encoder fixture to verify recovery. If considering an alternate codec or library, validate licensing, actual device availability, encoded output, and user-visible export settings before offering it. Keep the S22 workflow working.
- [ ] Use the passing native S22 ducking fixture as a baseline, then verify the actual inspector control in the new app. Use distinct stereo tones or known speech and music, save/reopen, and decode an export. Voice must remain audible while backgrounds ramp down and recover. Check mute, solo, stereo balance, and consistency across 100 ms audio chunks.
- [ ] Run a practical mobile edit on real moving clips with audio. Import, select, split, trim, ripple trim, roll, slip, slide, reorder, duplicate, replace, link or unlink audio, group, and lock. Run both playhead shortcuts and contextual controls. Ensure overlap ambiguities are clear, exhaustion of source footage is rejected atomically, and undo/redo produces the expected sequence.
- [ ] Exercise multiple video, image, text, and audio layers in one project. Validate top-to-bottom stacking, partial overlap, transforms, opacity, keyframes, track visibility, muting, snapping, and frame stepping. Compare chosen frames and audible samples between preview and export.
- [ ] Verify real import, autosave, recovery, and delivery for Android URI copies, unavailable media, low storage, cancellation, foreground restrictions, process death, disk errors, and retry. Keep Gallery and private-file cleanup separately verified. Run older project fixtures before promoting schema changes.
- [ ] Measure preview latency, memory, and encode speed on a representative larger project using repeatable fixtures. Investigate regressions in production paths and document actual output resolution, rate, decoding path, and device. Validate long-duration audio/video synchronization.

**Exit gate** A creator can complete an offline edit with sound and overlays, return to it after interruption, and export a playable file. Failure and retry are deterministic, and the supported device matrix has a verified path.

## Phase 2 · Complete real effects, filters, transitions, text, and sound

- [ ] Keep the proven brightness, looks, and layout workflows. Expand grading as editable per-clip controls using the shared native graph. Validate LUTs, working color space, scopes, supported camera log transforms, and limiter ranges on calibrated synthetic inputs and camera footage. Test preview/export parity and ensure unsupported HDR formats are not advertised.
- [ ] Inventory the catalog against native render support. Wire each advertised effect to validated parameters, actual pixels, recipe persistence, reset, undo, and an encoded comparison. Prioritize useful color and detail effects, masks, chroma key, compositing, and keyframes. Stabilization, tracking, temporal effects, and optical flow require independent live device evidence.
- [ ] Complete the transition workflow with duration, easing, trim awareness, cut preview, and rendered output. Verify dissolves, fades, directional wipes, slides, and remaining advertised families at start, midpoint, and end. Check short clips, neighboring overlaps, frame rates, reorder/undo, and export endpoints.
- [ ] Finish editable titles, motion and templates, subtitle import/export, timing and styling, safe areas, and supported scripts. Compare title positions and subtitle timing after speed changes, save/reopen, and decoded output. Real transcription belongs to Phase 6 with explicit consent. Keep simulated captions out of production claims.
- [ ] Finish volume automation, channel mapping, pan, EQ, fades, mute/solo, ducking, noise tools, meters, and beat workflows as advertised. Test decoded stereo and encoded synchronization with known tones, speech, trims, gaps, and transitions.

**Exit gate** Each available tool changes actual media, survives project reopen, and produces the same intended result in preview and an export. Unfinished controls have an explicit availability boundary.

## Phase 3 · Complete standalone PhotoLab

- [ ] Preserve the standalone project browser, nondestructive recipes, crop/rotate, masks, clone spots, original file integrity, image export, and color-preset batching already in source. Complete camera and gallery inputs, orientation, metadata handling, alpha, high-resolution PNG/JPEG, and Gallery export. Use fixtures with EXIF rotation, transparent edges, a large photo, and corrupted data.
- [ ] Complete the touch workflows for selective linear/radial masks, feathering, stacking, retouch size and sample placement, undo/redo, and optional supported layers. Verify the same recipe at preview and export sizes and prove the original file hash is unchanged.
- [ ] Verify reusable presets and batch application against edited projects, including partial failures, retries, conflicting edits, and safe project removal. Assert preset changes are constrained to the intended recipe fields. Connect compatible color controls to Video Studio through shared native calculations.
- [ ] Prove the complete standalone workflow on a physical Android device, including reopen and published image verification. Keep memory checks for high-resolution inputs.

**Exit gate** PhotoLab can take original photos through selective editing and real image delivery without a video timeline or AI dependency.

## Phase 4 · Deliver the mobile editing experience

- [ ] Establish one visually distinct design system. Keep project actions at the top, the preview centered, time navigation visible, and the main editing actions near the timeline. Keep drawers, inspectors, keyboard, and system insets from covering controls.
- [ ] Build **Quick Edit** as a guided import, cut, look, audio/text, and export path. Build **Pro Studio** with expanded tracks, scopes, advanced trimming, keyframes, masks, and settings. Share the same project state and native commands so switching modes preserves every edit.
- [ ] Test narrow phone portrait, phone landscape, tablets, high font scale, TalkBack focus and labels, contrast, touch targets, keyboard Insets, RTL, and every supported language. Use the existing adaptive and mobile inspector tests plus a real-device walkthrough. Review overlays and color controls on touch, with the timeline continuously accessible.
- [ ] Run a timed creator task using ordinary source material. Verify quick discovery of Split, Trim, Overlay, Presets, Color, Undo, and Export. Use real feedback for the next layout refinement.

**Exit gate** A person unfamiliar with the app can finish a basic clip unaided, and an experienced editor can access advanced tools without losing the preview or playhead.

## Phase 5 · Complete optional BYOK infrastructure

- [ ] Preserve the existing OpenAI client and settings entry. Introduce a capability contract shared by video and photo, backed by provider-specific adapters. Verify supported providers and endpoints from their current official documentation. Enable a provider/model/action only after capability, valid request, response parsing, and errors are covered.
- [ ] Provide credential setup, secure local storage, key removal, connection testing, model discovery or curated capability data, and per-provider configuration. Verify key redaction, backup exclusions, explicit network consent, timeout/cancellation, bounded retry, rate-limit behavior, and approximate cost/usage disclosures.
- [ ] Use mocked transport with exact typed fixtures for routine tests. Exercise a real provider only with an authorized account and user-approved cost and media scope. Test revoked keys, unsupported models, user-denied upload, offline startup, and complete local editing with no credentials.

**Exit gate** A configured provider can deliver an approved capability through a verified adapter. All manual editing and export work when the provider is missing, offline, or rejected.

## Phase 6 · Complete SmartEdit and real analysis

- [ ] Extend the existing typed SmartEdit plans and reviewed cuts. Convert natural-language requests into allowlisted, bounded commands referencing current project and clip IDs. Validate track bounds, supported operations, source duration, locks, and provider input size. Treat all model output as untrusted data.
- [ ] Build a proposed-edit preview and explicit confirmation, with one transactional undo for the entire batch. Abort the entire plan on invalid or stale references. Verify cancel, invalid commands, disappearing assets, partial native errors, undo/redo, save/reopen, and exported frames.
- [ ] Integrate real transcription and other supported analysis through appropriate local processing or the capability-gated provider. Produce editable captions and editing markers, and validate timecodes, language accuracy, and silence on known audio. Keep media upload separately consented and reversible at the editing step.

**Exit gate** A creator can review a proposed edit, apply it to a real project, see and export the actual result, and undo it as one operation.

## Phase 7 · Complete advanced creator workflows

- [ ] **CreatorFlow** should produce an editable sequence from supplied clips using configured templates, real timing and optional analysis. Verify multiple project aspect ratios, original asset references, turn-by-turn review, and normal export.
- [ ] **CineMatch** should suggest or apply a compatible nondestructive color look from a reference and show a side-by-side result. Verify neutral/skin-color test targets, output parity, per-clip revert, and raw/reference source integrity.
- [ ] Finish intelligent reframing, batch editing, and professional presets through the same bounded command and recipe paths. Measure aspect-ratio crops across subject motion and allow manual override. Verify batch retry without reapplying destructive operations.
- [ ] Add optional generation, advanced masking, scene analysis, and other master-prompt capabilities only through proven native or provider paths. Review rights, disclosure, model compatibility, and cost. Generated results must remain editable in the real project.

**Exit gate** Each promoted advanced workflow produces an editable, reviewable result that passes real-media tests. Any deferred scope must be named and agreed with the owner before declaring the roadmap complete.

## Phase 8 · Release and commercial readiness

- [ ] Freeze the proposed feature matrix and run the acceptance ledger from import through export on clean installs and upgrades. Cover Android API and supported handset/ABI combinations, 16 KB runtime, codec availability, project restore, low storage, interruption, cancellation, Gallery, performance, accessibility, and privacy. Check moving video and real photos with verifiable rights in addition to small synthetic fixtures.
- [ ] Review Android permissions and backups, URI handling and file permissions, project parsing/extraction, FFI ownership and panic behavior, networking and credentials, third-party licenses, and diagnostic redaction. Include exact FFmpeg corresponding source, local patch, build instructions, and applicable notices in the release materials. Verify any policy or platform requirements with authoritative current sources.
- [ ] Prepare an owner-signed AAB, verify signing identity and artifact contents, and repeat the essential workflow on the exact release build. Obtain genuine owner inputs for the public privacy policy, support contact, store listing, Data safety, content rating, and approved rollout. Keep test artifacts clearly identified. Do not publish, purchase, or contact users without authorization.
- [ ] Run a small opted-in beta with creator workflows and failure reporting, resolve release blockers, and document an upgrade and rollout rollback path. Validate free-tier usefulness and any optional monetization with the owner. Capture evidence for every store claim.

**Exit gate** All contracted phases have verified results. There are no unresolved critical defects or unverified claims for advertised workflows. App signing, disclosures, beta, compatibility, and owner approvals are complete. Release and distribution status are recorded separately from code completion.

## Commands and evidence checks

Run from the repository root. Resolve `flutter.bat` from the configured SDK in `android/local.properties` if Flutter is outside PATH. Confirm the current Android SDK before running the PowerShell scripts.

```powershell
git status --short --branch
git diff --stat
git diff --cached --stat

flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub
cargo test --manifest-path engine/Cargo.toml --offline --no-default-features --lib -- --test-threads=1
cargo test --manifest-path engine/Cargo.toml --offline --no-default-features --test audio_channel_test

# Once the pinned FFmpeg build has finished and both current patch stamps exist.
./scripts/build_android_release.ps1
./scripts/verify_android_apk.ps1 -ApkPath build/app/outputs/flutter-apk/app-release.apk -AndroidSdkRoot $env:ANDROID_HOME
Get-FileHash build/app/outputs/flutter-apk/app-release.apk -Algorithm SHA256

# Set these from the current verified artifact and approved adb devices inventory.
./scripts/test_android_audio.ps1 -Serial $serial -AndroidSdkRoot $env:ANDROID_HOME -TestFilter codecs::voiceover_ducking_survives_aac_export
python scripts/verify_android_overlay_export.py --apk build/app/outputs/flutter-apk/app-release.apk --sha256 $verifiedHash --serial $serial
```

For each device result include model or emulator image, OS version, ABI, runtime page size, APK/native hash, flow, codec/container, resolution, frame count, decoded audio and video assertions, and cleanup result. Keep the Python verifier for repeatable checks. Use a live walkthrough for gesture quality, discoverability, TalkBack, and preview feel.

For a change within one phase, record the user action, native behavior, parameter bounds, persistence, undo where supported, preview output, real render, failure and recovery, and regression commands. Mark a phase passed only when its exit evidence exists. Mark the entire goal complete only after the applicable master-prompt scope and all release gates have been reviewed against current evidence.

