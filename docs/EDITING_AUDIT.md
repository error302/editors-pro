# Editors Pro — Editing Capability Audit

**Date:** 11 December 2026  
**Baseline commit:** `0683246d`  
**Scope of this entry:** media ingest presentation, high-resolution import cost, proxy preview path, and the existing playback-clock fixes from the prior session. This is an evidence snapshot, not a claim that the full PhotoLab/Video Studio programme in `EDITORS_PRO_VIDEO_AND_PHOTOLAB_ENGINEERING_DIRECTIVE.md` is complete.

## Baseline verification

| Check | Result |
| --- | --- |
| Focused Flutter import/timeline/provider/avatar-sync/preview tests | 71 passed after this slice |
| Full Flutter suite | 508 passed, 17 failed |
| Full Flutter baseline comparison | The same 17 tests fail on a clean detached worktree at `0683246d` (adaptive workspace, mobile inspector, text overlay, PhotoLab layout, contextual dock screenshot); these are pre-existing, not introduced by this slice |
| Rust library tests | 1041 passed, 0 failed (`cargo test --lib --no-default-features -- --test-threads=1`) |
| Rust proxy tests | 21 passed, including 4 new async proxy tests |
| Flutter analyzer (changed files) | 0 errors, 0 warnings; informational lints remain in older files |
| Android native builds | arm64-v8a and x86_64 release libraries rebuilt with the LGPL FFmpeg profile |
| Debug APK | `build/app/outputs/flutter-apk/app-debug.apk`, 171,128,863 bytes, SHA-256 `AF61ECC0FB128BDD6838D687E775C483A95AE08C6916FC92FC84778171E719C7` |
| Device | No Android device/emulator was reachable (`adb devices` empty; previous wireless endpoint refused connection), so picker/import/playback device evidence remains pending |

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
| Playback clock | Editor provider + AV sync coordinator | One wall-clock origin when engine is ready; serialized start/stop/seek; rate-limited drift correction | N/A | Existing provider/AV-sync/preview tests | Pending repeat measurement | Host-verified |

## Remaining blockers and next exact task

1. Connect the S22 or another Android device and walk through: New video → Android gallery → multi-select → Media tab thumbnails → Add media → playback for at least 30 seconds. Record monotonic playhead samples and confirm no self-stop/backward jump.
2. Import a >1080p clip and record import return time, proxy-ready time, preview frame behaviour before/after proxy adoption, then export and verify the output was decoded from the original (not the proxy) by resolution/quality evidence.
3. Address the 17 pre-existing Flutter failures separately; do not hide them behind this ingest milestone.
4. Continue the directive's E1/E2 work only after the device ingest/playback gate above is recorded.

## Notes on scope

- The exact root-level `EDITORS_PRO_MASTER_PLAN.md` named by the owner was not present; the repository's `docs/MASTER_PLAN.md` was read and used. The supplied engineering directive was untracked at baseline and is left untouched unless the owner asks to commit it.
- No custom replacement gallery was built. Android's Photo Picker already provides the immediate modern gallery shown in the videographer's reference; duplicating it would add permission and maintenance risk without improving ingest.
