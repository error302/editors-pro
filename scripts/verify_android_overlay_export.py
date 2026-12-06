"""Exercise overlays, stereo audio and PhotoLab in the native engine from an exact APK.

Requires Python with Pillow, Android NDK 28.2 (or ANDROID_NDK_HOME), ADB,
FFmpeg and FFprobe. Only temporary host and device directories are used.
"""

import argparse
import hashlib
import io
import json
import math
import os
from pathlib import Path
from queue import Empty, Queue
import re
import struct
import subprocess
import tarfile
import tempfile
import time
from threading import Thread
import wave
import zipfile

from PIL import Image, ImageDraw


DRIVER = r"""
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    void *engine = dlopen("libeditors_pro_engine.so", RTLD_NOW);
    if (!engine) { fputs(dlerror(), stderr); return 1; }
    char *(*dispatch)(const char *, const char *) = dlsym(engine, "editors_pro_dispatch");
    void (*release)(char *) = dlsym(engine, "editors_pro_free_string");
    if (!dispatch || !release) return 2;
    char line[16384];
    while (fgets(line, sizeof(line), stdin)) {
        char *payload = strchr(line, '\t');
        if (!payload) return 3;
        *payload++ = '\0';
        char *reply = dispatch(line, payload);
        if (!reply) return 4;
        printf("QA %s\n", reply);
        fflush(stdout);
        release(reply);
    }
    return ferror(stdin) != 0;
}
"""


def fixture_bundle(apk, abi, work):
    target = {"arm64-v8a": "aarch64", "x86_64": "x86_64"}[abi]
    ndk = Path(os.environ.get("ANDROID_NDK_HOME") or
               Path(os.environ["LOCALAPPDATA"]) / "Android/Sdk/ndk/28.2.13676358")
    toolchain = ndk / "toolchains/llvm/prebuilt/windows-x86_64"
    source = work / "driver.c"
    source.write_text(DRIVER, encoding="ascii")
    subprocess.run([
        toolchain / "bin/clang.exe", f"--target={target}-linux-android24",
        "--sysroot=" + str(toolchain / "sysroot"), source, "-ldl", "-o", work / "driver",
    ], check=True, timeout=60)
    libraries = ["lib" + name + ".so" for name in (
        "editors_pro_engine", "avcodec", "avdevice", "avfilter", "avformat",
        "avutil", "swresample", "swscale", "c++_shared",
    )]
    with zipfile.ZipFile(apk) as package:
        for name in libraries:
            (work / name).write_bytes(package.read(f"lib/{abi}/{name}"))
    for name, color in (("base", (230, 20, 20)), ("green", (20, 230, 20)),
                        ("blue", (20, 20, 230)), ("replacement", (190, 40, 200))):
        Image.new("RGB", (160, 90), color).save(work / f"{name}.png")
    photo = Image.new("RGBA", (120, 100), (50, 80, 160, 180))
    ImageDraw.Draw(photo).rectangle((0, 0, 39, 99), fill=(200, 20, 30, 255))
    photo.save(work / "photo.png")
    with wave.open(str(work / "stereo.wav"), "wb") as sound:
        rate = 44100
        sound.setparams((2, 2, rate, 0, "NONE", "not compressed"))
        sound.writeframes(b"".join(
            struct.pack("<hh",
                        round(12000 * math.sin(math.tau * 440 * i / rate)),
                        round(9000 * math.sin(math.tau * 880 * i / rate)))
            for i in range(rate)
        ))
    archive = work / "fixture.tar"
    with tarfile.open(archive, "w") as bundle:
        for name in ["driver", "base.png", "green.png", "blue.png", "replacement.png",
                     "photo.png", "stereo.wav", *libraries]:
            bundle.add(work / name, arcname=name, recursive=False)
    return archive


def verify_export_audio(video, gain):
    rate = 48000
    stream = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries",
        "stream=codec_name,sample_rate,channels", "-of", "json", video,
    ], timeout=30))["streams"][0]
    assert stream == {"codec_name": "aac", "sample_rate": str(rate), "channels": 2}, stream
    samples = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", video, "-map", "0:a:0", "-f", "f32le", "-",
    ], timeout=30)
    frames = list(struct.iter_unpack("<ff", samples))
    assert 5.29 * rate <= len(frames) <= 5.33 * rate, len(frames)

    for start, end in ((0.05, 0.2), (1.5, 1.75), (5.0, 5.2)):
        assert max(abs(sample) for frame in frames[round(start * rate):round(end * rate)]
                   for sample in frame) < 0.001
    sounding = frames[rate // 2:rate]

    def magnitude(channel, frequency):
        omega = math.tau * frequency / rate
        cosine = sum(frame[channel] * math.cos(omega * i) for i, frame in enumerate(sounding))
        sine = sum(frame[channel] * math.sin(omega * i) for i, frame in enumerate(sounding))
        return 2 * math.hypot(cosine, sine) / len(sounding)

    assert 0.27 * gain < magnitude(0, 440) < 0.42 * gain and magnitude(0, 880) < 0.025
    assert 0.20 * gain < magnitude(1, 880) < 0.35 * gain and magnitude(1, 440) < 0.025
    print("The AAC export kept distinct stereo tones and silence outside audible clips.")


def verify_media(dispatch, remote, adb, work, abi, check_replacement, check_clip_audio,
                 expect_encoder_stall):
    # Keep the same five-second timeline and sample positions on software emulators.
    width, height, fps = (320, 180, 10) if abi == "x86_64" else (640, 360, 30)
    dispatch("initialize")
    project = dispatch("create_project", name="Android overlay QA", settings={
        "width": width, "height": height, "fps": fps, "sample_rate": 44100,
        "background_color": "#000000", "auto_save_interval_ms": 30000,
        "proxy_enabled": False, "proxy_quality": "half",
    })
    assert (project["width"], project["height"]) == (width, height)
    track = dispatch("add_track", track_type="Video", name="Fixture base")
    base = dispatch("import_media", file_path=f"{remote}/base.png")
    base_clip = dispatch("add_clip", track_id=track["id"], asset_id=base["id"],
                         start_ms=0, duration_ms=2000)
    audio_track = dispatch("add_track", track_type="Audio", name="Fixture stereo")
    stereo = dispatch("import_media", file_path=f"{remote}/stereo.wav")
    audio_clip = dispatch("add_clip", track_id=audio_track["id"], asset_id=stereo["id"],
                          start_ms=300, duration_ms=1000)
    gain = 0.5 if check_clip_audio else 1.0
    if check_clip_audio:
        muted_clip = dispatch("add_clip", track_id=audio_track["id"], asset_id=stereo["id"],
                              start_ms=1400, duration_ms=1000)
        dispatch("set_clip_audio", clip_id=audio_clip["id"], volume=gain)
        dispatch("set_clip_audio", clip_id=muted_clip["id"], muted=True)
    layers = []
    for name in ("green", "blue"):
        asset = dispatch("import_media", file_path=f"{remote}/{name}.png")
        layers.append(dispatch("add_overlay", asset_id=asset["id"], start_ms=300))
    changed = layers[0]["id"]
    dispatch("set_overlay_layout", clip_id=changed, time_ms=700, property="opacity", value=0.5)
    dispatch("undo")
    assert dispatch("get_overlay_layout", clip_id=changed, time_ms=700)["opacity"] == 1
    dispatch("redo")
    project_file = f"{remote}/fixture.epp"
    dispatch("save_project", path=project_file)
    dispatch("load_project", path=project_file)
    assert dispatch("get_overlay_layout", clip_id=changed, time_ms=700)["opacity"] == 0.5
    timeline = dispatch("get_timeline_state")
    assert timeline["duration_ms"] == 5300
    if check_clip_audio:
        clips = {clip["id"]: clip for track in timeline["tracks"] for clip in track["clips"]}
        assert clips[audio_clip["id"]]["volume"] == gain
        assert clips[muted_clip["id"]]["muted"] is True

    def inspect_frame(frame, tolerance, replaced=False):
        base_color = (190, 40, 200) if replaced else (230, 20, 20)
        blended = (105, 135, 110) if replaced else (125, 125, 20)
        for (x, y), expected in [((.75, .75), blended), ((.25, .75), (20, 20, 230)),
                                 ((.5, .5), base_color)]:
            xy = (round(x * width), round(y * height))
            actual = frame.getpixel(xy)[:3]
            assert all(abs(a - b) <= tolerance for a, b in zip(actual, expected)), (xy, actual)

    def check_preview(replaced=False):
        preview = dispatch("get_frame", time_ms=700)
        inspect_frame(Image.open(io.BytesIO(bytes(preview))), 2, replaced)

    check_preview()
    if check_replacement:
        replacement = dispatch("import_media", file_path=f"{remote}/replacement.png")
        dispatch("replace_clip_source", clip_id=base_clip["id"], asset_id=replacement["id"])
        check_preview(True)
        dispatch("undo")
        check_preview()
        dispatch("redo")
        check_preview(True)
        dispatch("save_project", path=project_file)
        dispatch("load_project", path=project_file)
        check_preview(True)
        assert dispatch("get_timeline_state")["duration_ms"] == 5300
        assert dispatch("get_overlay_layout", clip_id=changed, time_ms=700)["opacity"] == 0.5

    output = f"{remote}/overlay.mp4"
    export_settings = {
        "width": width, "height": height, "fps": fps, "bitrate_kbps": 2500,
        "codec": "h264", "format": "mp4", "audio_bitrate_kbps": 128,
        "audio_sample_rate": 48000, "audio_channels": 2, "include_audio": True,
        "two_pass": False,
    }
    if expect_encoder_stall:
        started = time.monotonic()
        try:
            dispatch("export_video", timeout=45, output_path=output, settings=export_settings)
        except RuntimeError as error:
            assert "The video encoder stopped responding." in str(error), str(error)
        else:
            raise AssertionError("The expected MediaCodec stall did not reproduce.")

        elapsed = time.monotonic() - started
        assert 3 < elapsed < 45, elapsed
        adb("shell", "test", "!", "-e", output)
        staging = adb("shell", f"find {remote} -maxdepth 1 -name '.editors-pro-export-*'").decode().strip()
        assert not staging, staging
        check_preview(check_replacement)
        print(f"MediaCodec stall returned a recoverable error after {elapsed:.1f}s.")
        print("No public video or staging files were left, and edited preview still worked.")
    else:
        result = dispatch("export_video", output_path=output, settings=export_settings)
        assert result["success"], result
        local = work / "overlay.mp4"
        adb("pull", output, str(local))
        stream = json.loads(subprocess.check_output([
            "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
            "stream=codec_name,width,height,r_frame_rate,nb_frames", "-of", "json", local,
        ], timeout=30))["streams"][0]
        expected_frames = fps * 5300 // 1000
        assert stream == {"codec_name": "h264", "width": width, "height": height,
                          "r_frame_rate": f"{fps}/1", "nb_frames": str(expected_frames)}, stream
        subprocess.run(["ffmpeg", "-v", "error", "-i", local, "-f", "null", "-"],
                       check=True, timeout=45)
        frame = subprocess.check_output([
            "ffmpeg", "-v", "error", "-ss", "0.7", "-i", local, "-frames:v", "1",
            "-f", "rawvideo", "-pix_fmt", "rgb24", "-",
        ], timeout=30)
        inspect_frame(Image.frombytes("RGB", (width, height), frame), 14, check_replacement)
        print(f"Two overlays and the base matched in preview and a decoded {expected_frames}-frame H.264 export.")
        if check_replacement:
            print("The replaced source survived undo, redo, save, reopen and export at the original timing.")
        verify_export_audio(local, gain)
        if check_clip_audio:
            print("Decoded AAC honored half-volume on one clip and silence on the muted clip.")

    output = f"{remote}/retouched.png"
    dispatch("render_photo", source=f"{remote}/photo.png", destination=output, format="png",
             recipe={
                 "crop": {"left": .5, "top": 0, "width": .5, "height": 1},
                 "quarter_turns": 1, "flip_horizontal": True, "flip_vertical": False,
                 "exposure": 0, "contrast": 0, "saturation": 0, "warmth": 0,
                 "clone_spots": [{"source_x": .25, "source_y": .5, "target_x": .75,
                                  "target_y": .5, "radius": .06}],
             })
    local_photo = work / "retouched.png"
    adb("pull", output, str(local_photo))
    with Image.open(local_photo) as photo:
        assert photo.size == (100, 60), photo.size
        assert photo.getpixel((50, 30)) == (200, 20, 30, 180)
        assert photo.getpixel((50, 45)) == (50, 80, 160, 180)
    print("Packaged PhotoLab cloned across the crop and preserved the destination alpha.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", required=True, type=Path)
    parser.add_argument("--sha256", required=True, help="SHA-256 from APK verification")
    parser.add_argument("--serial", required=True, help="Explicit ADB target")
    parser.add_argument("--check-replacement", action="store_true",
                        help="Verify the new clip-source command before exporting")
    parser.add_argument("--check-clip-audio", action="store_true",
                        help="Check per-clip volume and mute in the saved AAC export")
    parser.add_argument("--expect-encoder-stall", action="store_true",
                        help="Verify bounded failure on the x86-64 MediaCodec reproduction runtime")
    args = parser.parse_args()
    with args.apk.open("rb") as contents:
        digest = hashlib.file_digest(contents, "sha256").hexdigest()
    if digest != args.sha256.lower():
        raise RuntimeError("APK checksum differs from the verified artifact")

    def adb(*arguments):
        return subprocess.check_output(["adb", "-s", args.serial, *arguments], timeout=150)

    abi = adb("shell", "getprop", "ro.product.cpu.abi").decode().strip()
    if abi not in {"arm64-v8a", "x86_64"}:
        raise RuntimeError(f"Unsupported test ABI: {abi}")
    if args.expect_encoder_stall and abi != "x86_64":
        raise RuntimeError("The MediaCodec stall fixture requires the x86-64 reproduction runtime.")
    with tempfile.TemporaryDirectory(prefix="editors-pro-android-overlay-") as directory:
        work = Path(directory)
        archive = fixture_bundle(args.apk, abi, work)
        remote = adb("shell", "mktemp", "-d", "/data/local/tmp/editors-pro-overlay-XXXXXXXX").decode().strip()
        if not re.fullmatch(r"/data/local/tmp/editors-pro-overlay-[A-Za-z0-9]{8}", remote):
            raise RuntimeError("Unexpected device scratch directory")
        try:
            adb("push", str(archive), f"{remote}/fixture.tar")
            adb("shell", f"cd {remote} && tar -xf fixture.tar && chmod 700 driver")
            with (work / "driver.log").open("w+", encoding="utf-8") as diagnostic:
                with subprocess.Popen(
                    ["adb", "-s", args.serial, "shell", "-T",
                     f"cd {remote} && LD_LIBRARY_PATH={remote} ./driver"],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=diagnostic,
                    text=True, encoding="utf-8",
                ) as process:
                    replies = Queue()

                    def read_replies():
                        for line in process.stdout:
                            if line.startswith("QA "):
                                replies.put(line[3:])
                        replies.put(None)

                    Thread(target=read_replies, daemon=True).start()

                    def dispatch(method, *, timeout=150, **arguments):
                        process.stdin.write(method + "\t" + json.dumps(arguments) + "\n")
                        process.stdin.flush()
                        try:
                            reply = replies.get(timeout=timeout)
                        except Empty as error:
                            tail = (work / "driver.log").read_bytes()[-4000:].decode(errors="replace")
                            raise RuntimeError(f"Timed out during {method}:\n{tail}") from error
                        if reply is None:
                            diagnostic.seek(0)
                            raise RuntimeError(diagnostic.read()[-2000:])
                        envelope = json.loads(reply)
                        if not envelope["ok"]:
                            raise RuntimeError(f"{method}: {envelope}")
                        return envelope.get("data")

                    try:
                        verify_media(dispatch, remote, adb, work, abi, args.check_replacement,
                                     args.check_clip_audio, args.expect_encoder_stall)
                    finally:
                        process.stdin.close()
                        try:
                            process.wait(timeout=5)
                        except subprocess.TimeoutExpired:
                            process.kill()
                diagnostic.seek(0)
                assert "png_pipe" not in diagnostic.read(), "Still-image audio probes returned"
        finally:
            adb("shell", "rm", "-rf", "--", remote)
            adb("shell", "test", "!", "-e", remote)
    print(f"Verified APK {digest} on {abi}. Removed temporary test media.")


if __name__ == "__main__":
    main()
