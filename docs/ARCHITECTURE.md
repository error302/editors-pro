# Editors Pro — Architecture

**Status** Current implementation map
**Audience** Maintainers and release engineers

## 1. System boundaries

```
┌──────────────────────────── Flutter / Dart ────────────────────────────┐
│  Navigation (GoRouter) · Riverpod state · editor projection             │
│  Widgets: editor_screen, timeline_panel, inspector, PhotoLab, export UI │
│  Services: project_repository, export job journal, audio player, share  │
└───────────────▲───────────────────────────────┬─────────────────────────┘
                │ generated bridge API          │ MethodChannel (platform)
┌───────────────┴───────────────────────────────▼─────────────────────────┐
│                         Rust engine (cdylib)                            │
│  api/mod.rs        EditorsProEngine + command surface                   │
│  api/ffi_dispatch  JSON-string dispatch for Dart `_call`                │
│  timeline/         clips, commands, edit operations, undo history       │
│  renderer/         composition, overlays, transforms, LUTs              │
│  audio/            mixer, EQ DSP, ducking, loudness, meters, transcribe │
│  export_engine/    frame loop, muxer, encoders, staging/publication     │
│  project/          EPP project format, render state, migration          │
└───────────────▲───────────────────────────────┬─────────────────────────┘
                │ FFmpeg / MediaCodec           │ JNI / Kotlin calls
┌───────────────┴───────────────────────────────▼─────────────────────────┐
│                            Android (Kotlin)                             │
│  MainActivity · StorageIntegration (content URIs, MediaStore)           │
│  ExportService (foreground service, notifications)                      │
│  SocialShareIntegration (ACTION_SEND handoff only)                      │
│  AudioTrack via `com.editorspro/audio` MethodChannel                    │
└─────────────────────────────────────────────────────────────────────────┘
```

- **Flutter owns** interaction, navigation, editor presentation state, job
  presentation, and user consent.
- **Rust owns** timeline semantics, effects, rendering, audio processing,
  encoding, and durable project state. Preview and export must share these
  semantics.
- **Kotlin owns** Android lifecycle, scoped storage, foreground services,
  MediaStore publication, and app-to-app handoffs. It does not edit media.
- **FFmpeg** is built from the pinned LGPL profile with the MediaCodec timeout
  patch; **MediaCodec** is the Android hardware encoder path.

Application ID: `com.editorspro.editors_pro`. Do not change signing identity or
the FFmpeg license profile without owner approval.

## 2. Bridge and dispatch

Dart calls the engine through `lib/src/rust/api/bridge_api.dart`, which wraps
`RustLib.instance.api._call<T>(method, args)`. `engine/src/api/ffi_dispatch.rs`
routes method names to `EditorsProEngine` (or `bridge_api.rs`) methods and
serializes results as JSON strings. Keep these three layers in sync:

1. `engine/src/api/mod.rs` / `bridge_api.rs` implementation,
2. `engine/src/api/ffi_dispatch.rs` method arm,
3. Dart `bridge_api.dart` wrapper (and generated types where applicable).

A method that exists only in one layer is not a feature.

## 3. Editor state and timeline

- `editor_provider.dart` holds a Flutter projection: selected clip, playhead,
  zoom, panel tab, dock state, import/export flags, and UI-only toggles.
- Mutating actions go through native commands in `engine/src/timeline`
  (add/remove/move/trim/split/speed/transition/track operations) so undo,
  redo, and persistence are native-owned.
- `engine/src/timeline/command.rs` implements `Command`/`CommandHistory` for
  reversible edits.
- After mutations the Flutter projection is refreshed from native state; avoid
  maintaining a second independent timeline model.

## 4. Preview pipeline

1. Flutter requests a composed frame for the current playhead through the
   bridge (`get_frame`/composed preview path).
2. Rust decodes the needed source frame(s) with FFmpeg, applies filters, effects,
   transforms, overlays, LUTs, and composition, and returns RGBA data.
3. Flutter converts the buffer into an image and paints it in
   `preview_viewport.dart`.
4. Frame requests are throttled by a ~66 ms timer with in-flight suppression;
   proxy generation reduces source resolution for heavy media.

The export path reuses the renderer but writes encoded frames instead of
displaying them. Any renderer change must be validated in both paths.

## 5. Audio pipeline

- `AudioDecoder`/FFmpeg decode audio into `AudioBuffer` (interleaved f32) and
  cache it per asset.
- `engine/src/audio/mixer.rs` builds a `TrackAudioSource` per clip: buffer
  segment, volume (track × clip), offset, envelope, mute, pan, solo, EQ.
  `mix_sources` resamples, applies envelope/EQ/pan, mixes, and soft-clips with
  `tanh`.
- `duck_background_audio` applies a timed sidechain gain for voiceover tracks
  before the final mix.
- `mix_audio_at_format` returns the mixed `AudioBuffer`; the playback layer
  feeds chunks to Android `AudioTrack` through `AudioPlayerService`.
- `engine/src/analysis/loudness.rs` computes LUFS/RMS/true peak; results are
  cached in `last_loudness` and polled by the loudness UI.
- **Metering (new)** `measure_audio_meters` computes per-track peak/RMS (one
  reading per track, aggregated across clips) and master L/R peak/RMS from the
  audio actually mixed. Each stored snapshot carries a monotonic `sequence`;
  `get_current_meters` exposes it, and `AudioMeterBridge` polls every 100 ms.
  A changed sequence means the mixer rendered fresh audio; an unchanged one
  (playback paused, where the engine still returns its last snapshot) ages out
  after ~400 ms and decays to silence instead of freezing. The bridge animates
  at 50 ms, decays peak holds, and latches clips. The toggle is available in
  both the desktop viewer toolbar and the phone transport row, and each meter
  exposes a Semantics label/value for TalkBack and device verification.

Known boundary: meters measure pre-master-fader levels. Compressor/noise
reduction UI is not yet backed by DSP (see [KNOWN_ISSUES.md](KNOWN_ISSUES.md)).

## 6. Export and publication

1. Flutter builds export settings and starts a job; an export job journal
   persists enough state to detect interruption on relaunch.
2. Rust `export_engine` renders frames, mixes bounded audio chunks, and muxes
   through FFmpeg/MediaCodec into a **staging file inside a process-tagged
   directory**.
3. On success the staging file is renamed/published atomically; on failure or
   cancellation it is deleted, and no partial final MP4 is exposed.
4. Android `ExportService` keeps a foreground notification during the job and
   releases it on completion/cancel/timeout.
5. `StorageIntegration.kt` publishes to MediaStore (API 29+ pending-row path,
   legacy branch below 29).
6. On relaunch, abandoned owned staging directories are cleaned conservatively;
   unknown contents and final media are preserved.

x86-64 currently fails at the platform encoder; the timeout guard turns this
into a deterministic, recoverable error.

## 7. Persistence

- `project_repository.dart` stores project metadata and the native `.epp`
  project; `engine/src/project/format.rs` owns the serialized schema.
- Render state (active LUT, mixer state, EQ, ducking) is snapshotted and restored
  with the project.
- PhotoLab stores an original copy plus a versioned recipe and exports through
  the shared native renderer.
- Migrations must load old projects through the standard loader; never drop
  unknown fields silently.

## 8. Social handoff

`SocialShareService` only opens another app with a completed export. Android
revalidates the file, stages a private cache copy, and launches an explicit
`ACTION_SEND` intent for a fixed package allowlist or a chooser. A successful
intent is **not** a publication receipt. See
[SOCIAL_INTEGRATIONS.md](SOCIAL_INTEGRATIONS.md).

## 9. Security and privacy

- BYOK credentials live in secure local storage and are excluded from Android
  backup/device transfer; never log keys or include them in fixtures.
- Project parsing and FFI boundaries must validate untrusted input and avoid
  panics across FFI.
- Diagnostics must redact paths, tokens, and personal media identifiers.
- Media upload for provider features requires explicit, reversible consent.

## 10. Where to change what

| Change | Start here |
| --- | --- |
| Timeline command/undo | `engine/src/timeline/`, `api/ffi_dispatch.rs`, Dart wrapper |
| Renderer/effect | `engine/src/renderer/`, `engine/src/effects/` |
| Audio mix/EQ/ducking/meters | `engine/src/audio/`, `api/mod.rs` |
| Export/encode | `engine/src/export_engine/`, `ExportService.kt` |
| Storage/publication | `StorageIntegration.kt`, export providers |
| Editor layout/UX | `lib/features/editor/presentation/`, `widgets/` |
| PhotoLab | `lib/features/photo_lab/`, `engine/src/photo_lab.rs` |
| Bridge contract | `api/ffi_dispatch.rs`, `bridge_api.dart`, DTO tests |
