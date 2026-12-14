# Editors Pro — Progress Ledger

**Last updated** 12 December 2026
**Branch** `codex/android-apk-build-fix`
**Session baseline commit** `0683246d` (media ingest/proxy slice below was
uncommitted at the time of writing).

This ledger records what was actually run. A check is "host-verified" when the
named command passed on the host; "device-verified" requires a named Android
device/emulator run. Implementation alone is not completion.

## Session entry — immediate gallery, media thumbnails and background proxies — 11 December 2026

Owner/videographer feedback: adding media did not feel like CapCut's immediate gallery, loaded media looked legacy, and inserted media lagged.

**Confirmed causes**

- The editor Media tab rendered generic 64×48 icon rows and video import never populated the existing thumbnail field.
- `import_media` synchronously transcoded an entire >1080p source to a proxy before returning.
- Even after generation, preview decoding ignored the proxy and always opened the original; the frame-cache key also lacked the resolved source path.

**Change**

- Preserved the direct Android Photo Picker (`pickMultipleMedia`) for New video/Add media; no second home-grown gallery was added.
- Added `MediaAssetGrid`: adaptive real-media cards with decoded thumbnails, duration, resolution and type; honest icon fallback while/if decoding fails.
- Video thumbnails now render through the native preview path one job at a time, publish atomically to `media/thumbnails`, and persist their path without changing the stable asset ID.
- High-resolution proxies now run on one lazily started native worker. Import returns after probing; a complete proxy is adopted only if it still matches the active project/source, and completed proxies are reused after reopen.
- Preview may use a ready proxy; export explicitly forces originals. Frame-cache keys include the resolved path.
- Recorded the evidence and remaining device gate in [EDITING_AUDIT.md](EDITING_AUDIT.md).

**Verification**

- Focused Flutter import/media/timeline/provider/AV-sync/preview tests: **71 passed** for the ingest slice; later batches pass their focused suites (see below).
- Full Flutter suite after the follow-up fixes: **528 passed, 0 failed**. The 17 failures reproduced at baseline `0683246d` were fixed: SharedPreferences overrides in adaptive/PhotoLab harnesses, timeline retention in side-by-side and portrait layouts, the stuck preview decoding spinner, and dock label/finder updates.
- Rust library tests: **1041 passed, 0 failed**; proxy tests **21 passed** including async adoption/stale-result/reopen tests.
- Analyzer on changed Dart files: **0 errors, 0 warnings** (older informational lints remain).
- Android arm64-v8a and x86_64 native release libraries rebuilt; debug APK built at
  `build/app/outputs/flutter-apk/app-debug.apk` (188,711,841 bytes, SHA-256
  `95A4D1FCAA3BE5F220E3A2394299D8191394B254551AD0ED7F838FD8A2EA4F66`; release APK from `scripts/build_android_release.ps1` is 117,981,410 bytes, SHA-256 `F671D17C9BC8C1A2F694F2BD94BC3776E9A2D139E5C0DC531FF9E8A0915A7FD4`, native-current but predating the latest Dart-only changes). Flutter now supplies the application-cache directory to the native proxy engine during initialization.
- Device: verified on SM-S901U at `192.168.0.137:41865` — gallery multi-import (576×1024 + 576×614 clips with real thumbnails/duration/resolution) plus three generated 3840×2160 clips; on-device proxies generated after the MediaCodec/`.partial.mp4` staging fixes (`PROXY 480p` badge live, proxy file present in cache); filmstrip tiles rendered; playback ~1× measured twice; the 18s 4K-timeline export probed twice at 1920×1080 H.264/AAC 18.018s from originals (not the proxy): ~5–6 min at 6% battery/power-saving, then ≤102s charged at 52% with power-saving off (91/540 frames at +31s; complete by the +102s sample) — still ≪1× realtime, swscale conversion is the next slice. New-build tap-through verified Effects auto-target + Cinematic apply + Applied tab, inline auto-refreshing Scopes, LUT import (after fixing file_picker's Android "Unsupported filter" for `cube` extensions — `FileType.any` + name validation; invert `.cube` inverted the preview, Remove reverted), Speed opening on the playhead clip, and the EQ panel opening (EqPanel/LutBrowser made scrollable after debug overflow banners). Interactive taps stop whenever the phone is in personal use (WhatsApp/Instagram/TikTok foreground).

**Follow-up batch (same session)**

- Proxy status badge now polls the native pending count (only while >0), shows over the preview on all sizes, and Settings gained Proxies & Cache controls (auto-proxy, quality, size/count, clear).
- Timeline filmstrip tiles are generated at real clip timestamps by the bounded thumbnail worker and rendered across wide clips.
- Import shows per-file progress; identical bytes (same size + sampled SHA-256) reuse the existing asset; missing-media tiles relink by stable asset ID.
- Phone timeline auto-fits zoom on project load (minimum zoom lowered so long projects fit) and follows the playhead smoothly at a 30% anchor instead of jump-centring — the direct fix for “red marker moves too fast”.
- Slow-motion perception fix: the playhead clock measured exactly 1.00× on the S22 (13.33s→19.50s over 6.17s; burst frames all changed), so the lag was preview delivery — a 120 fps project requesting 120 decodes/s. Preview cadence is now capped at 60 fps, and sequential playback frames skip the native frame-cache clone/put.
- Export hot path: no frame-cache clone/store during export, no same-size resize clone, hoisted bilinear column math.
- Tools-pages audit (owner question: why Effects needs a selected video, what "Stack" is): Effects now auto-targets the clip under the playhead when nothing is selected (an explicitly selected audio/text clip is respected with a hint), and "Stack" is renamed "Applied" with its meaning spelled out ("Applied top to bottom. Reorder with the arrows.") — it is the ordered per-clip effect render list, kept because render order changes the picture. The same auto-target now applies to Speed and Keyframes (previously dead "Select a Clip" pages), and the fake "Graph editor expanded mode coming soon" button was removed.
- LUTs page: import reads via stream (SAF/content-URI picks with no plain path previously failed silently), intensity is disabled until a LUT loads, Remove clears it, and reopening a project restores the saved LUT state via the new `getActiveLut` read-back (engine-global grade in `get_frame`, not per-clip). Scopes now render inline and auto-refresh on open from real `compute_scopes` data (not live; refresh tap still available).
- Audio EQ page: fixed a silent no-op — with nothing selected it persisted to a hard-coded `default_audio_track` id the mixer never reads. It now resolves the real track and loads stored EQ (`getTrackEqSettings` + `EqSettings.fromJson`, always 8 bands) instead of opening flat and overwriting on first touch. Also fixed a pre-existing compile break in `engine/tests/saved_render_state_test.rs` (missing `compressor` field); the suite passes 3/3. Mixer mute conflation fixed in the 12 December batch below.
- Speed 0.5× error (owner report): three stacked causes — the editor passed `SpeedSegmentData` objects to a provider expecting maps (runtime throw swallowed into an invisible `lastError`), the double unawaited apply (constant + curve), and native `set_speed_curve` never recomputing duration. Native command now validates, preserves the source range via exact easing integrals, retimes duration, ripples later clips (absolute keyframes shifted), and undoes/redoes cleanly; snake_case easings parse correctly; the provider returns success and fully syncs the Dart project model; the editor applies once (on release for slider/canvas drags), reverts with a visible error on rejection, and loads the stored curve on open. Graph relabelled on a log scale (the old mid-canvas "1x" line was misplaced) with endpoint-only drags so the panel scrolls. New Rust tests: retime workflow (6) + integral/easing (4).
- Scopes redesign (owner checklist): canvas-first layout via the design-system segmented control, no duplicated headings or filler boxes, specified tabular captions (legal-range %, chroma peak, shadow/mid/highlight buckets), loading spinner + success pulse, bucketized painting, vectorscope overlay anchored to the plot, histogram legal bounds as verticals. Transitions moved into Effects as a "Cuts" tab with visual tiles (icon/name/selected check) and playhead auto-target; All-tools "Transitions" routes there.
- Timeline usability: filmstrip tiles backfill on project open (previously only made beside a first thumbnail, and a 36–90dp width dead zone rendered neither filmstrip nor fallback thumb), density raised to ~1 tile/1.5s (max 24); scrubbing works by ruler tap/drag, empty-track drag (scale focal-point — pan recognizers lose to the pinch recognizer on that detector), and dragging the playhead itself (previously `IgnorePointer`). Verified on S22: frames visible on all gate clips, ruler tap + drag seek correctly.
- Bottom strips: main and clip strips are horizontally scrollable fixed-width icon+label items (nothing squeezed); while a panel is open on portrait phones the strip becomes a context strip with a Back icon (resets scroll so Back is always visible) plus direct panel switches, and the panel-header close X is hidden in that mode to avoid duplication. SmartEdit status messages moved to the top of the panel (were below the fold).
- Export hot path: RGBA→YUV420P now uses a reused swscale context (scalar fallback kept; fresh output frame per encode because `send_frame` holds a reference), and compose/video-encode/audio stage timings are logged per export. 30ms fades now apply at true clip boundaries in the timeline mix (click-free cuts; mix-window edges untouched) with unit tests.
- Homepage instant preview: covers persist to `project_entries.thumbnail_path` (every save previously wrote NULL) and render instantly behind an mtime freshness gate while `ensure()` re-validates by hash; preview digests cached per session; the 3 most recent projects prefetch playable previews on home load; the dialog drops its loading bar once the cover arrives.

**12 December build-first batch (device test deferred by owner request)**

- Software decoder sequential streaming: `decode_frame_at` previously reseeked to a keyframe and discarded up to a GOP of frames on *every* call — the dominant cost of sequential export/playback. It now keeps a streaming cursor like the hardware decoder (nearby forward requests decode ahead; backward/large jumps reseek; `seek_to`/`open` reset the cursor).
- Editor preview placeholder hardening: a thrown decode with nothing queued previously left the placeholder stuck until the next seek. `_requestFrame` now retries the current position once on failure and surfaces a visible "Frame unavailable" note instead of spinning silently (empty results remain legitimate placeholders and are not retried — the full suite's text-overlay preview tests caught and corrected an initial retry-on-empty version). (Device logcat confirmation still queued.)
- Mixer mute is now its own flag end to end: native `set_track_muted` command with undo, `muted` on `TrackInfo`/`TrackStateDto` and the Dart DTOs/`TrackModel`, mix audibility = visible && !muted (track visibility no longer doubles as the mute switch), ducking analysis skips muted tracks, mixer UI calls `setTrackMuted`. Covered by `engine/tests/track_mute_workflow.rs` (2 tests).
- PhotoLab Curves + HSL vertical slice: native master + R/G/B tone curves (Catmull-Rom through control points, mirrored phantom endpoints so a two-point curve stays exactly linear; 256-entry LUTs) and an 8-band HSL mixer (hue degrees, saturation scale, luminance shift) run in the single shared preview/export render path on encoded values after contrast. Dart recipe carries `curves`/`hsl` with strict validation, omitted from JSON when identity/neutral (legacy recipes load unchanged), and the Adjust panel gains a curve graph editor (tap to add, drag to move — grab detection anchored to the touch-down position, not the post-slop pan-start), channel chips, Input/Output point sliders, Add/Remove/Reset point, and per-band HSL sliders with reset. All edits flow through the existing undo/save/export plumbing. Tests: native `curves_and_hsl_mixer_match_between_preview_and_export` (preview/export parity + invalid rejection) and Dart model/widget round-trip tests. Saved PhotoLab looks now also capture curves/HSL (omitted from the portable format when identity/neutral; legacy looks still import) and applying any look replaces the whole colour grade while leaving geometry/masks with the target photo.
- Cloud services decision (owner monetisation question): core editing, preview and export stay offline/native — predictable cost and privacy, works without a network, no per-render meter on the critical path. Optional cloud AI enhancements behind explicit consent + entitlement (the existing SmartEdit pattern) remain acceptable as a premium layer; rejected for the core are metered render/preview APIs and CLI-style recipes the native engine already covers.
- **Parallel audit fixes (3 subagents, integrated + reverified by main agent):**
  - *Preview placeholder root cause:* a corrupt/stale registered proxy (adopted on reopen checking only exists+non-empty) hard-failed every preview decode, and retrying re-asked the same proxy forever. `decode_asset_frame` now unregisters a failing proxy, drops its cache entry, resets the decoder and decodes the original once (export unaffected — it never attempts proxies). Also fixed: fps≤0 playback-timer starvation (one frame ever requested), paused-apply discarding preview-width JPEGs, retry requiring exact playhead equality, and stale "Frame unavailable" leaking across projects. New Rust test `corrupt_proxy_falls_back_to_original_for_preview` is `cfg(ffmpeg)` — executed and passing (12 Dec): FFmpeg 7.1.2 installed via a vcpkg manifest pinned to baseline `34823ada…` in `C:\Users\user\AppData\Local\Temp\opencode\ffmpeg71\` (current vcpkg ffmpeg is wrong-ABI 8.1.2; ffmpeg-sys-next probes triplet `x64-windows` when not static; binary cache makes reinstall seconds). Recipe: clear the stale persistent `FFMPEG_DIR` process-locally, `VCPKG_ROOT=<that dir>\vcpkg-root-shim`, `LIBCLANG_PATH` = project-local libclang, PATH += `vcpkg_installed\x64-windows\bin`, then `cargo test --offline --features ffmpeg --lib corrupt_proxy_falls_back_to_original_for_preview` → **1 passed**; full `--features ffmpeg --lib` suite then verified **1111 passed**. Dart regression tests added (exception retry; fps-0 recovery).
  - *Export hot path:* the "hardware" decoder is really libavcodec software decode (MediaCodec swap is a stub) and defaulted to **one decode thread** — now frame-threaded (`set_threading(count=0)`). Image clips re-decoded the full photo every exported frame — now a single-entry still cache on the export path (invalidated with the frame cache). `fit_to_canvas` cloned into a blank canvas even for exact-size frames — now returns the decoded buffer directly. `AudioEncoder` drained samples quadratically (`drain().collect()` per AAC frame) — now a cursor FIFO (`PendingSamples`, 3 tests). Scaled-frame reuse in the hardware decoder avoids an ~8 MB alloc/free per frame. Multi-track decoder reopening per layer/frame remains (needs a per-asset decoder pool — deferred, architectural).
  - *Fake-control sweep fixes:* mixer panel cache was never invalidated (faders snapped back, M/S never toggled) — now optimistic overrides + debounced reconcile refetch + snackbar errors + Retry state instead of bogus "No audio tracks yet"; timeline track-header eye/lock/speaker were Dart-only cosmetics — eye/mute now go through the engine (`setTrackMuted`, new `setTrackLocked` command/bridge/dispatch with undo + tests), solo hydrates from `getTrackSolo`; inspector speaker buttons toggled visibility — now real mute; opacity slider fired a keyframe per tick and snapped back — now drag-state committing one keyframe on release, hydrated from saved keyframes; Crop & Transform kept another clip's cumulative values — now keyed by clip and hydrated at the playhead; chroma "Show Matte Overlay" switch did nothing — removed, and its sliders now hydrate from saved parameters; markers lost Sync/Edit/Audio types on reload — engine gained `Sync`/`Edit` types, Audio maps to `musicbeat`, add/delete failures surface and the typed note survives a failed add; speed easing dropdown now rewrites existing segments; export screen's Export button looked live when defaults failed — now visibly disabled with a Retry; Settings had three contradictory "unavailable" tiles above the working Proxies & Cache section — removed, and proxy-cache clear only reports success on success; cloud header claimed "All projects synced" unconditionally — now tracks real success, fetch failures surface, Drive sync refuses to upload the wrong (open) project under another project's identity, and the unreachable conflict dialog (engine strategy unimplemented) was removed; version history was fully implemented but unreachable — added to the home project-actions sheet.
  - *Deferred from the sweep (recorded, not hidden):* template "Create Project" discards the instantiated timeline and assigned media (engine-side fix + Dart registration needed — L); master fader affects preview only, not export/persistence (needs an engine master-gain setting — M); ~a dozen unreachable widgets/dead bridge methods with no user visibility (cleanup or wire later); native `get_frame` hang would strand `_fetchingFrame` (needs device thread dump to confirm).

**Verification for this batch (host):** Rust lib suite **1052 passed** (`--no-default-features --test-threads=1`); Flutter suite **538 passed**; analyzer on all changed Dart files 0 errors/0 warnings. `scripts/build_android_release.ps1` completed both ABIs (arm64 + x86_64, ~4 min each) and built `app-release.apk` (118,227,802 bytes, SHA-256 `34F8B3EE3222F27D160D791CC1EC792D2D419F662E1F92A86987DD0E1357A68A`, debug-signed testing APK) — this compile-checks all FFmpeg-gated changes (decode threading, scaled-frame reuse, audio FIFO glue, proxy fallback). Not host-verifiable here: executing the `cfg(ffmpeg)` corrupt-proxy test (no host FFmpeg libs to link) and all on-device checks queued below.

**Subagent batch 2 — device recheck (partial) + template/master/library/panels/scopes/aspect/PhotoLab/video (all integrated, host-verified)**

- *Device recheck (S22, release APK `34F8B3EE…`, gated-in then blocked when the phone was reclaimed mid-run):* install ✓; clean gate project opens with real filmstrip frames + PROXY badge ✓; ruler tap/drag and playhead-handle scrub ✓; context-strip Back + panel switching ✓; homepage cold start 362ms with instant cover for the gate project ✓ (tap-to-playable 1–3.7s). Found: **B1** speed retime didn't update duration/clamp (engine correct; Dart speed paths never refreshed `EditorState.durationMs`), **B2** Scopes Waveform black after Refresh (painter `lo=-1` RangeError — see EDITING_AUDIT), **B3** empty-track drags losing the arena to scroll pans (36px vs 18px slop), **B4** duplicated ruler labels, **B5** cover spinner inconsistency (observation). B1/B3/B4 fixed with fail-before tests (duration now derived from clips' end; dedicated 8px scrub recognizer + non-scrollable horizontal physics; label dedupe). Not reached: export timing/PSNR, Cuts apply/remove, mixer/track-toggle verification, formal placeholder logcat, PhotoLab curves check — requeued below.
- *Template Create Project (was HIGH-deferred):* engine now installs the built timeline with imported/remapped assets (unassigned slots = gaps), verifies resolution, rolls back on failure; Dart registers project/assets/`.epp` like normal creation and only navigates on success. 27 Rust + 3 Dart tests.
- *Master fader:* persisted `master_volume` in `.epp` (serde-defaulted, sanitized), applied once in the shared mix (preview+export), preview double-gain removed, restored on open. Rust exact-half/clamp/round-trip tests.
- *Library expansion:* 13 new looks (28 total, all overrides range-validated by test), Solarize + Pixelate primitives, Circle/Diagonal/Clock wipes wired into the real `transition_to` render path (not just `blend_frames`), canvas-composition tests through `get_frame` + `.epp` round-trip.
- *Panels restored honestly:* Lens Correction + Noise Reduction pipeline arms implemented (NR luma/chroma bugs fixed, rayonned), Film Grain picker wired with stock presets, Performance overlay wired and fed real timings. Stabilization (needs pre-analysis stage), Color Grading (no engine LGG apply), Advanced Trim (redundant) restored-hidden with documented reasons. Multicam (whole-timeline angle switch), batch export queue (sequential, open-project), captions (SRT/VTT import → real text clips; engine `transcribe()` is a simulator — fake auto-transcription removed).
- *Scopes perfection:* B2 painter crash fixed; unified full-range BT.709 (was mixed 601/709) with rounding; skin-tone line corrected; parade caption aggregates RGB; legal boundaries aligned engine↔painters↔captions; payload capped at 640px stride; stale-keyed by (playhead, renderRevision) with STALE badge in playback. 12 Rust + 18 Dart tests incl. goldens.
- *Aspect ratios:* PhotoLab crop full set (Original…9:16 + Freeform sliders, centered/clamp-exact math extracted + tested, rotation semantics documented); canvas +21:9/2.39:1/3:4 (even dims, ≤0.11% error) and fixed the pre-existing 4:5 preset bug (0.45 ratio → exact); export +Social Portrait 1080×1350 with resolver de-duplicated so presets can't silently fall back.
- *PhotoLab curves dead-on-device:* vertical point drags lost the arena to the Adjust ListView scroll (host test only dragged horizontally). Custom recognizer claims near-point drags on touch-down, yields scroll elsewhere; tap-empty adds a point. Fail-before tests prove both. *Equipment:* Highlights/Shadows/Whites/Blacks, Vibrance, Clarity/Texture (low-res blur maps), Vignette, deterministic Grain — native parity, serde-defaulted recipe fields, captured in looks. *Restyle:* grouped Tone/Curves/HSL cards, glowing curve graph, tokenized rail/preview; video chrome likewise tokenized (preview toolbar, strips with trailing fade, All-tools tiles) with finders preserved.
- *Integration fixes by main agent:* fake-repository `instantiateTemplateProject` stubs (inspector/app tests), recovered Scopes `_scopesAppliedKey` wiring clobbered by a concurrent `git checkout` (snapshot in Temp was used; verified 5 refs + scopes suites green), audio integration-test expectations updated for cut-edge fades (pre-existing failures at HEAD), speed-retime batch-split test updated to retimed duration semantics, malformed `hardware_encoder` doctest marked `ignore` (pre-existing). The earlier "delete dead widgets" pass is superseded by restoration above — final deletions are only the proven-redundant `audio_eq_panel.dart`, `video_scopes.dart`, `video_clip_preview.dart` (superseded by eq_panel/color_scopes/engine preview).

**Codex batch (committed `14927d72`, pushed to `origin/codex/android-apk-build-fix`)**

- 18 new transition types (SpinReverse, SplitClose/Open, Mosaic, DipWhite/Black, Cover×4, SlideDown/Up, BarnDoors, Letterbox, Diamond, Blinds, Checkerboard, CrossIris) — 33 total; `pickGallery` service (ImagePicker + documents fallback, cancellation distinct from failure) wired into home new-video, editor add-media, PhotoLab, and template slots; Effect Comparison before/after screen (`compareClipEffects`) wired from the catalog; timeline panel, effect catalog, transition picker, export screen (batch queue retained), template browser, and Studio theme/motion reworked; Android storage integration (Kotlin); filters additions; arm64 `.so` rebuilt.
- Baseline over the batch (main agent): Rust lib **1092 passed** (serial), Flutter **636 passed**, targeted canvas/catalog/timeline/comparison/gallery/export suites green. APK hygiene: old APKs deleted; only the latest release APK remains in `build/` plus a send-ready copy at `Desktop\EditorsPro-latest.apk` (at that time `61B5738B…`; superseded by later rebuilds — always re-verify hash).
- Approved follow-on plan (owner-approved 13 Dec): Phase 1 harden Codex batch (all 18 transitions through the real `transition_to` path with pixel tests, comparison honesty, timeline/export regression audit vs B1/B3/batch/presets); Phase 2 performance (measured preview-path breakdown, compose single-layer fast path, decoder-pool only if reopen cost is material); Phase 3 visual fidelity (preview resolution policy, color-matrix/range consistency across decode→proxy→preview→scopes→export, downscale filter quality); Phase 4 device recheck remainder on the rebuilt APK; Phase 5 docs/commit/push per phase.

**Verification for batch 2 (host):** Rust full suite (`--no-default-features --test-threads=1`): lib **1080 passed**, every integration binary passed (incl. audio_channel 6/6 after fade-expectation fixes, split workflow after retime-semantics update); parallel-mode `bench_cpu_brightness_1080p` wall-clock assert is flaky under load only (passes isolated/serial — pre-existing). Flutter suite **610 passed**. Analyzer on all changed Dart files: 0 errors/0 warnings. `scripts/build_android_release.ps1` completed both ABIs and built `app-release.apk` (118,802,166 bytes, SHA-256 `B50B8D3FA2C64073C52196B7F82F9269732C917F64D35518604A44EDDEE08043`, debug-signed testing APK) — compile-checks all FFmpeg-gated changes in this batch (decode threading, lens/NR pipeline arms, transition renderer branch, scopes downsampling glue).

**Batch 3 (queued items completed + device recheck resume)**

- *Device recheck resume (new port 33283):* install of `B50B8D3F…` verified; **B1 verified fixed on device** (Speed 0.5× → duration 00:23.00, ruler-end seek clamps to 23.00, back to 1.0× → 18.00). Phone reclaimed again immediately after (TikTok foreground) — Scopes/Cuts/mixer/placeholder/PhotoLab/template/export items blocked again; gate project left clean (1.0×, 18.00s, no transitions/effects) for the export comparison. Evidence: `Temp/opencode/device-recheck2/`.
- *Stabilization:* clip pre-analysis stage (33 ms sampling, ≤320px estimation, Gaussian-smoothed trajectory, raw deltas persisted on the effect so smoothing rebakes free; cache key = clip/asset/trim/speed/source-duration), applied before clip keyframes with 10% centre crop in the shared path; panel surfaced with explicit Analyze. Synthetic shake: mean motion 4.000→0.000 px/sample; strength 0 exact identity. Translation-only; variable-speed honestly rejected; analysis synchronous (≤1800 samples).
- *Lift/Gamma/Gain:* ASC-CDL per-channel in linear sRGB (256-entry LUTs, rayon; neutral bit-exact), catalog + inspector panel wired with exact hydration (wheel float math avoids the `Color` quantization trap). Pipeline + `.epp` round-trip tests.
- *PhotoLab per-mask adjustments:* mask contrast/saturation/warmth as weighted sums feeding the exact global formulas (exposure-only masks pixel-identical; opposite masks cancel); serde-defaulted, omitted when neutral. Saturation-only masks now work.
- *PhotoLab histogram:* 128-bin/channel Rec.601 histogram from the displayed preview bytes (dart:ui decode, stride-sampled ≤65k px, debounced, honest-empty on failure), fixed-height strip under preview.
- *Scopes orientation:* vectorscope painter now uses the broadcast convention (+Cr/red up; engine grid data unchanged, painter mirrors vertically) with R/Mg/B/Cy/G/Yl graticule labels and the corrected skin-tone line (−128.9° canvas direction). This addresses "displayed scopes don't make sense" alongside the B2 crash fix (in the same build the device just installed).
- *Proxy test executed:* see batch-1 bullet — FFmpeg 7.1.2 via pinned vcpkg manifest; `--features ffmpeg` lib suite **1111 passed**.

**Verification for batch 3 (host):** Rust lib 1080 passed (serial, no-default-features) + all integration binaries; `--features ffmpeg` lib suite **1111 passed** (vcpkg FFmpeg 7.1.2 env, recipe in batch-1 bullet); Flutter suite **610 passed** (pre-batch-3 count; batch-3 suites run targeted: effects 388 lib, photo_lab 18 Rust + 43 Dart, effect_panels 16); analyzer 0 errors/warnings on touched files. Android rebuild completed both ABIs; `app-release.apk` 119,146,230 bytes, SHA-256 `61B5738B04D0ACEC03DC591CF02629AC874A1BAE77735EAC429C2A3E831E192D` (debug-signed testing APK; includes stabilization/LGG/mask/histogram/scopes-flip). Device: B1 PASS on S22; remaining items requeued.

**Batch 4 — Codex-batch hardening + performance + visual fidelity + artistic + pro audio + interchange + motion + RAW + PhotoLab serious tools + settings/app-wide/persistence audits (owner-approved plan, integrated)**

- *Hardening (Codex batch `14927d72`):* all 18 new transitions verified through the real `transition_to` path (canvas pixel tests, `.epp` round-trips, catalog completeness); Effect Comparison semantics verified + identical-frames honesty notice; timeline/export rewrites regression-audited (filmstrip backfill, B3 scrub, B1 duration, batch queue, Social Portrait, defaults Retry) with new tests. No production transition fix needed.
- *Performance:* preview path measured (JPEG encode dominates; raw-RGBA rejected on measured numbers — FFI wire is a JSON number array, ~3.7 bytes/byte); compose single-layer fast path implemented (~35–40 ms/frame at 1080p host, pixel-identical oracle tests); decoder-pool design gated on device `open()` measurement (not implemented blind). Ruler repaint split (playhead layer) by main agent.
- *Visual fidelity:* preview cap now display-derived (720…1280, was hard 720/suddenly soft on S22 landscape); **color bug fixed** — decoders used swscale BT.601-limited defaults for everything; now a shared policy (`decoder/color_scaler.rs`) honors stream tags (untagged heuristic by height), export encodes BT.709-limited and tags the bitstream, proxies carry matching tags. Anti-aliased downscale for preview/compositor/proxy (were NN/point-bilinear); effect-thumbnail stale-cache bug fixed (v3 key + revision, broken `invalidateClip` prefix).
- *Artistic:* 12-look film/genre pack (48 presets total, override-validated); text/caption style presets on a newly plumbed extras contract (background/outline/shadow/animation — renderer-verified; Neon Glow/serif/slide-bounce honestly dropped with reasons). Color Match (histogram-stat derivation → filter params), Auto Balance (median-luma → 118), Loudness Normalize (persisted LUFS target, ±12 dB clamp with −1.5 dBFS peak cap, applied after master in the shared mix).
- *Pro audio:* timeline audio previously ignored clip speed entirely (wrong segment+pitch) — now tape-resample of the consumed range plus optional per-clip pitch-locked WSOLA stretch (ZCR-measured ≈1.00 at 0.5/0.75/1.5×, split from speed 1.0 bit-identical path); AAC delay measured (MP4 edit-list already exact; MKV decode now trims priming, +15 samples residual).
- *Interchange:* OTIO subset export (gaps/transitions/markers/effects metadata, variable-speed integral-average flagged, unsupported list embedded in every export) + portable `.epp`+media archive (Stored zip, CRC-verified import, ID-collision remap, rollback) with round-trip tests.
- *Motion:* frame-blend slow motion (per-clip toggle, constant <1×, actual-timestamp fractions, monotonic decoder holds; debug 1080p blend ~200–300 ms/frame measured — ships opt-in) and multicam FFT audio sync (confidence-gated ≥0.3 refusal, one-undo track shift).
- *Decoders:* PTS start-time normalization in both decoders (fixture-verified: first frame 1500 ms → 0), display-matrix rotation (displayed dims, post-scale remap, mirror logged+ignored), **MediaCodec byte-buffer decode implemented** with prime-and-fallback (no-surface transfer is impossible in bundled FFmpeg; device validation pending), 10-bit sanity verified. Proxy-of-rotated-source caveat documented (own decode path).
- *Interpret footage:* per-clip matrix/range/rotation/fps overrides (serde-additive, manual wins, honored in preview/proxy/export via one path; proxy timestamps-collapse bug found+fixed during audit). Coverage: H.264/ProRes/DNxHR/HEVC10/2020/VP9/VFR/601-full/rotation probe+decode+proxy PASS on generated fixtures; **AV1 fails on bundled FFmpeg 7.1.5** (native decoder hwaccel-only, no libdav1d in host or Android builds) — engine selects libdav1d when present and MediaCodec AV1 where the device offers it; dav1d host proof deferred (rebuild stalled/killed, agent finalized honestly).
- *RAW PhotoLab:* embedded-JPEG preview extraction for CR3/CR2/NEF/ARW/DNG/ORF/RW2/RAF/PEF (hand-rolled bounds-checked TIFF parser + CR3 BMFF scan, largest preview wins, honest format-named errors), `is_raw_preview` badge end-to-end. Editing is at embedded-preview quality (documented in UI), not 14-bit demosaic.
- *PhotoLab serious tools:* brush+erase masks (¼-res fields, full adjustment set), fine rotate −45…45°, perspective keystone, sharpening + luminance/colour NR, WB Temp/Tint, B&W mixer, zone grading (slider v1), batch sync-adjustments, 16-bit PNG export with sRGB/gAMA/cHRM chunks. Display-P3 (needs gamut conversion, not just a tag) and 2D wheels deferred with reasons. Presets don't yet capture the newest WB/detail/mono/grading fields (batch sync does).
- *Settings verified:* cloud provider + proxy auto/quality persistence fixed (were session-only), proxy-clear success now verified by re-read, dead settings state removed, AI execution-mode revert-on-failure, dropdown/slider overflow fixes; router no longer recreated on cloud-flag toggle (app-wide sweep). *Persistence audit:* markers now persisted in `.epp` (were memory-only + leaked across projects), legacy serde defaults for track/clip fields, atomic unique-temp saves with fsync, CRC hard-fail, source-replacement cache invalidation, master/loudness push flush before save, speed-retime atomicity, unknown-enum graceful degradation (9-test compat suite). *App-wide sweep:* 12 fixes (track-op Dart sync — headers/inspector were stale, templates back button, double-tap route guards, sort/grid persistence, cover resurrection, marker-jump crash, onboarding persistence honesty, cloud copy).
- *Main-agent integration fixes:* scopes staleness wiring recovery (concurrent checkout incident), AI Connections OpenAI credential fallback wired into SmartEdit/PhotoLab client, settings cloud subtitle honesty, ruler playhead repaint split, import-workflow fake signature, text-overlay test scroll, home header Wrap overflow, audio fade/retime test expectations, malformed doctest ignored.

**Verification for batch 4 (host):** Rust `--no-default-features` lib **1196 passed** + every integration binary passed (serial); `--features ffmpeg` lib **1220 passed** (vcpkg FFmpeg 7.1.2, recipe in batch-1 bullet); Flutter **722 passed**; analyzer 0 errors/warnings on all changed Dart files. Android rebuild completed both ABIs; `app-release.apk` 121,310,206 bytes, SHA-256 `22DD2F03467202B120E6F715356114290227E80E9D7EE5F40B7DFF755E5A1B01` (debug-signed testing APK; send-ready copy at `Desktop\EditorsPro-latest.apk` with identical hash; all older APKs deleted so only the latest remains). Device: B1 verified on S22 (batch 2/3 runs); remainder (Scopes visual, Cuts, mixer persistence, placeholder logcat, PhotoLab curves/template/export PSNR) still queued for an idle window on the final APK.

**Next exact task:** install the batch-4 APK on the S22 (user to reconnect/authorize when ready) and complete the remaining device checklist; then vendored-FFmpeg libdav1d rebuild for true AV1 software decode if device MediaCodec AV1 is absent.

## Local processing and Studio workflow — 8 December 2026

- Studio returns to the top of the dashboard. Templates and AI have their own bottom navigation destinations. New video opens the media picker and opens the editor with the selected media. Blank project is still available for custom project settings.
- Requested preview playback takes priority over queued cover generation. A saved cover can display while the five-second edited preview renders.
- SmartEdit can propose edge silence trims and up to eight beat cuts for supported clips at normal speed. Analysis uses source audio on-device, runs one job at a time, and caps decoded PCM to two minutes. Applying changes uses the existing review and undo path.
- AI Connections offers Auto, Local AI and Connected AI preferences. The connected SmartEdit and PhotoLab operations ask before sending request data. The caption path now reports unavailable instead of generating sample captions.
- Flutter passed 83 focused tests and Rust passed both silence analysis tests. Both Android native targets compiled and the debug APK built. The Galaxy S22 was locked and the disposable emulator stayed offline, so device analysis, the picker import walkthrough, and preview timing remain open.
- A packaged speech model, the Model Centre, and thermal protection and cancellation remain future work.
- Play catalogue and entitlement work is documented in [MONETIZATION.md](MONETIZATION.md). Release signing, backend-verifiable purchases, the Creative Store, rewards and owner administration remain pending.

## Verified host baseline — 6 December 2026

| Check | Command | Result | Log |
| --- | --- | --- | --- |
| Flutter dependencies | `flutter pub get` | Resolved against local Flutter 3.44.2 / Dart 3.12.2 | — |
| Flutter analysis | `flutter analyze --no-fatal-infos` | **0 errors, 0 warnings**, 735 informational lints | `build/meter-analyze.log` |
| Flutter tests | `flutter test --no-pub` | **471 passed, 0 failed** | `build/meter-flutter-tests.log` |
| Rust library tests | `cargo test --manifest-path engine/Cargo.toml --offline --no-default-features --lib -- --test-threads=1` | **1025 passed, 0 failed** | `build/meter-rust-tests.log` |
| Rust mixer focus | `cargo test ... --lib audio::mixer -- --test-threads=1` | **15 passed, 0 failed** | console |

Historical pre-session baseline: 466 Flutter tests, 1,020 Rust library tests,
0 analysis errors/warnings. The totals above include the new metering work.

Flutter/Dart SDK: `C:\Users\user\Downloads\flutter_windows_3.44.2-stable\flutter\bin\flutter.bat`
Rust 1.98.1. Java 26.0.2. Android SDK `C:\Users\user\AppData\Local\Android\sdk`.

## Session entry — premium UI pass (master plan §4.4) — 7 December 2026

Owner feedback: the previous UI/UX implementation was not acceptable. Work was
scoped to the surfaces the plan names as broken, not a cosmetic recolour.

**New design system**

- `lib/core/theme/studio_tokens.dart` — canonical tokens (`#0B0C0F` canvas,
  `#16181D` surface, `#24272E` elevated, `#328BFF` accent) plus spacing, radii,
  motion curves/durations and tabular timecode styles.
- `lib/core/widgets/studio_motion.dart` — `StudioPressable` (squash & stretch,
  anticipation, spring release, haptics, honest disabled state),
  `StudioStagger` (pose-to-pose entrance), `StudioSegmented` (sliding pill,
  slow-in/slow-out), `StudioSheetHandle`/`StudioSheetFrame`,
  `StudioTapTarget` (48 dp hit areas). All primitives collapse to instant when
  `MediaQuery.disableAnimations` is set.

**Effects Studio rewritten** (`effect_catalog.dart`)

- Opens on a populated visual library instead of an intensity slider: segmented
  Looks / Visual FX / Stack / Saved, search, favourites, category chips plus a
  complete category menu, 3-column visual tiles (4 ≥ 620 dp, 2 < 330 dp).
- Tiles use the selected clip's real thumbnail where available and never a
  stock image implying a rendered effect; the canvas remains the true preview.
- Selecting a look reveals the intensity/switch/reset/bypass bar; Visual FX
  applies effects with a blue `+` and lists the applied stack inline.
- Every existing behaviour preserved: native catalog, apply/remove look, effect
  parameters (one commit per gesture), save/import/export/delete user looks.

**Tool discovery** (`all_tools_sheet.dart`, new)

- `AllToolsSheetView`: rounded sheet with 36 × 4 handle, one-line title, search
  field, pinned/recent sections and 4-column (5 ≥ 520 dp) icon grid covering
  Media, Inspector, Transitions, Slip, Overlay layout, Effects, LUTs, Scopes,
  Audio EQ, Mixer, Speed, Keyframes, Markers, Text, SmartEdit.
- Reached from the editor dock ("All tools"), the mobile left panel ("All")
  and the existing overflow menus.

**Editor dock** (`mobile_clip_tools.dart`)

- One dock, five full-width slots: Split, Trim (menu: trim start/end, ripple
  trim, roll, slide, slip), Effects, Text, All tools. Each slot is a fifth of
  the dock with a 54 dp hit area. Destructive/occasional commands stay in the
  clip info row overflow.

**Header and timeline**

- Complete current/total timecode chip in the phone header at ≥ 480 dp inside
  `Flexible` + `FittedBox`, so large text scales shrink it instead of
  overflowing; the transport always shows complete time.
- Timeline keeps 132 dp with an inspector open (was 98), clips use token track
  colours, 7 dp rounded corners, a tonal gradient and a blue outline + soft
  glow for selection instead of a filled blue block.

**Studio home** (`project_home_screen.dart`)

- Removed the floating New Project button that covered the last project row.
- Full-width blue "New video / Start creating" tile (78 dp) replaces it.
- Quick tools are now evenly spaced 66 dp tiles (PhotoLab, Presets, Search)
  instead of a horizontally scrolling chip strip that clipped the last chip.
- Project cards are borderless: cropped 16:9 artwork (`BoxFit.cover`), metadata
  on the canvas, empty state scrolls at large text sizes. `ProjectCover` gained
  a `fit` parameter (gallery crops, preview dialog still letterboxes).

**Verification**

| Check | Command | Result |
| --- | --- | --- |
| Flutter analysis | `flutter analyze --no-pub --no-fatal-infos` | 0 errors, 0 warnings |
| Flutter tests | `flutter test --no-pub` | **479 passed, 0 failed** |
| Widget screenshots | `flutter test test/screenshots/ui_capture_test.dart` | 4 PNGs written to `build/screenshots/` |
| Device build | `flutter build apk --debug` | Built and installed on SM-S901U (Android 15) |

**Device evidence** — installed the debug build in place on the Galaxy S22
(`192.168.0.137:43707`) and captured the real Studio home. Before/after are kept
in [`docs/screenshots/device-home.png`](screenshots/device-home.png) and
[`docs/screenshots/device-home-after2.png`](screenshots/device-home-after2.png);
the widget renders are in the same folder (`effects-looks`, `effects-visual-fx`,
`all-tools`, `editor-dock`). The FAB is gone, the quick tools fit, and project
artwork fills its slot. Editor and Effects were **not**
walked through on the device in this session: that needs a project opened and
foreground taps on the owner's phone, which was not done.

**UI tests updated for the new structure (behaviour kept):**
`effect_catalog_test.dart` (tiles are `StudioPressable`, Saved section replaces
"My looks", "Remove look" label), `editor_workspace_test.dart` (dock actions
plus Trim menu, Duplicate via overflow), `adaptive_editor_workspace_test.dart`
(dock Effects) and `app_test.dart` (New Project remains the empty-state CTA).

**Not done / next** — per-effect graded thumbnails (tiles show the clip frame),
persisted favourites/recents, emulator/landscape device walkthrough of the new
Effects and dock, and the Phase 1 device queue below.

## Session entry — real audio metering (Phase 1/2 audio)

**Problem** `lib/features/editor/widgets/audio_meter_bridge.dart` generated
per-track/master levels with `math.Random`. It was simulated UI, not engine
data, and the widget was not reachable from the editor.

**Change**

- Native mixer now measures what it actually renders:
  `engine/src/audio/mixer.rs` adds `MeasureAudioMeters` with per-track peak/RMS
  (aggregated across multiple clips on the same track), master L/R peak and
  RMS, dB conversion clamped to −60…+6 dB, and solo/mute/zero-gain handling.
- `engine/src/api/mod.rs` keeps the last measurement (`last_meters`) whenever
  `mix_audio_at_format` runs, clears it on project activation, and exposes
  `get_current_meters`.
- `engine/src/api/bridge_api.rs` and `ffi_dispatch.rs` expose
  `get_current_meters`; Dart gains `getCurrentMeters()` in
  `lib/src/rust/api/bridge_api.dart`.
- `AudioMeterBridge` now polls the engine every 100 ms, animates at 50 ms with
  instant attack/slow release, decays peak holds, latches clip indicators, and
  treats readings older than ~400 ms as silence so pause/stop decays correctly.
  The native reader is injectable for tests.
- `editor_screen.dart` now renders the real meter row under the loudness strip
  when the audio-meter toggle is on.
- Tests: 4 native meter tests (real levels, solo/mute, silence, multi-clip
  aggregation) and 5 Flutter widget tests (real levels, no data, stale decay,
  clip latch, empty project).

**Verification** Host only. `AudioMeterBridge` uses real engine values, but the
on-device visual/playback behavior has not been re-checked on Android because no
device/emulator is attached.

**Not covered** Per-track meters are measured on the source segments before the
master fader; the master fader is applied by the playback layer. True-peak
inter-sample metering is not implemented for the meters (LUFS true-peak remains
in the loudness analyzer).

## Session entry — playback smoothness, edit safety, effects library

- **Preview playback** `preview_viewport.dart` used a fixed 66 ms decode timer,
  hard-capping preview at ~15 fps regardless of engine speed. It now ticks at
  16 ms and relies on in-flight suppression, so 30 fps footage can display at
  its own rate when decode keeps up. Host-verified by the widget suite; device
  smoothness check pending.
- **Edits pause playback** `EditorNotifier._editableClip` (the entry point of
  every timeline mutation) stops playback first, so splitting/trimming/moving
  no longer runs while audio/preview read the timeline.
- **Effects not visible** Verified on the S22 that applying a look while the
  playhead sat outside the selected clip changed no preview pixel. Preview
  pixels *do* change (190k pixels) once the playhead is over the clip. Every
  effect mutation now seeks the playhead into the selected clip.
- **Distinctive effects** Ten new native filters with real DSP: Film Grain,
  Halation, Chromatic Aberration, VHS, Light Leak, Duotone, Bleach Bypass,
  Tilt Shift, Glitch, Posterize (21 filters total), plus eight new looks
  (Neon Nights, VHS '89, Dreamscape, Bleach, Miniature, Datamosh, Film Stock).
  New tests assert every filter changes pixels deterministically and preserves
  alpha.
- **Phone layout** The transport row overflowed by 35 px after adding the
  meter toggle; tap targets are now shrink-wrapped.

Rust library tests: **1027 passed**. Flutter tests: **475 passed**.

## Session entry — home screen (Studio) polish

- Compact branded header (34 px mark, tighter padding).
- Quick-tools strip (New video, PhotoLab, Presets, Settings) replaces the
  oversized PhotoLab tile; only real destinations are listed.
- Project grid: 2 columns on ordinary phones, 3 on tablets, 4 on wide
  desktops; single column only below 360 px.
- Project cards drop the duplicate Play preview / Edit row: the card opens the
  project, preview stays as a thumbnail button, actions live in the overflow.
- New Project now opens as a rounded, keyboard-aware bottom sheet.

Flutter tests: **475 passed**, 0 analyzer errors/warnings.

## Session entry — UI review and cleanup

- **Category chips** The effect category row no longer clips: chips have end
  padding and the category menu uses an InkWell `child` instead of a 48 px
  `IconButton` inside a 32 px row.
- **Motion system** Removed the unused `StudioStagger` widget and the unused
  `StudioMotion.anticipate/sheet/toast/scale` tokens.
- **Action sheet** The project overflow menu now uses the shared
  `showStudioActions` sheet instead of a private ~150-line copy.
- **Behaviour audit** The Effects rewrite kept favourites, recents, bypass,
  stack, search and saved looks. The dock still reaches every `LeftPanelTab`
  through context tools or All Tools.
- **Device verification (S22, arm64, Android 15)** Home grid, editor launch,
  Effects Studio sections, Visual FX category chips, native effect thumbnails,
  and effect application verified. Adding Brightness and moving its slider
  changed 145,912 preview pixels; a neutral default correctly changes none.
- **Known issue found** When the search field has focus, the keyboard covers
  the effect grid; dismissing it reveals the list. A keyboard-aware inset for
  the tools dock is queued.

Flutter tests: **485 passed**, 0 analyzer errors/warnings.

## Session entry — Studio home redesign

Implemented per the home-screen spec:

- Header: 32 dp brand mark, 20 sp wordmark, subtitle removed; search and
  settings retained.
- New video tile: 76 dp tall, 16 dp radius, blue gradient, smaller type/icon.
- Quick tools: PhotoLab, Templates, AI Settings. Search removed (it lives in
  the header), Audio omitted because no standalone audio destination exists.
- Projects: tab bar replaced by a "Your Projects" heading with sort
  (recent/name/duration) and a grid/list toggle. Canvas presets moved into the
  New Project sheet (16:9, 9:16, 4:5, 4:3, 1:1).
- Cards: 12 dp thumbnail corners, BoxFit.cover gallery crop (canvas and export
  untouched), 14 sp names, 12 sp timestamps, compact duration/overflow.
- Floating translucent capsule navigation: Studio, Projects, Exports,
  Settings. Exports opens the real export entry point (interrupted export or a
  project to export), not a placeholder history.
- Spacing 16 dp margins / 12 dp grid gaps; palette from StudioColors.
- Project covers now pick the brightest of a few sampled frames and the
  preview cache version was bumped so black covers regenerate.

Flutter tests: **485 passed**, Rust library tests: **1027 passed**, 0 analyzer
errors/warnings. Device layout check on the S22 is part of this milestone.

## Session entry — universal AI provider foundation

- New `lib/features/ai/` layer: provider descriptors for 16 providers across 6
  wire-format families, per-family HTTP adapters, capability registry, task
  routing, Keystore-backed multi-provider credential storage and a real
  connection tester.
- AI Connections screen: provider cards, add/edit sheet with key, base URL,
  model discovery/manual model, real Test Connection status, disconnect, and
  per-task model assignment.
- Route `/ai-connections`; the home quick tool now opens it.
- 19 new adapter/store/routing tests (401 auth, 402 quota, 429 rate limit,
  local-HTTP allowance, HTTPS enforcement, key non-serialization).
- Docs: [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md),
  [AI_PROVIDER_MATRIX.md](AI_PROVIDER_MATRIX.md).

Flutter tests: **504 passed**, 0 analyzer errors/warnings. Live provider calls
were not made (no owner-approved credentials).

## Session entry — persisted effect favourites and recents

- `EffectCatalog` now loads favourites (filters and looks) and recently-used
  effects from `SharedPreferences` and writes them back on every toggle/add, so
  they survive a restart. A new widget test covers the recents write.
- Flutter tests: **505 passed**, 0 analyzer errors/warnings.

## Session entry — native compressor DSP

- `EqSettings` gained an optional `CompressorSettings` (serde default keeps
  old projects loading) applied after the EQ cascade in the engine.
- `apply_compressor` is a real feed-forward peak compressor and returns the
  measured maximum gain reduction; `gain_reduction_db` exposes the static
  curve. Five tests cover bypass, real reduction, quiet passthrough, makeup
  gain and the static curve.
- Remaining for this item: the reachable `EqPanel` has no compressor controls
  yet (`AudioEqPanel`, which owns them, is not mounted), so the Flutter readout
  is still the old estimate. Wiring the controls into `EqPanel` and sending
  them through `setTrackEqSettings` is the next step.

Rust library tests: **1032 passed**. Device: the build with these changes is
installed on the S22 (wireless ADB `192.168.0.137:34937`).

## Historical evidence carried forward (not re-run this session)

From `docs/ANDROID_EDITOR_AUDIT_2026-11-21.md`; treat as historical until
re-verified on the current build:

- Galaxy S22 (Android 15, ARM64): import, split, text, audio, save/reopen, 720p
  H.264/AAC Gallery export; interrupted export at frame 81/540 recovered and
  retried; source replacement survived Undo/Redo/save/reopen with decoded
  output; clip gain/mute measured in decoded AAC; voiceover ducking amplitudes
  0.4280 → 0.1118 → 0.4269.
- 16 KB x86-64 emulator: exact packaged APK cold-launched; H.264 encoder stalls
  and now returns a recoverable timeout in ~9.6 s, removes staging, and leaves
  no final video. Playable x86-64 export remains open.
- FFmpeg: both Android ABI builds completed and patch stamps matched; the APK
  passed signature and 16 KB alignment checks for 26 libraries. Artifact
  freshness must be rechecked before the next package.

## Open verification queue

1. Connect an Android device/emulator and re-run the encoder-recovery and
   ducking walkthroughs on the current source.
2. Device-verify the new audio meters during playback, pause, mute, solo, and a
   clipping fixture.
3. Close the x86-64 playable-export gate.
4. Re-run `scripts/build_android_release.ps1` and
   `scripts/verify_android_apk.ps1` when packaging is requested.

## Next exact task

With a device: Phase 1 encoder-recovery + live ducking + audio-meter walkthrough.
Without a device: replace the simulated gain-reduction readout in
`audio_eq_panel.dart` with measured compressor reduction from the native path,
then keep closing simulated surfaces listed in
[FEATURE_MATRIX.md](FEATURE_MATRIX.md).

## PhotoLab polish + app-wide honesty fixes - 14 December 2026

- The PhotoLab library is now a thumbnail grid (engine-rendered 512 px tiles cached per project revision) with search, All/Edited/RAW filters, grid/list toggle, Edited/RAW badges, selection badges for batch mode and designed empty states. List mode keeps checkbox rows; both modes share select-all.
- Editor: Auto tone measures the original photo's luma histogram (robust black/mid/white points, clipping fractions) and applies one undoable correction. Built-in presets are preview cards rendered from your own photo, and the Presets panel rings the look you actually applied until the next edit.
- Presets now capture white balance, detail, B&W mix and grading through a new `PhotoFinish`, and batch "Apply preset" applies the whole look instead of four sliders. Legacy presets import unchanged and reset those parts to neutral.
- AI Connections shows loading/error with Retry and confirms before deleting a key; project archive import is guarded, shows progress and reports failures; Settings sign-out confirms before disconnecting.
- Design round from the owner's references: the Adjust panel now shows an icon tool rail with one active tool (Tone/Color/Curves/HSL/Detail/B&W/Grade) instead of every slider at once, with ruler tick marks behind the sliders; presets are preview cards in a lazy strip rendered from the photo; the library got an editorial header, metadata cards and a dashed New-photo tile. 14 new professional looks (19 total). Camera capture for both video and photo imports (system camera). Spec in [DESIGN_LANGUAGE.md](DESIGN_LANGUAGE.md).
- Verification: Flutter **759 passed** (photo_lab suite 77); analyzer 0 errors/warnings project-wide. Final APK rebuilt and installed on the S22: `app-release.apk` 121,441,674 bytes, SHA-256 `F9FEEB43D6EE79F59A71EA43A6022966F0F005F475B80D7C3C3C29CB25DD2416` (send-ready copy at `Desktop\EditorsPro-latest.apk`).
- Competitive analyses from the same session: [PHOTOLAB_GAP.md](PHOTOLAB_GAP.md), [VIDEO_GAP.md](VIDEO_GAP.md).
