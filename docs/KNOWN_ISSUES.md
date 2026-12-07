# Editors Pro — Known Issues

**Last updated** 6 December 2026
**Severity** Critical = data loss / unusable core flow; High = advertised feature
does not work or is simulated; Medium = partial or unverified; Low = polish.

Only issues confirmed by code inspection or recorded evidence are listed.
Unverified device claims are marked as such.

## Critical

### K-01 · x86-64 H.264 export is not playable

- **Impact** Users on the affected x86-64 / 16 KB emulator runtime cannot
  produce a video.
- **Cause** The platform MediaCodec encoder stops emitting packets after a few
  frames. Isolated NDK and FFmpeg probes reproduce it outside the app.
- **Current behavior** The patched FFmpeg returns a recoverable timeout in
  ~9.6 s, removes staging, leaves no final MP4, and keeps preview working.
- **Next** Validate a supported hardware/software fallback or a documented
  device exclusion. Keep the failing fixture for recovery tests.

### K-02 · Simulated transcription and captions

- **Impact** Auto Captions is exposed as an experimental surface but produces
  sample segments, not speech recognition. Advertising it would be false.
- **Where** `lib/features/editor/providers/transcription_provider.dart`,
  `engine/src/audio/transcription.rs`, localized strings that say
  "simulated".
- **Next** Integrate a real local Whisper path (model bundling/size/licensing)
  or a capability-gated provider with explicit consent. Until then keep the
  experimental label and never claim real captions.

## High

### K-03 · Compressor is simulated

- **Impact** The compressor UI shows gain reduction computed from a virtual
  −6 dB input on a 200 ms timer. Compressor settings are not applied to audio.
- **Where** `lib/features/editor/widgets/audio_eq_panel.dart`
  (`simulateGainReduction`), `engine/src/audio/effects.rs` (no compressor DSP).
- **Next** Implement a real per-track compressor in the native mix path
  (threshold, ratio, attack, release, makeup), expose measured gain reduction
  through the bridge, then drive the meter from real data. Device-verify with a
  known tone fixture.

### K-04 · Noise reduction is UI-only

- **Impact** Controls store state but no noise-reduction DSP runs.
- **Where** `AudioEqState.noiseReduction` and the EQ panel tabs.
- **Next** Wire a real denoise/expander path or mark the controls unavailable.

### K-05 · Installed-app walkthroughs lag the source

- **Impact** Several features are native-verified but were never exercised
  through the installed Flutter UI on the current build: replace source, clip
  audio, ducking inspector, and the new meters.
- **Next** On a connected device, run the Phase 1 walkthrough and record build
  hash, fixture, and decoded output. No device is currently attached.

### K-06b · Preview playback smoothness not yet device-measured

- **Impact** The fixed ~15 fps preview cap has been removed, but real frame
  pacing on the S22 has not been measured with a repeatable fixture.
- **Next** Run a 30 fps clip with `dumpsys gfxinfo` and count decoded frames in
  `logcat`; compare against the 66 ms-cap baseline.

### K-05b · Keyboard covers the effects grid in the tools dock

- **Impact** Focusing the effect search field opens the IME over the effect
  tiles on phones; the list is only reachable after dismissing the keyboard.
- **Where** `effect_catalog.dart` search field inside the editor dock.
- **Next** Inset the dock by `MediaQuery.viewInsets.bottom` (or unfocus on
  submit/scroll) and add a widget test at a phone size with a simulated IME.

### K-06 · Audio meters are new and not device-checked

- **Impact** Real native meters now drive the bridge, but visual behavior during
  playback, pause, mute/solo, and clipping has only widget-test coverage.
- **Next** Device-check during a known-tone playback and a deliberately clipped
  export. Confirm decay on pause and clip reset.

## Medium

### K-07 · Transition/effect inventory exceeds proven render parity

- **Impact** The catalog may expose transitions/effects without a preview/export
  parity test at start, midpoint, and end.
- **Next** Reconcile every advertised item with `engine/src/effects` and add
  encoded comparisons; hide or label unsupported entries.

### K-08 · Link/group editing is missing

- **Impact** Master-prompt workflows for linking audio/video and grouping clips
  are unavailable.
- **Next** Implement shared native link/group commands, UI, undo, and
  persistence; then device-verify move/trim/delete propagation.

### K-09 · Metadata/RAW/HDR photo gaps

- **Impact** PhotoLab strips metadata, caps import at 24 MP raster, flattens JPEG
  transparency against white, and has no RAW/HDR workflow.
- **Next** Document limits in-product; add EXIF orientation and metadata policy,
  then evaluate RAW/HDR scope with the owner.

### K-10 · Subtitle timing and motion templates unverified

- **Impact** Text overlays render, but subtitle import/export, speed-adjusted
  timing, and motion templates are not proven end-to-end.
- **Next** Add fixtures for SRT/VTT round trips after speed changes and decoded
  frame checks for template positions.

### K-11 · Long-duration A/V sync and large-project performance unmeasured

- **Impact** No repeatable measurement of preview latency, memory, or encode
  speed for a representative larger project on the current build.
- **Next** Follow [PERFORMANCE.md](PERFORMANCE.md); capture frame-time, memory,
  and encode throughput on the S22 and one emulator.

### K-12 · Process-death export resume restarts from zero

- **Impact** Interrupted exports are recovered and retried, but encoding
  restarts from the beginning rather than resuming.
- **Next** Keep restart semantics until a resumable encoder is designed; ensure
  user messaging stays accurate.

### K-13 · Foreground-service timeout handling incomplete

- **Impact** Android 15 can time out background media processing; app-level
  teardown/release/retry is not fully evidenced.
- **Next** Exercise the timeout path and verify service release, notification
  cleanup, and project preservation.

### K-14 · Accessibility and localization audit incomplete

- **Impact** TalkBack labels, contrast, touch targets, large fonts, RTL, and
  every ARB locale need a device pass.
- **Next** Run the Phase 4 accessibility matrix and log findings per screen.

## Low

### K-15 · Analysis baseline has 735 informational lints

- **Impact** Mostly `require_trailing_commas`; no errors or warnings. It adds
  noise to reviews.
- **Next** Optionally run `dart fix --apply` for trailing commas in a dedicated
  formatting commit; do not mix with behavior changes.

### K-16 · Do not treat historical test totals as current

- **Impact** Older documents cite 405–466 Flutter tests and 1,018–1,024 Rust
  tests. The current verified totals are in [PROGRESS.md](PROGRESS.md).
- **Next** Update totals only from a fresh run.

### K-17 · Release artifact freshness

- **Impact** The last verified APK predates the current audio-meter and
  documentation changes.
- **Next** Rebuild and re-verify before any install or distribution claim.
