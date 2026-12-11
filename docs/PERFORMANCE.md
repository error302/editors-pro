# Editors Pro — Performance

**Last updated** 11 December 2026
**Status** Measurement plan + known structural costs. Most device numbers are
**not yet measured on the current build**.

## Rules

- Measure before optimizing; record device, OS, ABI, page size, build hash,
  fixture, resolution, frame rate, codec, and command.
- Separate render time, codec time, audio mix time, Flutter image conversion,
  and I/O. A single "export is slow" number is not actionable.
- Compare preview and export on the same project/fixture.
- Store logs under `build/feature-audit/` (or `build/`) with a stable name.

## Known structural costs (from source/audit)

| Area | Cost | Source |
| --- | --- | --- |
| Preview request loop | 16 ms tick with project-frame de-duplication and in-flight suppression; playback uses a 720p-max JPEG preview | `preview_viewport.dart`, `get_frame_preview` |
| RGBA frame size | 3840×2160×4 ≈ 32 MiB per frame before copies | audit |
| Export frame path | Renders/resizes each frame before encode; copies are expensive. Preview proxies are explicitly excluded | `engine/src/api/mod.rs`, audit |
| Audio | 100 ms chunks; bounded queue capped at ~3 s of samples | `AudioPlayerService`, `mix_audio_at_format` |
| Metering (new) | One O(n) peak/RMS pass over each source segment plus the mixed chunk per `mix_audio` call | `engine/src/audio/mixer.rs` |
| Decode | FFmpeg decode per requested frame; frame cache (LRU) mitigates scrubbing | `frame_cache`, audit |
| Proxy | >1080p work is queued to one native worker after import returns; preview adopts only complete, project-matching results and export keeps originals | `engine/src/proxy`, `engine/src/api/mod.rs` |
| Media thumbnails | Decoded through the native preview path one asset at a time, bounded to 480 px, atomically published and persisted | `editor_screen.dart`, `MediaLibraryService` |

Metering note: the added pass runs only when audio is mixed (playback/export),
not every Flutter frame. Per-track RMS sums squares in f64 for accuracy; if
profiling shows cost on long chunks, a strided sampler can be introduced with
an accuracy test.

## Targets (provisional, to be confirmed on device)

These are goals, not measured results:

| Metric | Target | Notes |
| --- | --- | --- |
| UI frame time | ≤16.7 ms (60 fps) for editor shell | Preview may run below this on heavy media |
| Scrub-to-frame latency | ≤100 ms on 1080p proxy | Measure p50/p95 |
| Playback A/V drift | ≤40 ms over 10 minutes | Known-tone fixture |
| 1080p30 export | ≥1.0× realtime on S22 | Record codec/resolution |
| Peak memory (1080p edit) | ≤600 MB | Higher for 4K/RAW; document |
| Meter poll overhead | <1 ms per `get_current_meters` on typical tracks | Host/device profile |

If a target cannot be met, record the actual number and the supported device
envelope instead of silently relaxing the target.

## How to measure

### Host

```powershell
# Rust library timing (choose focused modules while iterating)
cargo test --manifest-path engine/Cargo.toml --offline --no-default-features --lib -- --test-threads=1

# Flutter test timing
flutter test --no-pub
```

Use `cargo bench` only after adding criterion benches; none are assumed here.

### Android

1. Build and verify the exact APK (see [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md)).
2. Install on the named device; record `adb shell getprop ro.product.*`,
   `ro.build.version.sdk`, `ro.product.cpu.abi`, and page size.
3. Capture:
   - `adb shell dumpsys gfxinfo com.editorspro.editors_pro framestats`
   - `adb shell dumpsys meminfo com.editorspro.editors_pro`
   - `adb logcat -s EditorsPro:* flutter:*` during the run
   - export wall-clock from job start to published file
   - `ffprobe` frame count, duration, codec, resolution, audio layout
4. Run the same fixture three times; report median and worst case.

### Audio sync fixture

- Two known tones (L/R distinct) plus speech-like bursts at known timestamps.
- Export, decode PCM, and compare burst onsets to the timeline within one
  audio chunk (≤100 ms); investigate any drift growth over duration.

## Observability gaps

- No structured performance metrics are persisted per export.
- Export logs do not yet split render vs encode time per stage.
- Preview frame drops are not counted in release builds.
- Memory pressure/eviction events are not surfaced to the user.

## Next measurement tasks

1. Instrument export stages (render, resample/mix, encode, mux, publish) with
   timings and frame counts; include them in the export journal/log.
2. Profile a 1080p30 three-layer project on the S22: preview fps, scrub p95,
   export realtime factor, peak RSS.
3. Profile a 4K source with and without a proxy.
4. Verify the meter pass cost on a 12-track, 10-minute mix chunk.
5. Re-run the isolated native brightness benchmarks referenced in the audit to
   confirm no regression from current source changes.
