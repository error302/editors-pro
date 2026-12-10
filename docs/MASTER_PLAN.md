# Editors Pro — Master Plan

**Status** Active development
**Branch** `codex/android-apk-build-fix`
**Baseline** 6 December 2026 (see [PROGRESS.md](PROGRESS.md))
**Authority** This plan sits under the product master prompt and the
[completion handoff](superpowers/plans/2026-12-02-editors-pro-completion-handoff.md).
When they disagree, the master prompt wins; when evidence disagrees with any
document, the evidence wins and the document is corrected.

## Product goal

An original Android production studio that carries a creator from footage and
photos through editing, review, and delivery:

- **Video Studio** — a usable offline editor for real media.
- **PhotoLab** — a standalone, nondestructive photo workflow.
- **Optional AI Studio** — bring-your-own-key assistance that never blocks
  manual editing.

Manual editing must work offline without an account, API key, or forced
watermark. A feature is only "done" when the user action changes real media,
survives save/reopen, and produces the intended result in preview and export.

## Non-negotiable principles

1. **Real behavior over screens.** No simulated AI, placeholder tools, fake
   meters, or buttons that lead nowhere may be presented as production-ready.
   Unfinished surfaces get an explicit availability boundary.
2. **One shared native truth.** Preview and export use the same Rust timeline,
   renderer, and mixer semantics. Flutter owns interaction and presentation.
3. **Preserve the stack.** Application ID `com.editorspro.editors_pro`, signing
   identity, the Rust engine boundary, and the LGPL FFmpeg profile stay intact
   unless the owner explicitly approves a change.
4. **Evidence before claims.** Each milestone records command output, fixture,
   platform, and whether it is host-verified or device-verified.
5. **Owner authorization.** No public posts, paid services, store submissions,
   purchases, or user contact without explicit approval.

## Architecture in one paragraph

Flutter and Riverpod own navigation, editor state projection, and job
presentation. Rust owns timeline state, commands, effects, rendering, audio
mixing, export encoding, and durable project format. Kotlin owns Android
lifecycle, content-URI import, foreground export services, MediaStore
publication, and app handoffs. FFmpeg plus Android MediaCodec supply codec
paths behind the pinned, licensed build. See [ARCHITECTURE.md](ARCHITECTURE.md).

## Phases

### Phase 0 — Working baseline (complete for this session)

- Confirm checkout, device inventory, storage, signing artifact, and build state.
- Reproduce host Rust and Flutter suites and analysis.
- Record the exact baseline in [PROGRESS.md](PROGRESS.md).

**Exit gate** A new session can identify the exact checkout, tests, and limits
without prior chat history. *Met for the host baseline; device inventory is
currently empty.*

### Phase 1 — Core editing and reliability (in progress)

- Finish app-level encoder recovery, including foreground-service release and
  retry without empty or partial MP4s.
- Prove playable H.264/AAC export on supported x86-64 devices or a reviewed
  fallback; keep the failing fixture for recovery tests.
- Verify the live inspector ducking control, mute/solo, and stereo consistency
  across 100 ms chunks on the current build.
- Exercise the full edit vocabulary (split, trim, ripple, roll, slip, slide,
  reorder, duplicate, replace, link/unlink, group, lock) on moving clips.
- Verify multi-layer stacking, transforms, opacity, keyframes, and
  preview/export parity.
- Verify import, autosave, recovery, cancellation, process death, disk errors,
  and publication cleanup.
- Measure preview latency, memory, and encode speed on repeatable fixtures.

**Exit gate** An offline edit with sound and overlays can be interrupted,
recovered, and exported as a playable file; failure/retry is deterministic.

### Phase 2 — Effects, filters, transitions, text, sound

- Keep proven brightness/look/layout workflows; expand grading into editable
  per-clip native controls and validate LUTs, scopes, and limiter ranges.
- Wire every advertised effect to validated parameters, pixels, recipe
  persistence, reset, undo, and an encoded comparison.
- Complete transition duration/easing/trim awareness and verify each advertised
  family at start, midpoint, and end.
- Finish editable titles, templates, subtitle import/export, safe areas, and
  supported scripts. Real transcription belongs to Phase 6.
- Finish volume automation, pan, EQ, fades, mute/solo, ducking, noise tools,
  meters, and beat workflows as advertised.

**Exit gate** Every available tool changes media, survives reopen, and matches
preview in export. Unfinished controls are explicitly bounded.

### Phase 3 — Standalone PhotoLab

- Preserve browser, recipes, crop/rotate, masks, clone, original integrity,
  image export, and preset batching already in source.
- Complete camera/gallery inputs, orientation, metadata, alpha, high-resolution
  PNG/JPEG, and Gallery export.
- Complete selective masks, feathering, stacking, retouch placement, and undo.
- Verify presets/batch including partial failure and safe removal.
- Prove the complete workflow on a physical device with memory checks.

**Exit gate** Original photos go through selective editing and real image
delivery without a video timeline or AI dependency.

### Phase 4 — Mobile editing experience

- One visually distinct design system with preview, playhead, timeline, and
  editing tools continuously accessible.
- Quick Edit and Pro Studio share project state and native commands.
- Verify portrait, landscape, tablets, large fonts, TalkBack, contrast, touch
  targets, keyboard insets, RTL, and all supported languages.
- Run a timed creator task with ordinary footage and refine layout from feedback.

**Exit gate** A newcomer completes a basic clip unaided; an experienced editor
reaches advanced tools without losing preview or playhead.

### Phase 5 — Optional BYOK infrastructure

- Capability contract with provider adapters; enable a provider/model/action
  only after capability, request, parsing, and error coverage.
- Secure local credentials, removal, connection testing, model discovery,
  redaction, consent, timeouts, bounded retry, and cost disclosure.
- Mocked transport for routine tests; live provider use only with owner-approved
  account, cost, and media scope.

**Exit gate** A configured provider delivers an approved capability; all manual
editing works with no provider, offline, or rejected credentials.

### Phase 6 — SmartEdit and real analysis

- Typed, allowlisted, bounded plans referencing current project and clip IDs.
- Proposed-edit preview and explicit confirmation with one transactional undo.
- Real transcription and analysis with editable captions, timecodes, language
  validation, and separately consented upload.
- No simulated captions in production claims.

**Exit gate** A creator can review, apply, export, and undo a proposed edit as
one operation.

### Phase 7 — Advanced creator workflows

- CreatorFlow: editable sequence from supplied clips and templates.
- CineMatch: nondestructive look suggestion/application with side-by-side.
- Intelligent reframing, batch editing, and professional presets through the
  same bounded command/recipe paths.
- Generation, advanced masking, and scene analysis only through proven native
  or provider paths, with rights/disclosure/cost review.

**Exit gate** Each promoted workflow produces an editable, reviewable result
that passes real-media tests; deferred scope is named and agreed.

### Phase 8 — Release and commercial readiness

- Freeze the feature matrix and run the acceptance ledger on clean installs and
  upgrades across API levels, ABIs, 16 KB runtimes, and codec availability.
- Review permissions, backups, URI handling, project parsing, FFI ownership,
  networking, credentials, licenses, and diagnostic redaction.
- Prepare owner-signed AAB, verify identity and contents, repeat essential
  workflows, and collect owner inputs for listing, privacy, Data safety, and
  content rating.
- Run an opted-in beta, resolve blockers, document upgrade/rollback, and
  validate free-tier usefulness and optional monetization with the owner.

**Exit gate** Contracted phases are verified, no unresolved critical defects or
unverified advertised claims remain, and signing/disclosures/beta/approvals are
complete.

### Phase 9 — Post-release operations (not started)

- Crash/ANR triage, telemetry consent, staged rollout, and rollback drills.
- Dependency, FFmpeg CVE, and Android target-SDK upkeep.
- Performance and accessibility regression gates per release.
- Support workflows and privacy/data-deletion requests.
- Commercial experiments only with owner approval.

## Local AI and Play launch work

- Ship local audio analysis through reviewable, undoable timeline proposals. Keep edge silence trims and beat cuts available without a provider.
- Bring up offline captions next with a pinned Whisper runtime and small multilingual weights. OpenAI publishes the Whisper code and weights under MIT, and whisper.cpp has a separate MIT notice. The Model Centre needs verified bytes, licence notices, a cancellable installation, and removable local storage. Test captions across selected-clip offsets, language selection, edits, undo, and preview/export. [Whisper licence](https://github.com/openai/whisper#license) · [whisper.cpp licence](https://github.com/ggml-org/whisper.cpp/blob/master/LICENSE)
- Evaluate commercially licensed still and video models independently for segmentation, tracking, face detection, and reframing. Scene detection, interior silence, audio enhancement, and automatic colour correction need reviewable editing outputs and device performance checks.
- Keep connected AI behind per-request consent. Add hosted credits when metering and verified commercial infrastructure exist. See [MONETIZATION.md](MONETIZATION.md) for Play products and entitlement prerequisites.

## Current position and next task

- **Done this session:** host baseline, and real metering from the native mixer
  through the bridge into the Audio Meter Bridge.
- **Current phase:** Phase 1.
- **Blocked:** device-dependent checks (no Android device/emulator attached).
- **Next exact task:** run the Phase 1 encoder-recovery and ducking walkthroughs
  on a connected Android device, then close the x86-64 playable-export gate.
  While no device is available, the next host-only task is replacing the
  simulated gain-reduction readout in `audio_eq_panel.dart` with measured
  compressor reduction from the native path.

See [FEATURE_MATRIX.md](FEATURE_MATRIX.md) for the per-feature ledger and
[KNOWN_ISSUES.md](KNOWN_ISSUES.md) for the blocker list.
