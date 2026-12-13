# Format coverage fixtures

Small generated fixtures for `engine/tests/format_coverage_test.rs`
(probe → decode → proxy audit). Generated 13 Dec 2026 with the
FFmpeg 8.1.2 CLI from `testsrc2` lavfi sources, 320×240 (DNxHR
640×360), ~1 s each. No camera/sample footage.

| File | Recipe (essence) |
| --- | --- |
| `baseline_h264.mp4` | libx264, BT.709 tv |
| `prores422.mov` | `prores_ks -profile:v 2 -pix_fmt yuv422p10le` |
| `dnxhr.mov` | `dnxhd -profile:v dnxhr_sq -pix_fmt yuv422p` (HQ needs a licensed-rate bitstream layout the CLI encoder rejects at this size; SQ is the same VC-3 essence family) |
| `hevc_main10.mp4` | libx265 `yuv420p10le -tag:v hvc1`, BT.709 |
| `bt2020_hevc.mp4` | libx265 `yuv420p10le -tag:v hvc1`, bt2020 primaries/trc/`bt2020nc` matrix |
| `av1.webm` | libaom-av1 `-cpu-used 8` |
| `vp9.webm` | libvpx-vp9 realtime |
| `gaming_bt601_full.mp4` | libx264, `scale=...out_color_matrix=bt601:out_range=pc`, smpte170m primaries/trc, `color_range pc` |
| `vfr.mp4` | 60 fps segment concat 12 fps segment, `-vsync vfr` |
| `rotation.mp4` | libx264 red frames; tkhd display matrix patched to 90° after encode (FFmpeg 8 CLI cannot write a displaymatrix on output) — ffprobe reports `rotation=-90` |

Regenerate by re-running the encoders above; the rotation patch is:
replace the identity tkhd matrix
`0x00010000,0,0, 0,0x00010000,0, 0,0,0x40000000` with
`0,0x00010000,0, -0x00010000,0,0, 0,0,0x40000000` (big-endian i32×9).
