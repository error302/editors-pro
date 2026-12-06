#!/usr/bin/env bash
set -euo pipefail
ROOT="C:/Users/user/Desktop/EDITORS-PRO"
export ANDROID_HOME="${ANDROID_HOME:-$LOCALAPPDATA/Android/Sdk}"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/28.2.13676358}"
export FFMPEG_DIR="$ROOT/engine/ffmpeg-android-lgpl"
export LIBCLANG_PATH="$ROOT/build/native-toolchain/libclang/clang/native"
TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/windows-x86_64"
RESOURCE_DIR="$("$TOOLCHAIN/bin/clang.exe" --print-resource-dir | tr -d '\r')"
TOOLCHAIN_M="$(cygpath -m "$TOOLCHAIN")"
SYSROOT_M="$TOOLCHAIN_M/sysroot"
RESOURCE_M="$(cygpath -m "$RESOURCE_DIR")"

build_abi() {
  local abi="$1" triple="$2"
  local args="--target=${triple}-linux-android24 --sysroot=$SYSROOT_M -I$SYSROOT_M/usr/include/$triple -resource-dir=$RESOURCE_M"
  echo "=== building $abi ($triple)"
  (cd "$ROOT/engine" && env \
    "BINDGEN_EXTRA_CLANG_ARGS_$triple-linux-android=$args" \
    "BINDGEN_EXTRA_CLANG_ARGS_${triple//-/_}_linux_android=$args" \
    cargo ndk -t "$abi" --platform 24 build --release --features ffmpeg --locked)
  cp "$ROOT/engine/target/$triple-linux-android/release/libeditors_pro_engine.so" \
     "$ROOT/android/app/src/main/jniLibs/$abi/libeditors_pro_engine.so"
  echo "=== copied $abi"
}

build_abi arm64-v8a aarch64
build_abi x86_64 x86_64
echo ALL_ENGINE_BUILDS_DONE
