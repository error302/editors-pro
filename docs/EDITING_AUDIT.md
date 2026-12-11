# Editors Pro — Editing Capability Audit

**Date:** 11 December 2026  
**Baseline commit:** `0683246d`  
**Scope of this entry:** media ingest presentation, high-resolution import cost, proxy preview path, and the existing playback-clock fixes from the prior session. This is an evidence snapshot, not a claim that the full PhotoLab/Video Studio programme in `EDITORS_PRO_VIDEO_AND_PHOTOLAB_ENGINEERING_DIRECTIVE.md` is complete.

## Baseline verification

| Check | Result |
| --- | --- |
| Focused Flutter import/timeline/provider/avatar-sync/preview tests | 71 passed after this slice |
| Full Flutter suite | 528 passed, 0 failed |
| Full Flutter baseline comparison | The 17 failures present at `0683246d` were fixed in this session (SharedPreferences overrides, timeline retention in side-by-side/portrait layouts, stuck preview spinner, dock label/finder updates) |
| Rust library tests | 1041 passed, 0 failed (`cargo test --lib --no-default-features -- --test-threads=1`) |
| Rust proxy tests | 21 passed, including 4 new async proxy tests |
| Flutter analyzer (changed files) | 0 errors, 0 warnings; informational lints remain in older files |
| Android native builds | arm64-v8a and x86_64 release libraries rebuilt with the LGPL FFmpeg profile |
| Debug APK | `build/app/outputs/flutter-apk/app-debug.apk`, 188,683,931 bytes, SHA-256 `1F65A98CD288508D63F5623F201AA11491F8B273B4D5F8C6D3A76DF3E9DB1F9E` (plus `app-release.apk` 117,915,874 bytes, SHA-256 `83C6B5096CB4ECB045AFE041F20543F75C59C0B2A023608CD9761A357215FC29`, built by `scripts/build_android_release.ps1`) |
| Device | SM-S901U (Android 15) at `192.168.0.137:41865`: gallery multi-import verified (576×1024 + 576×614 clips with real thumbnails; three generated 3840×2160 clips imported, proxies generated on-device after MediaCodec/staging fixes, `PROXY 480p` badge live); filmstrip tiles rendered on timeline; playback ~1× measured twice; export of the 18s 4K timeline probed twice at 1920×1080 H.264/AAC 18.018s (originals, not proxy) — first ~5–6 min at 6% battery/power-saving, charged retest (52%, power-saving off) complete in ≤102s (91/540 frames at +31s, done by the +102s sample). Tools tap-through on the new build: Effects auto-selected the playhead clip and applied Cinematic without manual selection ("Applied" tab lists it), Scopes auto-refreshed inline with real waveform/vectorscope data, LUT import inverted the preview and Remove reverted it, Speed opened on the playhead clip, EQ panel opened |

## Confirmed root causes addressed

### 1. Legacy-looking post-import media list

- The editor Media tab used `_MediaAssetItem`: 64×48 generic-icon rows for every asset.
- `MediaAssetModel.thumbnailPath` existed, but video import never generated an actual thumbnail.
- Images could display only if their source path was used directly; timeline clips had the same gap for video.

**Fix:** `MediaAssetGrid` now renders adaptive media cards with real decoded thumbnails, duration, resolution and type. Video thumbnails are rendered through the native preview path one job at a time, written atomically by `MediaLibraryService.writeThumbnail`, and persisted through `ProjectNotifier.updateMediaThumbnail`. Missing/failed thumbnails retain an honest icon fallback.

### 2. Whole-video transcode on the import critical path

- `EditorsProEngine.import_media` synchronously called `generate_proxy` for media above 1080p before returning.
- Proxy generation decodes, scales and re-encodes the complete source with FFmpeg, so a long/high-resolution clip could make import appear hung even though probing itself was lightweight.

**Fix:** import now queues proxy work and returns after validation/probing. A lazily started single native worker processes queued jobs sequentially, so importing 20 clips cannot spawn 20 simultaneous transcodes. Completed results are collected lazily by preview calls, validated against the active project's source path, and registered only when complete; transcodes publish through a `.partial` file that is renamed only after FFmpeg succeeds. Stale results from a closed project are discarded. Completed proxies are reused after project reopen through the deterministic cache path. Flutter passes Android's application-cache directory to the native engine at initialization instead of relying on Rust's temp-directory fallback.

### 3. Generated proxies were not used by preview

- `get_frame` always resolved the original `asset.file_path`; `ProxyManager.preview_path` existed but was not consulted.
- The decoded-frame cache key was asset ID + source time, which would have been unsafe if the resolved source later switched between original and proxy.

**Fix:** preview resolves through `resolve_asset_path(asset, use_proxies=true)`, while `render_export_frame` explicitly uses `use_proxies=false`. Cache keys now include the resolved path. This preserves the directive requirement that proxies accelerate preview only and never replace export sources.

## Capability status for this slice

| Capability | Route | Native/preview/export | Persistence | Tests | Device evidence | Status |
| --- | --- | --- | --- | --- | --- | --- |
| Direct Android gallery for New video/Add media | `ImagePicker.pickMultipleMedia` | Native picker returns app-accessible copies for durable import | Selected files are copied into app storage | Existing import workflow tests | Verified on S22: multi-select import of gallery + generated 4K clips | Host + device verified |
| Post-import media cards | Editor Media tab → `MediaAssetGrid` | Real image files or decoded video JPEG thumbnails | Thumbnail path persisted in Drift/app model | New grid and thumbnail-service widget/unit tests | Verified on S22: real thumbnails, duration/resolution on cards | Host + device verified |
| Background high-res proxy | Native import queue → single worker → `ProxyManager` | Preview uses proxy when ready; export always uses original | Completed proxy files reused after reopen | 4 new Rust async proxy tests | Verified on S22 after MediaCodec/`.partial.mp4` fixes: proxy file on device, `PROXY 480p` badge live | Host + device verified |
| Playback clock | Editor provider + AV sync coordinator | One wall-clock origin when engine is ready; serialized start/stop/seek; rate-limited drift correction; preview requests capped at 60 fps even for 120 fps projects; sequential frames skip cache clones | N/A | Existing provider/AV-sync/preview tests | ~1× measured twice on S22 | Host + device verified |
| Proxy status + cache controls | Preview overlay badge + Settings → Proxies & Cache | Native pending count polled only while >0; export unaffected | Cache size/count from engine | Proxy/provider/settings tests | Badge verified on device; Settings readout not captured | Host + device (badge) verified |
| Timeline filmstrip | Thumbnail worker tiles at real clip timestamps | Tiles decoded via native preview path, shown across clip width | `<asset>_tile<i>.jpg` beside thumbnail | Service + timeline tests | Verified on S22: tiles visible across clip width | Host + device verified |
| Duplicate reuse / relink / import progress | Import loop + Media tab | Sampled SHA-256 duplicate check before engine import; missing files relink by stable asset ID; per-file progress overlay | DB upsert + engine restore by ID | Import workflow duplicate test | Not yet exercised on device | Host-verified |
| Export hot path | `export_video_internal` | No frame-cache clone/store during export; no same-size resize clone; hoisted resize column math | N/A | Full Rust suite + saved-render-state tests | Export ran twice on S22, probed 1920×1080 H.264/AAC from originals both times. Charged (52%, power-saving off): ≤102s for 540 frames/18s (~0.18× realtime best case) vs ~5–6 min at 6%/power-saving. Still ≪1× — scalar RGBA→YUV + full-canvas compose per frame remains the bottleneck; swscale conversion is the next slice | Host + device verified |
| Phone timeline zoom | Compact timeline auto-fit + smooth follow | Fit-to-width on project load; playhead anchored at 30% while playing | Zoom state only | Timeline/provider tests | Playback measured ~1× with new build; explicit fit-zoom screenshot pending | Host-verified |
| Effects auto-target / "Applied" tab | Effects Studio (`effect_catalog.dart`) | Opening Effects selects the clip under the playhead when nothing is selected; an explicitly selected non-video clip is respected with a hint. The opaque "Stack" tab is renamed "Applied" ("Applied top to bottom. Reorder with the arrows.") because it is the ordered list of effects already on the clip, applied in render order | Native per-clip effect graph (unchanged) | effect_catalog tests | Verified on S22: playhead-at-0 with nothing selected auto-selected clip 1 (blue outline), Cinematic applied from tile tap, Applied tab listed its Temperature effect | Host + device verified |
| LUTs page | LUT browser | Import now reads via stream (SAF/content-URI picks previously had no path and silently did nothing); intensity disabled until a LUT loads; Remove clears via `clearActiveLut`. The LUT is engine-global (`setActiveLut` in `get_frame`), so it grades the whole preview frame, not one clip. Reopening a project restores intensity/state via new `getActiveLut` read-back. **Device-found bug:** file_picker Android throws "Unsupported filter" for `FileType.custom(['cube'])` (no MIME map entry), so import never opened — fixed to `FileType.any` + `.cube` name validation. Panel content is now scrollable (58px debug overflow clipped the legal-range hint) | Active LUT + intensity saved in project render state | Rust saved-render-state tests (3 passed; fixed a pre-existing compile break from the compressor field) | Verified on S22: pushed 2×2×2 invert `.cube`, import inverted the preview exactly, intensity enabled, Remove reverted | Host + device verified |
| Scopes page | Color scopes panel | Real frame data: `getFrame` PNG → native `compute_scopes` decode → waveform/vectorscope/RGB parade/histogram. Now renders inline and auto-refreshes on open (previously required a tap and opened a dialog). Not live: recomputed on open/refresh tap only | N/A | Workspace tests | Verified on S22: waveform and vectorscope rendered real data on open, tab switching works; scope canvas is short in the phone dock | Host + device verified |
| Speed / Keyframes pages | `SpeedCurveEditor` / `KeyframeGraphEditor` | Same auto-target rule as Effects: selected clip, else clip under playhead; empty state only when no clip is under the playhead. Removed the fake "Graph editor expanded mode coming soon" expand button | Native speed curves / keyframes (unchanged) | Workspace tests | Verified on S22 (Speed): editor opened directly on the playhead clip (1.00× curve), no selection needed | Host + device verified |
| Audio EQ page | `EqPanel` | Fixed silent no-op: with nothing selected it wrote to hard-coded `default_audio_track`, which the mixer never reads. Now resolves the real track (selected track/clip → first audio → first video) and loads stored EQ via `getTrackEqSettings` + `EqSettings.fromJson` (always 8 bands; missing compressor defaults) instead of always opening flat and overwriting on first touch. Panel is now scrollable (547px debug overflow clipped lower bands/compressor in the phone dock) | Per-track EQ persisted in engine | New `fromJson` unit tests (2) + compressor widget tests | Panel verified opening on S22; scroll fix rechecked on device with final build | Host + device verified |
| Mixer mute (known conflation) | `AudioMixerPanel` wiring | Mute currently toggles track *visibility* (`toggleTrackVisibility`); the mix treats an invisible audio track as muted. It works audibly but shares one flag with the timeline eye toggle, and the native `Track.muted` field is never read by the mixer. Proper fix is its own slice (native `set_track_muted` + mix check + undo + tests) | Visibility persisted | Existing mixer tests | Host-verified behaviour; not yet fixed | Known issue |

## Remaining blockers and next exact task

1. Export hot path is still ≪1× realtime (charged retest ≤102s for 18s/540 frames vs ~5–6 min under power-saving): switch RGBA→YUV420P to a reused swscale context (SIMD) and profile compose vs encode vs audio-mix stages on device.
2. PhotoLab curves/HSL vertical slice (native preview/export parity + graph editor) as its own milestone.
3. Continue the directive's E1/E2 hardening (resource registry previews, colour metadata) from measured device evidence.

## Notes on scope

- The exact root-level `EDITORS_PRO_MASTER_PLAN.md` named by the owner was not present; the repository's `docs/MASTER_PLAN.md` was read and used. The supplied engineering directive was committed with the ingest slice (`bd4de888`).
- No custom replacement gallery was built. On the S22 the system picker surfaces as DocumentsUI/Downloads with Videos/Images/Audio tabs; the post-import Media tab is now the modern card grid. A future milestone may explicitly request the Android Photo Picker intent if the owner still sees DocumentsUI on their device.
