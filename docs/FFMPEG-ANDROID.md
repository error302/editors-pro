# Android FFmpeg Build and Release Notes

EDITORS-PRO builds FFmpeg from the official 7.1.5 source release for Android. The build script verifies the upstream signature, builds shared libraries for `arm64-v8a` and `x86_64`, enables JNI-backed Android MediaCodec, and explicitly disables GPL, nonfree, and LGPLv3-only components. Do not replace this build with an unreviewed FFmpeg Kit or full-GPL archive.

For a complete APK build after changing engine code, run:

```powershell
./scripts/build_android_release.ps1
```

This rebuilds missing FFmpeg libraries or ones without the current MediaCodec patch, compiles the Rust engine for both supported ABIs, copies fresh native outputs into Android `jniLibs`, and packages the APK. Android Gradle builds reject missing or stale Rust engine libraries so they cannot silently package an older editor engine.

To build only FFmpeg, use the standalone script below. Docker Desktop's Linux engine must be available.

```powershell
.\scripts\build_ffmpeg_android.ps1
```

The standalone FFmpeg script keeps generated libraries under the ignored `engine/ffmpeg-android-lgpl` directory. The release script sets `FFMPEG_DIR` to that directory and preserves existing native libraries in the local legacy backup directory when it replaces them.

The [MediaCodec timeout patch](../scripts/ffmpeg-mediacodec-stall-timeout.patch) returns an encoder error after five seconds without progress. The build records its SHA-256 for each ABI and includes the patch alongside the upstream archive in the CI source artifact.

## Licensing and distribution

- FFmpeg is distributed under LGPL 2.1 or later in this configuration. The app links to shared libraries and registers an FFmpeg notice in its Open Source Notices screen.
- Distributors must provide the exact corresponding FFmpeg source, build instructions, any local modifications, and the applicable license text with the app distribution. The official source archive and this repository's build script are the provenance record; a working public source offer/link still has to be provided for each release.
- Keep FFmpeg attribution in the app's open-source notices and mention FFmpeg in applicable EULA/terms. Do not prohibit reverse engineering of the LGPL library.
- This FFmpeg configuration does not include `libx264` or `libx265`; Android H.264, HEVC, VP9, and AV1 exports request the device's MediaCodec implementation. Encoder availability and codec patent/licensing obligations vary by device and jurisdiction and require separate release review.
- A debug-signed APK is for testing only. Play submission still requires a user-controlled upload key, complete store listing and policy declarations, and review of all codec patent, privacy, and third-party license obligations.
