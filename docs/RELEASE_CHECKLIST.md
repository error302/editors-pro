# Editors Pro — Release Checklist

**Last updated** 6 December 2026
**Status** Template. Do not mark a release ready without current evidence for
every applicable item.

Record each release in a dated copy with artifact hashes and device results.

## 0. Freeze and record

- [ ] Confirm branch and commit: `git status --short --branch`, `git log -1`.
- [ ] Confirm no unreviewed working-tree changes remain.
- [ ] Update [PROGRESS.md](PROGRESS.md), [FEATURE_MATRIX.md](FEATURE_MATRIX.md),
      and [KNOWN_ISSUES.md](KNOWN_ISSUES.md) from fresh evidence.
- [ ] Name the target version/build number in `pubspec.yaml` and Android
      `versionCode`/`versionName`.
- [ ] Confirm the app ID is `com.editorspro.editors_pro`.
- [ ] Before enabling commerce, pass the Play internal-track purchase, restoration, expiry, refund, revocation, and optional test-ad checks in [MONETIZATION.md](MONETIZATION.md).
- [ ] Before distributing model packs, verify artefact hashes, model and runtime redistribution rights, offline operation, and device cancellation and thermal behavior.

## 1. Host quality gates

```powershell
flutter pub get
flutter analyze --no-fatal-infos
flutter test --no-pub
cargo test --manifest-path engine/Cargo.toml --offline --no-default-features --lib -- --test-threads=1
cargo test --manifest-path engine/Cargo.toml --offline --no-default-features --test audio_channel_test
```

Current verified baseline (6 Dec 2026): 0 analyzer errors/warnings, 471 Flutter
tests, 1025 Rust library tests. Re-run; do not copy these numbers forward.

- [ ] 0 errors, 0 warnings (infos recorded, not ignored silently).
- [ ] All tests pass; failures triaged with issue IDs.
- [ ] New/changed bridge methods exist in all three layers:
      Rust implementation, FFI dispatch, Dart wrapper.
- [ ] No simulated surface is newly advertised as complete.

## 2. Native and licensing gates

- [ ] Both FFmpeg ABI builds are current and stamps match
      `scripts/ffmpeg-mediacodec-stall-timeout.patch`:
      `engine/ffmpeg-android-lgpl/lib/arm64/mediacodec-patch.sha256`,
      `engine/ffmpeg-android-lgpl/lib/amd64/mediacodec-patch.sha256`.
- [ ] LGPL profile unchanged; corresponding source, build script, patch, and
      notices included in release materials.
- [ ] Third-party license inventory reviewed.
- [ ] No GPL-only components introduced.
- [ ] Native libraries fresh relative to Rust source (Gradle freshness guard
      passes; do not bypass it).

## 3. Build and verify the APK

```powershell
./scripts/build_android_release.ps1
./scripts/verify_android_apk.ps1 -ApkPath build/app/outputs/flutter-apk/app-release.apk -AndroidSdkRoot $env:ANDROID_HOME
Get-FileHash build/app/outputs/flutter-apk/app-release.apk -Algorithm SHA256
```

- [ ] Build succeeds for ARM64 and x86-64.
- [ ] Signature verifies.
- [ ] 16 KB ELF and ZIP alignment passes for all packaged libraries.
- [ ] ABI inventory matches expectation (no stale/extra `.so`).
- [ ] Record SHA-256.

## 4. Device matrix

For each device/emulator record model, OS, ABI, page size, build hash, and
outcome.

- [ ] Physical ARM64 device (e.g. Galaxy S22, Android 15): cold launch, import,
      edit, playback, save/reopen, export, Gallery, share handoff.
- [ ] 16 KB x86-64 emulator: cold launch and preview; export either playable or
      documented as unsupported with a clear user error and no partial file.
- [ ] At least one older supported API (≥24) or a documented minimum-version
      decision.
- [ ] Low storage, denied permission, missing media, process death, cancel, and
      retry.
- [ ] Audio meters during playback/pause/mute/solo and a clipping fixture.
- [ ] Voiceover ducking through the live inspector; decode export and compare
      amplitudes.
- [ ] Replace source and clip gain/mute through the installed UI.
- [ ] PhotoLab: import, edit, selective mask/clone, batch preset, export,
      Gallery, original unchanged.

## 5. Store and policy

- [ ] Owner-signed AAB produced with the owner-controlled key; signing identity
      verified.
- [ ] Version code increments and upgrade installs over the prior build.
- [ ] Privacy policy URL supplied by the owner and matches actual data flows.
- [ ] Data safety form matches: local media, BYOK credentials, optional OpenAI
      requests, no analytics unless added.
- [ ] Content rating completed.
- [ ] Store listing, screenshots, and feature claims match
      [FEATURE_MATRIX.md](FEATURE_MATRIX.md); no simulated feature described as
      working.
- [ ] Permissions minimized and justified.
- [ ] Backup rules exclude secure credentials.
- [ ] Support contact and data-deletion path supplied by the owner.
- [ ] Beta track, rollout percentage, and rollback plan documented.

## 6. Owner approvals (required)

- [ ] Distribution/publishing approval.
- [ ] Any paid service or API cost approval.
- [ ] Public posts, testimonials, or user contact approval.
- [ ] Signing-key access and store-account access.
- [ ] Final privacy/support/listing text.

## 7. Post-release

- [ ] Crash/ANR monitoring (with consent) and triage owner.
- [ ] Staged rollout checkpoints (e.g. 5 % → 20 % → 100 %) with go/no-go.
- [ ] Rollback drill and previous-artifact availability.
- [ ] FFmpeg/Android SDK security update watch.
- [ ] Performance and accessibility regression checks per release.

## Release evidence template

```
Version/build:
Commit:
APK/AAB SHA-256:
Signing identity verified:
Host gates: analyze __, flutter __, rust __
FFmpeg stamps:
Devices:
  - model / OS / ABI / page size / hash:
    flows:
    decoded export:
    failures:
Known issues accepted:
Owner approvals:
Decision: go / no-go
```
