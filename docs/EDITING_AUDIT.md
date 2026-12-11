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
| Debug APK | `build/app/outputs/flutter-apk/app-debug.apk`, 188,672,334 bytes, SHA-256 `D79190D4F31F5508F1E89E720788B9D856AAC776278EE5C424692AA21A43EB98` |
| Device | Partial evidence on SM-S901U (Android 15) at `192.168.0.137:41865`: one gallery clip imported (`VID_20261210_062653_695.mp4`, 60s), timeline thumbnail rendered, playback measured ~1× (17.03s → 20.26s over ~3.2s), paused cleanly. Multi-clip/>1080p import, proxy-ready confirmation and export-from-original remain pending because the phone returned to active personal use (WhatsApp) mid-walkthrough and interactive taps stopped |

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
| Direct Android gallery for New video/Add media | `ImagePicker.pickMultipleMedia` | Native picker returns app-accessible copies for durable import | Selected files are copied into app storage | Existing import workflow tests | Pending on current build | Host-verified |
| Post-import media cards | Editor Media tab → `MediaAssetGrid` | Real image files or decoded video JPEG thumbnails | Thumbnail path persisted in Drift/app model | New grid and thumbnail-service widget/unit tests | Pending | Host-verified |
| Background high-res proxy | Native import queue → single worker → `ProxyManager` | Preview uses proxy when ready; export always uses original | Completed proxy files reused after reopen | 4 new Rust async proxy tests | Pending | Host-verified |
| Playback clock | Editor provider + AV sync coordinator | One wall-clock origin when engine is ready; serialized start/stop/seek; rate-limited drift correction; preview requests capped at 60 fps even for 120 fps projects; sequential frames skip cache clones | N/A | Existing provider/AV-sync/preview tests | ~1× measured on S22 (see above) | Host-verified |
| Proxy status + cache controls | Preview overlay badge + Settings → Proxies & Cache | Native pending count polled only while >0; export unaffected | Cache size/count from engine | Proxy/provider/settings tests | Pending | Host-verified |
| Timeline filmstrip | Thumbnail worker tiles at real clip timestamps | Tiles decoded via native preview path, shown across clip width | `<asset>_tile<i>.jpg` beside thumbnail | Service + timeline tests | Pending | Host-verified |
| Duplicate reuse / relink / import progress | Import loop + Media tab | Sampled SHA-256 duplicate check before engine import; missing files relink by stable asset ID; per-file progress overlay | DB upsert + engine restore by ID | Import workflow duplicate test | Pending | Host-verified |
| Export hot path | `export_video_internal` | No frame-cache clone/store during export; no same-size resize clone; hoisted resize column math | N/A | Full Rust suite | Pending (needs export run) | Host-verified |
| Phone timeline zoom | Compact timeline auto-fit + smooth follow | Fit-to-width on project load; playhead anchored at 30% while playing | Zoom state only | Timeline/provider tests | Pending re-check with new APK | Host-verified |

## Remaining blockers and next exact task

1. With the S22 idle (not in personal use), finish the walkthrough: multi-select gallery import including a >1080p clip → Media tab thumbnails → 30s monotonic playback with the new fit zoom → proxy-ready badge/cache → short export verified against originals (resolution/codec probe).
2. Profile a real export on the S22 (realtime factor, thermal) before/after the hot-path changes; the structural wins above are host-verified only.
3. Continue the directive's E1/E2 work (PhotoLab curves/HSL vertical slice with native parity tests) as its own milestone.

## Notes on scope

- The exact root-level `EDITORS_PRO_MASTER_PLAN.md` named by the owner was not present; the repository's `docs/MASTER_PLAN.md` was read and used. The supplied engineering directive was committed with the ingest slice (`bd4de888`).
- No custom replacement gallery was built. On the S22 the system picker surfaces as DocumentsUI/Downloads with Videos/Images/Audio tabs; the post-import Media tab is now the modern card grid. A future milestone may explicitly request the Android Photo Picker intent if the owner still sees DocumentsUI on their device.
