# Phase 1 · EDITORS-PRO Android audit

The goal is to make the existing Android editor reliable before increasing effects coverage or preview throughput. This audit covers checkout `a0b20f14` and the normal Flutter, Rust and Kotlin entry points. The connected Galaxy S22 runs Android 15. Its existing installation predates this checkout, so it can serve as a baseline only.

| Area | Rating | Source evidence |
| --- | --- | --- |
| Architecture | Adequate | `lib/main.dart` installs Riverpod overrides, and `lib/app.dart` defines GoRouter routes. Feature screens use notifier-driven state with services for persistence and the engine. `editor_provider.dart` maintains an editor projection while Rust owns the render timeline. Edit and save paths must keep these in sync. `ffi_dispatch.rs` serializes most native commands on a global engine mutex. |
| Media pipeline | Weak | `StorageIntegration.kt` stages content URIs as native-readable files. The Flutter editor displays composed frames from Rust via `preview_viewport.dart`. Its timer requests an update every 66 ms, with a request already in flight skipped. Rust decodes through FFmpeg and composes raster frames in `renderer/mod.rs`. `decoder/hardware.rs` probes MediaCodec without completing that decode path. `api/mod.rs` renders and resizes each export frame and mixes audio in bounded chunks for `MuxedEncoder`. The named hardware export entry point delegates to ordinary export. |
| Editing features | Adequate | `editor_provider.dart`, `timeline/edit.rs` and `timeline/command.rs` implement basic trims, splits, clip sequencing, speed, undo and redo. The toolbar, timeline and inspector expose clip, audio, canvas and text controls. The Rust renderer consumes filters and text. Aspect and layer composition have Rust coverage. Transition and sticker support need a full author-to-render check before being treated as shipped; the renderer has no direct transition or sticker integration. `project_repository.dart` saves project metadata and the native project, and the snapshot workflow supports restore. |
| Performance and stability | Weak | The composed preview loop and export use separate orchestration, but share native engine access. Per-frame RGBA buffers and Flutter image creation can be costly for large sources. A single 3840 × 2160 RGBA frame requires about 32 MiB, before copies. The export service keeps a foreground notification while Flutter and Rust own the job. Process death interrupts the encode. The native encoder currently opens the final destination before the first frame, and render or trailer errors can leave a partial file there. |
| UI and accessibility | Adequate | `editor_screen.dart` adapts the editor layout. `timeline_panel.dart` provides scroll, zoom and clip handles, with some explicit semantics. `editor_toolbar.dart` supplies action tooltips. Flutter widget tests cover the adaptive workspace, timeline and editing controls. Scrub latency, gesture competition and TalkBack usability still need device observation. |
| Code quality | Adequate | Flutter and Rust have focused tests for edits, composed preview, project save/restore, export settings and media workflows. The timeline projection and the two preview paths deserve careful regression coverage. `build.gradle.kts` checks native binary freshness by timestamp and excludes legacy FFmpegKit wrappers. The original FFmpegKit project is retired. [Upstream repository](https://github.com/arthenica/ffmpeg-kit) |
| Android compatibility | Adequate | `android/app/build.gradle.kts` sets min SDK 24 and compile/target SDK 36, with ARM64 and x86-64 builds. `StorageIntegration.kt` has API 29+ MediaStore publishing with a pending row and a legacy branch. `ExportService.kt` selects the foreground-service type by SDK. The code has no resumed export after process death. Android 15 also imposes a timeout on background media-processing foreground services. Codec support must be qualified separately for each device and bundled encoder. [Android service timeouts](https://developer.android.com/develop/background-work/services/fgs/timeout) |

The 66 ms timer establishes a request ceiling of about 15 per second for that path. It supplies no measured latency or frame rate. The checkout gives no device-wide proof for 4K HDR, variable frame rate, unusual rotation metadata, denied storage access or Android 10–14 compatibility. Each requires a controlled fixture or a representative device.

## Phase 2 · Ordered improvement plan

Order reflects user impact and the effort needed to verify the smallest change. Implement one editor change at a time.

| Priority | Group | Problem and cause | Smallest change and affected files | Risk and expected impact |
| --- | --- | --- | --- | --- |
| 1 | Critical | Failure or cancellation can damage the final output because the muxer opens that path before completing encoding. | Stage beside the destination, check cancellation before publishing and rename after finalization. Exercise successful replacement and forced interruption in the native export tests. `engine/src/api/mod.rs`, `engine/Cargo.toml`, `engine/tests/high_frame_rate_workflow.rs`. | Medium. Protects the previous output and removes partial files on handled failures. |
| 2 | Critical | Process death discards in-memory export state. A foreground-service timeout can also interrupt Flutter-owned work. | Persist enough job state to mark interrupted jobs on relaunch, remove staging data owned by those jobs and wire timeout handling. Verify kill/relaunch before adding automatic retries. `ExportService.kt`, `MainActivity.kt`, `export_provider.dart`, native export lifecycle. | Medium. Makes interruption and retry predictable. |
| 3 | High value | Composed playback requests frames on a 66 ms timer and may serialize behind other native work. | Instrument first-frame and scrub latency on the phone. Try a size-limited composed preview with the existing proxy path and latest-request scheduling. `preview_viewport.dart`, `proxy_provider.dart`, `engine/src/pipeline/preview_pipeline.rs`. | Medium. Reduces decode and copy pressure. Measure before setting a 60 fps target for each device class. |
| 4 | High value | Export resizes raster frames before encoding. The active Android H.264 path requests MediaCodec, and `MuxedEncoder::open` returns an error if the requested codec is unavailable. | Measure frame rendering and codec time separately. Qualify MediaCodec on representative devices and verify a software fallback for unsupported settings. `engine/src/export_engine/encoder.rs`, `hardware_encoder.rs`, `ExportCapabilitiesIntegration.kt`. | High. Potential throughput and thermal improvement. Export parity and audio timing need regression checks. |
| 5 | Feature gap | Timeline state and effect modules do not prove that transitions or stickers appear in both outputs. | Implement one two-clip dissolve through the shared renderer and test preview/export parity before exposing more transitions. `effects/transitions.rs`, `renderer/mod.rs`, editor inspector and native render tests. | Medium. Delivers one complete workflow and establishes the extension point for subsequent effects. |
| 6 | Polish | Timeline editing is gesture-heavy and only partly described through semantics. | Add labeled controls for selected-clip trim and scrub, then check a complete edit with TalkBack. `timeline_panel.dart`, `editor_toolbar.dart`. | Low. Improves precision and accessibility. |

For the first fix, writing directly and removing the file on error would still expose incomplete output and lose any file already at that path. Staging beside the destination makes publication a same-filesystem rename without copying the completed video. It uses space for both files until replacement and leaves an owned staging directory if Android kills the process. Interrupted-job cleanup remains a separate item.

## Phase 3 · Verify safe export publication

With the phone connected over ADB, run the existing native Android workflow from the repository root. It checks that canceling during finalization preserves an existing output, that a failed rename removes the staging files and that a successful export replaces the destination with a playable 720p video containing 240 distinct frames and stereo audio.

```powershell
.\scripts\test_android_audio.ps1 -TestName high_frame_rate_workflow
```

The test runner removes its temporary directory from the phone when it finishes, including after a test failure. Use `-KeepDeviceArtifacts` for an investigation that needs the actual generated media. The runner writes the text logs to `build/feature-audit`.

The ARM64 workflow passed all three tests on the Galaxy S22. It exercised the H.264 MediaCodec encoder and the software decoder path with the bundled FFmpeg build. Flutter reported 405 passing tests and two failures in `editor_workspace_test.dart`. The portrait test could not open Effects through the tested tap, and the landscape test could not find the expected Export label. These widget tests exercise the existing Flutter workspace with a mocked editor. The native run used a standalone test executable. APK packaging, in-app export and background export remain unverified for this change.

## Follow-up audit · Can creators switch?

The first audience is someone making a short social video from phone footage, stills and audio. Tested native export supports that direction. Whether anyone switches depends on completing a real edit in the installed app and choosing to repeat it. Start there before pursuing specialist photo parity.

| Workflow | Rating | Evidence and gap |
| --- | --- | --- |
| Everyday short-form editing | Adequate | `editor_provider.dart`, the timeline and native editing tests cover basic cuts, clip sequencing, speed and undo. The Galaxy S22 verified a standalone 720p export with distinct frames and stereo audio. The entire installed-app workflow still needs field evidence. |
| Mobile tool discovery | Weak | `editor_screen.dart` puts common portrait actions in a horizontal scroller and exposes two identical magic-wand icons. `editor_toolbar.dart` puts landscape Export behind Project actions. Two existing layout tests failed on these surfaces. |
| Caption- and template-led video | Weak | `transcription_provider.dart` can generate sample captions when the engine is unavailable. A genuine transcription result, reusable template round-trip and rendered transition parity still need end-to-end evidence. CapCut documents editable auto captions and mobile transitions and templates. [CapCut mobile workflow](https://www.capcut.com/resource/ai-video-editor-guide) |
| Standalone photo editing | Missing | Still images run through the video timeline. The normal `export_provider.dart` path calls video export. Selective photo adjustments, a RAW workflow and a direct edited-photo export have no verified integrated workflow. Lightroom Mobile documents masks, RAW import defaults and direct photo export. [Lightroom Mobile capabilities](https://helpx.adobe.com/lightroom/mobile.html) |

### Next improvement in this pass

Restore one-tap access to everyday tools in portrait and make Export a direct action in landscape. The root cause is the scrolling portrait action bar and the separate landscape export menu. Keep the whole workspace and engine plumbing, and change the controls that lead into them. Risk is low and limited to layout and navigation. Verify at narrow portrait, short landscape and desktop sizes, including large text and safe areas.

The visual direction uses the existing Inter type, charcoal `#191B1E` surface, `#30343A` dividers, `#ADB4BE` secondary labels and `#527FC4` export accent. Keep the preview as the dominant surface. Use short labels on the portrait tool row and an explicit Export action in the header. A broader workspace redesign could address panel placement and timeline density, but would change several independent workflows before the mobile navigation baseline is green.

After this pass, qualify one real Android edit from import to saved project, reopen and gallery export, then address interrupted exports and preview latency. Prove that clips, effects, text and audio match between preview and output before qualifying captions, transitions and a dedicated photo workflow. To measure switching, have creators complete the same short edit in both apps and record time, workarounds, abandoned steps and which editor they choose for their next project.


### Follow-up verification

The portrait tool row now keeps Add media, Audio, Text, Effects and Inspector visible. Tools opens the media bin or the full tool panel. Export is a direct action in landscape, with a labeled icon for very narrow windows. The mock editor test drives the Export route and the Effects panel at compact sizes. The full Flutter suite passed 408 tests, and the four opt-in workspace tests passed with the refreshed review captures. Temporary review files and generated Flutter test caches were cleared. The UI changes still need an installed-app walkthrough on Android.

### Installed Android verification

The debug-signed release test APK built through the normal Flutter release command after the missing Android build dependencies were restored from Google Maven. It updated the existing app in place over Wi-Fi ADB on a Galaxy S22 running Android 15.

The test imported two synthetic video clips and one audio file, split the first clip, opened Effects from the portrait row, added a text overlay, left the editor, and reopened the saved project. The split, audio and text track were still present. Landscape displayed the direct Export button. The editor rendered and saved a six-second H.264 MP4 to Android MediaStore. FFprobe found 180 frames at 1280 × 720 and 30 fps with stereo AAC. FFmpeg decoded both streams to EOF, and sampled frames showed both source clips with the rendered text.

The test projects, shared test inputs, gallery copy, duplicate APK and temporary review frames were removed. The installed app and one test APK were retained. This exercised a short controlled edit. Real-world footage, sustained preview performance and interrupted export recovery still need separate tests.

### Master proposal inventory

The remote `main` was verified at `9561df74` and contains only a README. The product baseline is `codex/android-apk-build-fix` at `a0b20f14` plus the local reliability and workspace changes tested above. The former local `main` history is older application work, so use the verified development branch and retain the local changes.

| Area | Current evidence |
| --- | --- |
| Video Studio core | Device-tested for import, split, text, audio, save/reopen and a short 720p gallery export. Advanced edits, frame stepping and complex timeline performance need workflow-specific verification. |
| Composed preview and effects | Implemented and partly device-tested. The November 1 report verifies a Noir look, text and audiovisual output on a known fixture. Other effects, combinations and render parity remain individually unqualified. Transition UI and stored settings do not establish rendered boundary behavior. |
| Audio and captions | Stereo import and AAC export are device-tested. Advanced audio processing is partly verified. Automatic transcription has simulated paths in Dart and Rust, and the caption panel has no verified editor entry point. |
| Project recovery and export | Save/reopen and ordinary export are device-tested. Cancellation and failed publication passed native/device tests. Process death can leave export staging files. Foreground-service timeout and resume still need verification. |
| PhotoLab and optional AI | Standalone photo editing and image export are missing from the normal workflow. No integrated BYOK or validated SmartEdit workflow was found. |
| Store readiness | Debug-signed test APK built and installed. Release signing, policy details, complete capability verification and a broader Android device matrix are pending. |

Run the first reliability slice before expanding the catalog. Give export staging a process-specific name and recover abandoned outputs from the Android app's own exports directory. Test that old staged outputs and empty stages are removed while active stages, final media and unknown contents are preserved. Retain source media and project records. A durable interrupted-job status and service timeout recovery remain follow-up work.


### Interrupted export staging milestone

The native encoder now adds the creating process ID to each staging directory. Android startup scans the app's default export folder asynchronously and removes old stages that are empty or contain only a recognized partial output. Stages owned by the current process, finished files, older untagged stages and directories with unexpected contents are preserved. The scan does not traverse links or recurse through directory contents.

Flutter passed 411 tests. All three focused recovery tests passed again, and the new Dart files analyzed cleanly. The Galaxy S22 passed all three native tests over Wi-Fi, including the process-specific stage name, cancellation, failed publication and 720p/120 fps export with stereo audio. The device runner removed its temporary test directory. The installed app was left at the previously tested build. Force-stop and cold-relaunch verification of the complete app, user-visible interrupted-job status and resume are still pending.

### Installed interrupted export and retry

On the Galaxy S22, an 18-second synthetic H.264/AAC clip was imported and exported at 720p and 30 fps. Android force-stopped the app at 81 of 540 frames. Relaunch used a new process, logged removal of one abandoned staging directory, and showed the interrupted-export action on the owning project. That action reopened the saved project, restored the selected resolution, frame rate, codec and container, and waited for confirmation before restarting the encode.

The retry published an 18.018-second MP4 to the gallery. FFprobe reported 540 frames at 1280 × 720 and 30 fps, plus stereo AAC. Both streams decoded to EOF. The interrupted-export notice cleared after completion. The project card temporarily showed 0:00 on the cold launch and displayed 0:18 after reopening and retrying. The saved timeline and rendered output retained all 18 seconds.

The standard debug-signed release test APK is installed on the S22. All 418 Flutter tests passed, and scoped analysis reported style information without errors or warnings. Synthetic media, the QA project, gallery output, duplicate APK, and generated test caches were removed. The cold-relaunch workflow retries encoding from the start. Android foreground-service timeout handling, sustained playback and export throughput, and transition render parity remain separate release checks.

### Mobile timeline and transition milestones

The engine now returns the two clip IDs produced by a split. On a single track the old API could commit a split, search both results at the boundary, and return an error. The clip duration returned from the same native save operation now updates the recent-project card. The mobile toolbar offers Split, Trim start, Trim end, Duplicate, Delete, and Ripple delete. Selected clips have inward drag handles. Ruler scrubbing, frame stepping, track controls, and zoom-to-fit use the same timeline as export.

Fade and Dissolve render through the shared compositor. The effect is centered on a cut between touching clips on one video track and preserves timeline length. Outside a clip's source interval the blend holds its edge frame. Audio retains its original cut. Windows passed 21 split, trim and composition tests. The Galaxy S22 passed seven native integration tests, including decoding a blended midpoint from an exported H.264 video. The Android test runner removed its temporary media and binary directory.

The first redesigned debug-signed APK was installed and its on-device APK hash matched the host after updating in place. SHA-256 `505DFA536512BDBD667D4EA46AE4F5EDD4DB5A52E507C49606496A259A3B1139`.

### Mobile tool placement

The mobile tools, inspector, and transition controls now use a dock that leaves the viewer, track area, and contextual toolbar available. In portrait the dock uses its own vertical space. In landscape it sits beside the timeline. Tool placement draws on the persistent clip action strip in the VN tutorial and the image-first crop controls in the gallery concept. [VN timeline on Pinterest](https://in.pinterest.com/pin/vn-video-editor-vn-se-video-editing-kaise-kare-new-tricksneweditingvideovnviral--44543483812469601/) · [Photo crop concept on Pinterest](https://www.pinterest.com/pin/photo-gallery-app--530580399859045299/)

### PhotoLab first workflow

PhotoLab stores a separate copy of the user's original and saves a versioned edit recipe. Crop, quarter-turn rotation, flipping, exposure, contrast, saturation, and warmth are nondestructive. The preview and full-resolution JPEG or PNG export use the same native recipe. RGB adjustments are calculated once in linear light and output is encoded to 8-bit SDR. Current outputs strip source metadata, and JPEG flattens transparency against white. Import is limited to the offered raster formats and 24 megapixels. Standalone project recovery, masks, retouching, RAW, HDR, batch edits, and full color management have separate acceptance work.

Windows and the Galaxy S22 passed native tests for original-byte preservation, crop and rotation identity, alpha preservation, JPEG/PNG preview parity, and invalid recipe handling. The phone Gallery path is tested separately from these native render assertions.

### Photo suggestions and optional provider

PhotoLab can propose four typed color adjustments from local text shortcuts. The candidate uses the native preview renderer and stays separate from the saved recipe until Apply. Applying a proposal creates one undo step. Android backup rules exclude the secure credential preferences from cloud backup and device transfer. PhotoLab sends only the user's typed request and the four current adjustment values when they explicitly select OpenAI. A validated structured output changes only those same controls. Provider responses cannot supply a path, upload directive, export action, or arbitrary command. [OpenAI structured output contract](https://developers.openai.com/api/docs/guides/structured-outputs) · [Android backup controls](https://developer.android.com/identity/data/autobackup)

Flutter tests cover the local suggestion and approval flow and the OpenAI request contract with a mock transport. Live provider validation requires an OpenAI API key and an enabled model supplied through the app's settings. Video editing plans and additional providers remain separate milestones.

### Native mobile command verification

The packaged ARM64 engine originally rejected the Flutter `edit_clip` method. The dispatcher now invokes native trim, duplicate, ripple delete and ripple trim end commands, and forwards saved-look recipes to the existing atomic effect-stack command. The new ripple trim shortens the selected clip and moves subsequent clips on the same track by the removed duration. Locked followers and overlaps fail before a timeline change. Each edit has a native undo record.

Twenty-five focused Windows native tests passed. The Galaxy S22 executed the same JSON calls against the ARM64 library extracted from the exact APK. Trim and ripple moved and shortened the test clips, the saved look rendered, the timeline reopened with its correct duration, and PhotoLab produced a PNG at the requested crop size. APK verification checked both ABIs, 26 native libraries, ELF and ZIP 16 KB alignment, and the debug signature. The in-place update on the S22 matched SHA-256 `D1718E55D3B5A7D67F1E37F04824B709DEA9DDA520192F714997AA34F10A6006`. The test driver removed its temporary images and projects. The on-screen Android walkthrough and Android Gallery publication remain verification items.

### Source slip and photo-project cleanup

Source slip opens in the mobile dock so the viewer and track area stay available. It accepts an exact source time in milliseconds and validates the entire source window against the imported media duration in Rust. The clip stays at the same time and duration on the timeline, with its animation and effects intact. The initial implementation covers constant-speed clips on video and audio tracks.

The S22 decoded the numbered 120 fps fixture at the same timeline timestamp before and after a slip. The visible source frame changed from 0 to 90, undo restored frame 0, redo restored frame 90, and an out-of-bounds edit left frame 90 visible. Timeline duration stayed at 700 ms. The test harness discarded its temporary device folder.

PhotoLab now has a confirmed per-project delete action. The repository test verifies that deletion removes the draft and its app-owned source copy while retaining the original import bytes. Two synthetic files prepared for the on-screen walkthrough were removed after the phone remained in another app.

The latest debug-signed S22 build includes source slip and PhotoLab project deletion. The installed APK matches SHA-256 `A411CBEEB4ECC06E79FE8E39E989FDFEC43C9624B851BBB2EB0BA6127D19182A`. All 432 Flutter tests passed. The APK verifier confirmed both ABIs, all 26 native libraries, 16 KB alignment and the test signature. The duplicate build output and temporary ARM backup were removed.

### Directional wipe transitions

The transition library now offers four directional wipes at adjoining clip boundaries. The shared compositor reveals the incoming clip from the named edge and applies each clip's opacity to its visible region. The cut keeps its timeline position and duration. The transition is adjustable from the dock while the preview, timeline, and split action remain available.

Seven Windows composition tests and all nine S22 composition tests passed, including all four directions and save/reopen. The S22 exported a two-second, 60-frame H.264 MP4 at 640 × 360 and 30 fps. Decoding it verified outgoing red before the cut, distinct blue and red regions in the cut frame, and incoming blue after the cut. The Android runner removed its temporary input, encode, and test files. All 434 Flutter tests passed, including applying a wipe at 360 × 640 and 640 × 360 with the editor tools still available.

The in-place S22 update matched the verified debug-signed APK SHA-256 `92FD708DEDE8E355757F6A4AA50422571880EE23ADDF881F8D90B277FFFFEEB8`. The verifier checked both ABIs and 16 KB alignment for all 26 native libraries. The duplicate APK and temporary ARM64 library backup were removed after verification. The on-screen walkthrough remains pending.

### Horizontal slides

Slide Left and Slide Right translate the outgoing and incoming clips across the canvas through the shared preview and export compositor. The timeline and audio cut stay in place. Striped source plates distinguish a true slide from a wipe and verify both endpoints, undo, redo, and save/reopen. The Galaxy S22 exported a 60-frame H.264 slide, and the decoded cut frame contained both translated source stripes.

### Transition easing

The transition dock exposes Default, Linear, Ease in, Ease out, and Ease in and out. Users can apply a curve while adding or updating a transition. The recipe persists with the cut. Projects saved before easing retain the previous built-in curve. Ten Windows composition tests and 13 Galaxy S22 composition tests passed. The Windows JSON bridge test checked that an invalid easing value leaves the saved transition intact, and the portrait and landscape Flutter tests exercised the motion control for saved and new transitions.

### PhotoLab color presets

PhotoLab offers Warm light, Cool shade, Vivid, Black & white, and Reset color. Each choice replaces the four color adjustments in one undoable edit and preserves crop and orientation. The current recipe still drives preview, project save, and export. All 434 Flutter tests passed, including portrait and landscape checks that the monochrome preset reaches preview and PNG export, retains the crop, and restores the prior adjustments in one undo step.

Slides, easing, and PhotoLab presets shipped together in the debug-signed test APK installed in place on the S22. The phone reported the same SHA-256 as the verified package, `468529259CBD0D8A2669D6FE514A4C9311B9B8B39CE9BDCA50ABD4341E310686`. Both ABIs and all 26 packaged native libraries passed 16 KB alignment verification. The Android test directory, identical duplicate APK, and temporary native library backup were removed after verification. The on-screen walkthrough remains pending.

### PhotoLab selective exposure

PhotoLab supports one optional radial or linear exposure mask per photo, with opacity and shape controls. Users can tap the preview to position the mask or use the precise position sliders. Masks are stored in original-image coordinates, so their placement follows the photo through crop, rotation, and flipping. Existing recipes open with no mask. Preview and export use the same renderer.

Five Windows native photo tests passed, including comparing reduced and full-resolution radial renders after crop, rotation and flipping, checking linear-gradient pixels and rejecting invalid opacity. Eleven PhotoLab Flutter tests passed, including mask placement, undo, recipe persistence, and using the same mask for PNG export. The S22 is still running the preceding presets and transitions build.

### Stacked masks and portable PhotoLab presets

The current PhotoLab recipe supports up to eight radial or linear masks. Each selected mask can move or change independently and can be removed or restored through undo. Overlapping masks add their exposure adjustments before color processing. Older single-mask recipes load as a one-mask stack. Six Windows and six S22 native photo tests passed, including independent bright and dark regions, cancellation in overlap, full-resolution export, and the eight-mask limit.

Users can name and save their current colors, reuse a saved preset, and move it between installs by copying and importing its versioned recipe. Each preset carries exposure, contrast, saturation, and warmth. Applying a saved preset preserves the receiving photo's crop, orientation and masks. All 437 Flutter tests passed, including project reopen, editing and exporting two masks, saving through the photo editor, and rejecting unsupported imported preset data.

The S22 installed the verified debug-signed test build in place. Its APK SHA-256 matches `4EBF7F9C795D7512BF7B1B46696832434D55D760090E56ACBAFD18CE23A0D01C`. Both Android ABIs and the 16 KB alignment of all 26 native libraries verified. The ARM64 engine extracted from this exact APK rendered both the current stack and legacy single-mask payloads through the packaged JSON dispatch on the S22. The corresponding PNG samples matched the expected brightened, neutral, and darkened regions. The test harness removed its temporary files and approximately 123 MB of identical local build artifacts were removed. The on-screen walkthrough remains pending.

### Video SmartEdit review

SmartEdit parses one local split, trim-start, or trim-end request for a selected unlocked video or audio clip. A reviewed plan fixes the clip and timeline time. Viewing its edit point seeks without editing. Approval calls the same native split or trim action as manual editing and retains its undo history. Selection, lock, clip timing, or render revision changes invalidate a stale proposal. The dock keeps the viewer and timeline accessible at phone and desktop sizes.

All 443 Flutter tests passed at the offline checkpoint. The tests cover local time parsing, compound-request rejection, stale plans, the approved native command arguments, and review from the normal editor entry points.

### Optional OpenAI planning for video SmartEdit

Video SmartEdit and PhotoLab use the same locally stored, optional OpenAI connection. Video requests require explicit consent before sending the written prompt, the selected clip's timeline bounds, and the playhead time. The response must contain one allowed operation and a valid millisecond timestamp. The app binds the result to the reviewed clip locally and requires Apply before issuing the native command. The existing offline workflow remains available. [OpenAI Structured Outputs](https://developers.openai.com/api/docs/guides/structured-outputs)

All 447 Flutter tests passed. Mock transport tests checked the fixed endpoint, limited payload, disabled redirects, missing and changed credentials, invalid model commands, and out-of-bounds times. The editor widget test checked consent, cancellation, and discarding a result when the timeline changes in flight. A live OpenAI request, multi-command transactions, and the on-screen Android walkthrough remain open.

The S22 was updated in place with the combined offline and OpenAI SmartEdit test build. Its installed SHA-256 matches `C20742619780BD1BD00D682662FF9B9527344D477446AB0CA4F889DC2557704B`. The APK's two ABIs and all 26 native libraries passed 16 KB alignment verification. The tracked ARM64 library was restored after packaging, and the identical duplicate APK and temporary build backup were removed.

### SmartEdit cut batches

Offline SmartEdit accepts requests such as `split at 3s and 8s`. Optional OpenAI planning supports the same batch shape. SmartEdit reviews up to eight distinct points on one clip, lets the user view each point, and sends one native command on approval. The engine rechecks the clip identity and timing, computes each segment's source boundaries from the original clip, and publishes the resulting track only after all cuts and linked transitions validate. One Undo restores the original track state and Redo restores the same segment IDs.

All 449 Flutter tests and 23 Windows native clip and dispatch tests passed. The new coverage verifies stale-clip rejection, unchanged state when a later cut is invalid, fractional-speed source offsets, adjoining transition links, and undo/redo. This checkpoint covers same-clip cut batches. Mixed operations and a packaged Android check remain separate acceptance items.

### SmartEdit retained ranges

Offline SmartEdit accepts requests such as `keep from 2s to 9s and split at 4s and 7s`. Optional OpenAI planning uses the same bounded range-and-cuts schema. The review shows the retained interval, removed duration, and resulting clip count. The native command constructs the segments from the original source offsets and publishes the track once. A range-only edit keeps the clip ID. Removed clip edges detach their linked transitions. A locked neighbor can retain an untouched transition, and edits that would change its transition fail before publication.

All 451 Flutter tests passed. The 23 focused Windows native clip and dispatch tests and the locked-neighbor regression passed. A wider timeline-unit run produced 98 passes and three failures in roll-trim validation, speed-curve classification, and the track overlap fixture. Those checks remain open in the release audit.

The S22 installed the combined cut-batch and retained-range test build in place. Its installed SHA-256 matches `2F4C50E3BCF5AFB4309417FDE1330F8AD4E093A0131CF0208E79477D9D133A6F`. The exact APK's ARM64 engine rejected an invalid cut without mutation, kept the three expected segments of a valid range, and preserved the neighboring clip. Undo, Redo, and saving and reopening reproduced the expected timeline states. Both ABIs and all 26 packaged native libraries passed alignment verification. Device scratch files, the duplicate APK, and the temporary native library backup were removed. The on-screen walkthrough remains pending.

### Roll cut and timeline reliability

The editor's clip menu can roll the next cut to the playhead. The two clips must touch on a single unlocked video or audio track. The native operation adjusts both sides in one undoable command and checks the available source handles at each clip's constant speed. It preserves both clip IDs, the total duration, and the positions of other clips. Insufficient source footage leaves the timeline unchanged and surfaces an error in the editor.

The three previously failing timeline checks now pass. Roll validation uses the same direction for the outgoing source end and incoming source start. A single changing-speed segment is classified as variable, and the overlap fixture now moves one clip into a different clip's interval. All 101 native timeline unit tests, the focused native clip and dispatch tests, and all 453 Flutter tests passed. This change has not yet been packaged for the S22.

### Slide clip

Select the middle of three adjoining clips, position the playhead, and choose **Slide clip start to playhead** from the clip tools. The selected clip keeps its duration and source trim. Its two neighbors absorb the change while the outer endpoints and total timeline duration stay fixed. The command checks locks, available source footage, and the neighbors' playback speed before changing the track.

The Windows checks passed 101 native timeline unit tests, 19 native clip and dispatch tests, and all 455 Flutter tests. They exercised rejected edits without a timeline change, source offsets, Undo and Redo, and command access from the mobile workspace.

Roll and Slide shipped together in the debug-signed test APK installed in place on the Galaxy S22. The installed SHA-256 matched `FAED17BA3BC10902FAB452B04BFBC1484075429972F88B009A658F57BD012B3D`. Both ABIs and all 26 packaged native libraries passed the 16 KB alignment checks. The exact APK's ARM64 engine preserved the sequence length, rejected a slide with insufficient source footage, changed the rendered frame at the old cut, and preserved the edit through Undo, Redo, and save/reopen. The test removed its local and Android scratch files. The identical duplicate APK and temporary native backup freed 123,463,454 bytes. The on-screen walkthrough remains pending.

### Native export frame validation

The full Windows Rust library suite ran 1,012 tests without optional features. It exposed an out-of-bounds panic when the software YUV420P converter received a frame with odd dimensions. The converter now returns an error for odd or zero dimensions and checks for byte-count overflow before indexing or allocating. Existing even-dimension cases and the invalid-dimension regression passed. The rerun passed 984 tests with 28 failures still open. This change was made after the combined clip-tools APK was built.

### Native effects and interchange triage

The motion estimator prefers the smallest displacement when several positions match equally well. Tests verify a stationary flat image, a real shift, and frames smaller than the requested analysis block. Color matching produces an identity curve for channels whose histograms already match. GPU chroma-key parameter descriptors use the same named settings and defaults as CPU processing, and GPU blur derives its default sigma from the radius. The chroma softness fixture now samples a color within the feathered boundary.

The OpenTimelineIO exporter writes frame rates as JSON numbers and retains the exact numerator and denominator in metadata. The test checks the serialized frame rate and source range of a trimmed 23.976 fps clip. Interchange with a receiving editor remains unverified.

All of these regressions passed in a serial Windows Rust library run with optional features disabled. The run passed 991 tests and had 22 failures. The brightness performance check passed in the serial run after failing in a parallel run. The native changes are pending the next Android package.

### Beat timing and preview seek

Beat analysis accepts an explicit channel count through the Dart and native bridge. Mono input keeps every sample, and multichannel input is averaged by PCM frame before analysis. Older bridge callers that omit the count retain their previous interpretation. The dispatch test verifies mono and stereo timing, compatibility for omitted counts, and rejection of incomplete channel frames. This check covers the analysis API.

The preview seek test now adds a clip through the timeline API, which updates the cached project duration. The test verifies seeking within the populated timeline and clamping before the start and past the end. The serial Windows native suite passed 994 tests and had 20 failures with optional features disabled. Android packaging and device verification are pending.

### Stereo EQ and audio cut alignment

The track EQ maintains independent filter history for each PCM channel. Centered stereo tracks preserve channel separation through the processed mix path. Source trims, buffer lengths, and mixer offsets now land on complete PCM frames, including a 6 ms cut or placement at 44.1 kHz. A stereo impulse fixture passes through trim, EQ, pan, and mixing and verifies that the other channel stays silent. The EQ passband test checks the steady-state gain of a 1 kHz tone.

The scope and Color Dodge fixtures now check full-range white and the unchanged destination for a black source. The serial Windows native suite passed 998 tests with 17 failures. This evidence covers PCM processing on Windows. Encoded Android output remains pending.

### Combined December Android package

The December test APK bundles the export dimension guard, stabilization and color-match corrections, GPU effect parameter defaults, fractional OpenTimelineIO export rates, beat channel handling, and frame-aligned stereo EQ and mixing. All 455 Flutter tests passed. The debug-signed APK SHA-256 is `F3C3B45C71D78EB1B9413BD3B8471B6D8E7981B4B884429713AD398E6A91CFD0`. The ARM64 and x86-64 builds packaged 26 native libraries, and all native libraries and APK entries passed 16 KB alignment verification. The checked-in ARM64 binary was restored and checked against its backup. Removing the byte-identical APK duplicate and the temporary native backup reclaimed 123,479,838 bytes.

A clean x86-64 Android 37.2 emulator reported a 16,384-byte runtime page size and installed the exact verified APK. Editors Pro cold-launched and remained the resumed activity, with no fatal exception or native library loading error in the captured startup diagnostics. The temporary emulator was removed. The Galaxy S22 and encoded output checks remain pending.

### PhotoLab clone retouching

In **Retouch**, tap a clean sample area, choose a radius, and tap the spot to cover. The project saves up to 12 feathered clone spots. Each spot can be removed independently, and adding or removing a spot participates in Undo. The source photo stays untouched. Existing recipes load with an empty retouch list. Rotate and flip share the **Crop** panel, and the preview remains visible while retouching.

Preview and export apply the spots in original-oriented photo coordinates before the crop and color adjustments. Native tests verify a sampled region outside the final crop, matching repaired pixels at preview and export sizes after rotation and flipping, preserved destination alpha, and unchanged source bytes. All seven Windows native PhotoLab tests and all 455 Flutter tests passed. Both portrait and landscape tests exercised source selection, placement, recipe round-trip, PNG export, and Undo. This change is pending Android packaging and device verification.

### PhotoLab batch color presets

From the project list, enter selection mode, select photos, and choose **Apply preset**. The picker offers the same built-in and saved looks as the single-photo editor. After confirmation the preset updates only its color controls in each selected project's latest saved recipe. Presets preserve the original image, crop, orientation, masks, and clone spots.

Each project saves through its own atomic metadata replacement. Saves, deletes, and batch edits serialize per project. If one photo cannot be updated, the other projects can still save. Available failures stay selected for retry, and retrying the same look skips projects that already have its colors. Repository tests verify partial failure, queued edits, unselected projects and original bytes. The widget test verifies explicit selection and confirmation. All 457 Flutter tests passed. Android packaging and device verification are pending.

### Video Studio priorities from the S22 feedback

- Make Split available on the mobile tool row before clip selection. When exactly one visible video clip spans the playhead, split it directly. With overlapping video layers, ask which clip to cut. Keep contextual trimming, Undo, and export accessible. The source change passed 19 focused Flutter tests and awaits an Android build.
- Give overlays a dedicated mobile action at the playhead. Verify multiple overlapping video, photo, and text layers with independent timing, positioning, opacity, and stacking. Save, reopen, and compare the rendered export against the preview.
- Make presets, filters, and manual color controls easy to reach while keeping the preview and timeline visible. Verify applying and editing a preset on the intended clip, recipe persistence, and the resulting pixels in the export.
- Use scripted Android checks for repeatable actions, saved project state, and encoded output. Use a live walkthrough for tool discoverability, touch targets, timeline gestures, and preview behavior.

The Galaxy S22 installed and matched the verified December APK. In Video Studio, the synthetic four-second video split at 1.69 seconds. Trimming shortened it to 2.36 seconds and Undo restored four seconds. Saving and reopening preserved both segments. The selected second segment received the Cinematic look. The Galaxy published an H.264 MP4 to Gallery. FFprobe reported 1280 × 720 at 30 fps with 120 frames, and FFmpeg decoded it to EOF. At matched source times, mean RGB difference was 1.29 for the unchanged segment and 5.39 for the preset segment. This check used a synthetic video without source audio.

The manual Brightness control was accessible by scrolling the Effects panel. Its slider did not change during the first tested swipe at the bottom edge of the dock, so manual grading persistence remains open. The source now collapses the repeated clip header while a tool dock is open and removes the duplicate adjustment label. All 459 Flutter tests passed with those changes and the new direct Split action. They await a fresh APK. Multiple independently positioned overlays remain an open live acceptance check. The synthetic project, both input clips, and the Gallery test export were removed. The app-private render was outside the accessible cleanup paths.

### Video Studio overlay placement

The phone tool row now offers **Overlay** when there is video on the timeline. **Add overlay** is also available in the selected clip menu. The picker can import several photos or videos and places each on a separate foreground track at the playhead captured when opening the picker. New layers start at 40% scale in staggered corners so the base video remains visible. Normal media import still appends to the base video track. Adding one overlay creates its clip and track in one native Undo step.

Eleven native composition tests and the mobile bridge test passed. The new fixture checked rendered pixels from two overlays and the base video at the same time, preserved the pre-existing track order, and verified Undo, Redo, and save/reopen. The 459-test Flutter suite passed for the feature code. A subsequent 14-test Flutter run also verified that the editor provider selects the returned overlay clip and refreshes the preview. Independent layout controls, Android export verification for stacked overlays, and the on-screen S22 walkthrough remain open.

### Overlay layout controls

Select an overlay clip and open **Layout** below the mobile timeline. Horizontal and vertical offsets, scale, rotation, and opacity apply on slider release, so one gesture produces one Undo step. The active overlay uses its own settings. A static property keeps a single value across the clip. An animated property changes at the playhead while leaving the other keyframes in place. Replacing a keyframe now restores the previous value on Undo and reapplies the edit on Redo.

All 461 Flutter tests, 101 native timeline tests, and 12 native composition and dispatch tests passed. Tests verified rendered opacity, preserved keyframe endpoints, layout Undo and Redo, and values after reopening the project.

### Video Studio and PhotoLab S22 package

The new test APK bundles direct Split, the roomier effects dock, overlays and their layout controls, PhotoLab clone retouching, and batch color presets. The S22 was updated in place and cold-launched. Its installed APK matched SHA-256 `0E5285802ACE2CB4F28A040FE44FFA412B78CA07866AA6DB1A91DE1EC38E39CE`. The debug signature, both ABIs, and 16 KB native-library and ZIP alignment passed verification.

The Python verifier at `scripts/verify_android_overlay_export.py` extracted the exact ARM64 engine from that APK. On the S22, two placed layers and the red base matched at the same points in the preview and the decoded 159-frame H.264 file. Opacity changes survived Undo, Redo, and save/reopen. The same engine rendered a retouched PNG and preserved its destination alpha after cropping and rotating.

In the installed app, the S22 imported a base photo and selected two more photos together through **Overlay**. Both tracks appeared. Moving one overlay changed Horizontal from −25% to 4%. Its opacity went from 100% to 52%, back to 100% on Undo, and to 52% on Redo. Both tracks and the 4% and 52% settings survived closing and reopening.

The synthetic project, three UI fixture photos, and the temporary native test directory were removed. The duplicate APK and restored native backup reclaimed 123,676,842 bytes.

### Manual grading on the S22

Using the same installed APK, moved the playhead to 1.66 seconds and split from the main mobile tool row without selecting a clip first. The second segment received a manual Brightness adjustment. The slider was accessible in the Effects dock and changed from 0.00 to 0.35. Undo restored 0.00, Redo restored 0.35, and reopening the project retained the grade and both segments.

The app exported 150 H.264 frames at 1280 × 720 and 30 fps. FFmpeg decoded the entire file. Center-pixel RGB was `[66, 91, 117]` before the cut and `[154, 179, 205]` on the graded segment. Each channel increased by 88, consistent with the adjustment. This acceptance check used a synthetic still image and one manual control. The synthetic project, source image, Gallery copy and temporary host file were removed. The 31 KB private render remains in the app’s export folder.

### Freeing space after a Gallery save

After Android confirms that the finished video is in Gallery, **Remove local copy** can delete the generated file from the app’s private exports folder. The action applies to the current app-managed result. It verifies the filename, directory and file type before deleting one file. The app retains the completed status and offers **Export Again** after removal.

All 463 Flutter tests passed. The filesystem and provider tests verified that Gallery and neighboring files survive, custom output paths remain outside the action, and removal clears the current app-private path. The widget test verified that the button appears only after a successful Gallery save. Existing renders are outside this workflow.

The debug-signed cleanup APK SHA-256 is `CF5FAFF9D9B94999BEECCD53F68518E6F24109ACB83970FAE0447C050FC1B1F9`. Both ABIs and all 26 native libraries passed 16 KB alignment checks, and the verified package used the existing native build. The checked-in ARM64 binary was restored, and the verified duplicate APK and temporary backup were removed.

The Galaxy S22 installed the verified APK and completed two synthetic Gallery saves. In the checksum run, **Remove local copy** produced the completed status with the removal confirmation. The Gallery video retained SHA-256 `4c1fb41c4e2fc507972a59bba6e1f1d60af5ee06cc29b5235c3e9886e5dc4e9c` before and after removal. FFprobe found 150 H.264 frames at 1280 × 720 and 30 fps, and FFmpeg decoded all frames without errors. Both synthetic Gallery videos, the source PNG, the disposable project and the host pull directory were removed. The isolated 16 KB emulator separately reached Gallery publication and exposed the removal action before its temporary data was cleaned up.

### Native reliability and grading regressions

The frame and thumbnail cache counts replacements once, rejects entries larger than its budget, and evicts the least recently used entry across both cache types. The frame-cache integration test now reads both the retained and evicted frames. The double-buffer regression checks that swapping immediately publishes the newly rendered frame.

PQ decoding and the Sony S-Log3, Panasonic V-Log, Canon Log 3 v1.2, and Fujifilm F-Log transfer curves now pass reference-value and round-trip tests. The filmic tone mapper bounds display output. The RGBA color limiter uses consistent full-range Rec.709 conversion, keeps luma stable when scaling saturated colors into gamut, and preserves alpha. Noise estimation handles incomplete buffers and small frames. These tests verify native calculations. Camera-footage grading, preview parity, and encoded HDR delivery require separate verification.

All 1,020 Windows Rust library tests passed serially with optional features disabled. The run includes rejection of untracked cloud projects, Unicode character limits in simulated captions, and verification of the advertised GPU descriptor names. The simulated caption checks cover formatting and timing consistency only.

Reference values and matrices came from [ITU-R BT.2100](https://www.itu.int/dms_pubrec/itu-r/rec/bt/R-REC-BT.2100-3-202502-I%21%21PDF-E.pdf#page=7), [ITU-R BT.709](https://www.itu.int/dms_pubrec/itu-r/rec/bt/r-rec-bt.709-6-201506-i%21%21pdf-e.pdf#page=6), the Colour Science implementations for [Sony](https://colour.readthedocs.io/en/v0.4.7/_modules/colour/models/rgb/transfer_functions/sony.html), [Panasonic](https://github.com/colour-science/colour/blob/v0.4.7/colour/models/rgb/transfer_functions/panasonic_v_log.py), and [Canon](https://github.com/colour-science/colour/blob/v0.4.7/colour/models/rgb/transfer_functions/canon.py), [Fujifilm's F-Log data sheet](https://dl.fujifilm-x.com/support/lut/F-Log_DataSheet_E_Ver.1.1.pdf), and [Narkowicz's filmic curve](https://knarkowicz.wordpress.com/2016/01/06/aces-filmic-tone-mapping-curve/).

The current ARM64 source also passed all five FFmpeg integration tests on the Galaxy S22 through ADB. A saved project containing a still, a title, and stereo audio reopened and rendered playable-preview and export MP4s. Native decoders read back the H.264 image and distinct AAC channels. The run used software video decoding. The Android fixture directory was verified absent, and the 8,936,624-byte host test executable was removed. This run did not install a new APK.

### Still-image audio and cached stereo ranges

Still-image clips bypass audio stream probing during timeline mixing. Explicit requests for a still image's audio return a clear error. Audio-bearing clips still use the existing decoder and mix path. Range reads, waveform analysis, and mix chunks now borrow the cached decoded buffer and copy only the needed samples. The public whole-buffer read still returns an owned buffer.

Both focused audio integration tests and all 1,020 library tests passed on Windows with optional features disabled. The focused fixture imports a still and checks that three positions in its timeline return exactly sized stereo silence.

All six FFmpeg integration tests passed on the Galaxy S22 using the current ARM64 engine. The saved still, title, and stereo project rendered and decoded both H.264/AAC outputs. The FFmpeg log had zero still-image audio probe warnings. The Android fixture directory was verified absent, and deleting the two generated host test executables reclaimed 26,573,600 bytes. The installed app remains on the previous test APK.

### Updated native reliability APK

The test APK includes the native cache, grading, noise handling, and still-image audio changes. PhotoLab preset parsing now uses explicit JSON map types. All 463 Flutter tests passed, including the portable preset cases. The analyzer reports zero errors and zero warnings, with 712 informational findings remaining.

The debug-signed APK SHA-256 is `8CFF5B83839815E44FF669883C56CFAA4F2FD2A9B9D91C6B8B759777A3DDD1A8`. Both ABIs, all 26 native libraries, and 16 KB ELF and archive alignment passed verification. The tracked ARM64 binary was restored after packaging. Removing the byte-identical APK duplicate and the temporary native backup reclaimed 123,676,842 bytes.

The exact packaged ARM64 engine ran on the S22. It preserved overlay placement and opacity through Undo, Redo, and save/reopen. Preview and the decoded 159-frame H.264 export agreed at the overlay and base sample positions. The AAC track preserved distinct tones at 48 kHz and silence before and after the clip. The PhotoLab fixture preserved destination alpha after cloning and cropping. The native log contained no still-image audio probes, and the fixture directories were removed.

The verified APK was installed in place on the S22. Its installed SHA-256, original app data directory, and original installation identity were verified. The foreground launch was deferred because the device was outside the editor.

A fresh x86-64 emulator reported a 16,384-byte page size, installed the exact APK, and cold-launched Editors Pro. The combined native export stalled on this emulator twice. The smaller 320 × 180, 10 fps retry reached H.264 and AAC encoder initialization and decoded the WAV, but did not finish within 150 seconds. Its staged MP4 contained only the header during the observed stall. This leaves x86-64 combined export unverified. Both disposable emulator directories and native test fixtures were removed.

### x86-64 MediaCodec stall isolation and recovery

The failure reproduced outside Editors Pro on the 16 KB emulator. The exact packaged FFmpeg library stopped submitting video at the fifth frame at two frame rates, with both aligned and unaligned heights and both YUV420P and NV12 input. A direct Android NDK probe then confirmed the platform encoder accepted four inputs and emitted no packets. That test bypassed FFmpeg, timeline rendering, and audio.

The FFmpeg source patch returns a timeout after five seconds without codec progress. It also detects rejected input buffers and bounds the initial codec-config frame probe. An isolated x86-64 library relinked from cached objects returned the timeout on both tested sizes. The Rust muxer now propagates send, receive, and flush errors and refuses to publish a video with zero encoded frames. The Android x86-64 FFmpeg-enabled check passed, as did all 1,020 Windows Rust library tests. Both native probes used temporary directories, and the isolated emulator and fixture data were removed.

The pinned build and CI cache include the patch digest. A reproducible rebuild of both packaged FFmpeg ABIs was started. A playable export from the affected emulator and installation of the timeout fix in a fresh APK remain open.

### Voiceover ducking

Both inspector entry points read the saved native settings and persist changes with the current project. The audio mixer lowers other audible tracks during voiceover and recovers smoothly across export chunks. The native host check verified the actual sample amplitudes, mute, chunk continuity, and save/reopen. All 1,020 Windows library tests, three focused audio integrations, and 464 Flutter tests passed.

The focused ARM64 FFmpeg test encoded a real H.264/AAC file on the S22. Decoded music amplitude was 0.4280 before the voice, 0.1118 while it was active, and 0.4269 afterward. The separate voice tone stayed audible. The S22 test directory was verified absent and the temporary host test binary was removed. The installed APK predates this control, so an on-screen Android check remains open.

### Replace a clip source

The mobile clip menu and inspector offer Replace source for compatible photo, video, and audio clips. The picker accepts another asset from the project or imports one through Android without appending a new timeline clip. A successful edit keeps the same clip ID, duration, effects, transforms, keyframes, and transitions. Replacing timed media with timed media keeps the source in-point when the new file has enough footage. Still images use the existing timeline duration. Timed replacement rejects variable speed curves until source-time integration is implemented.

Thirteen native composition tests and the mobile native dispatch suite passed. The replacement fixture verified rendered color, source timing, Undo, Redo, and save/reopen. Missing, short, and locked replacements leave the clip unchanged. All ten focused Flutter mobile and inspector tests passed. The exact-APK verifier has a replacement scenario for the next Android package. On-device verification of the new picker is pending.

The full Flutter suite passed all 464 tests on the clip-replacement source. Dart analysis reported zero errors and warnings. The two generated Windows test binaries were removed, reclaiming 44,578,816 bytes. The FFmpeg build completed the NDK download and started compiling the patched libraries in the existing container. The installed S22 APK still predates this change.

### Clip volume and mute

Select an audio or video clip and open Clip audio in Inspector. Set its volume from 0% to 200% or mute its audio independently of the track and picture. Releasing the volume slider commits one native edit. Clip audio is mixed with the track gain, participates in Undo and Redo, and persists in the EPP project. Existing files with no clip audio fields load unmuted at unity gain. Muting an audio clip does not mute sibling clips or trigger ducking from its samples.

All 465 Flutter tests passed, and analysis reported zero errors and warnings. The focused Windows native test verified stereo samples, a neighboring clip, Undo, Redo, and save/reopen. It and the three other audio integration tests passed. The full Windows library run passed 1,018 tests and missed the time limits in two CPU brightness benchmarks while the native Android rebuild was active. An isolated benchmark rerun remains open.

The patched ARM64 FFmpeg libraries built successfully with the current patch stamp. The x86-64 rebuild is still running. The expanded S22 AAC test runs through the patched ARM64 library and measures clip gain and a muted voice track. The currently installed S22 APK predates these controls.

The S22 test passed with the patched ARM64 libraries. It rendered and decoded two H.264/AAC files. The standard ducking fixture retained amplitude recovery, and the clip-controls fixture measured 0.517 of the original music amplitude at half gain. A muted voice clip measured 0.00000 and left the background music unducked. Cleanup was verified on the device. Removing the two generated PC test executables reclaimed 28,481,280 bytes. The S22 app installation remained unchanged during this native test.

The pinned FFmpeg build completed for both Android ABIs, and both stamps matched the expected patch SHA-256. The isolated brightness benchmark rerun passed both thresholds. Android packaging for source replacement, clip audio, and the MediaCodec timeout guard started after those checks. The current build log is `build/feature-audit/clip-edit-audio-patched-apk-build.log`. The exact-package verifier can check both changes with `--check-replacement --check-clip-audio`.

### Patched package and live Android verification

The exact debug-signed APK SHA-256 was `7F1824AFF285A268D89ECCB09E4F80A843F01C693D47B49D7ECD32233323E609`. Signature verification and 16 KB ELF and ZIP alignment passed for 26 native libraries across ARM64 and x86-64. Android packaging restored the tracked ARM64 library and removed the temporary backup and byte-identical duplicate APK, reclaiming 123,726,030 bytes from those two files.

The Galaxy S22 passed the packaged source-replacement, two-overlay, and clip-audio fixture. Replacement survived Undo, Redo, save, reopen, and the decoded 159-frame H.264 export at the original timing. PCM decoded from the AAC track confirmed distinct stereo tones, half gain, mute, and silence outside audible clips. The package was installed in place after the test. Its digest, data directory, and first-install time matched the expected values afterward. The installed Flutter clip controls still need a foreground walkthrough.

The exact APK cold-launched in a fresh 16 KB x86-64 emulator. The packaged native export returned the encoder timeout in 9.6 seconds, removed the staging file, left no final MP4, and continued to render the edited preview. The packaged PhotoLab clone fixture passed on both ABIs and retained target alpha. Both fixture directories and the disposable emulator were removed. The failed x86-64 encoder still needs a playable export path. Android service teardown and retry through the export UI remain open.

Reproduction commands and active gates are in the [completion handoff](superpowers/plans/2026-12-02-editors-pro-completion-handoff.md). See `build/feature-audit/clip-edit-audio-s22-apk.log` and `build/feature-audit/clip-edit-audio-x86-16kb-apk.log`.
