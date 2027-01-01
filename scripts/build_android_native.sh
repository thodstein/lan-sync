#!/usr/bin/env bash
# Сборка нативного донорского крейта `lansync-native` под Android (3 ABI)
# и раскладка `liblansync_native.so` в android/app/src/main/jniLibs/<abi>/.
# Требуется Android NDK (ANDROID_NDK_LATEST_HOME / ANDROID_NDK_HOME /
# ANDROID_NDK_ROOT или ndk/ внутри ANDROID_SDK_ROOT/ANDROID_HOME).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

NDK="${ANDROID_NDK_LATEST_HOME:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}}"
if [ -z "$NDK" ] || [ ! -d "$NDK" ]; then
  for candidate in \
    "${ANDROID_SDK_ROOT:-}/ndk" \
    "${ANDROID_HOME:-}/ndk" \
    "/usr/local/lib/android/sdk/ndk" \
    "$HOME/Android/Sdk/ndk"; do
    if [ -d "$candidate" ]; then
      latest="$(ls -1 "$candidate" | sort -V | tail -1)"
      NDK="$candidate/$latest"
      break
    fi
  done
fi
if [ -z "$NDK" ] || [ ! -d "$NDK" ]; then
  echo "Android NDK не найден (ANDROID_NDK_LATEST_HOME/ANDROID_NDK_HOME/ANDROID_NDK_ROOT/sdk ndk)" >&2
  exit 1
fi

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) HOST_TAG="windows-x86_64"; EXE=".cmd";;
  Darwin*) HOST_TAG="darwin-x86_64"; EXE="";;
  *) HOST_TAG="linux-x86_64"; EXE="";;
esac
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/bin"
if [ ! -d "$TOOLCHAIN" ]; then
  echo "Toolchain NDK не найден: $TOOLCHAIN" >&2
  exit 1
fi

API=29
ABIS="arm64-v8a armeabi-v7a x86_64"

rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android >/dev/null 2>&1 || true

for abi in $ABIS; do
  case "$abi" in
    arm64-v8a)   triple="aarch64-linux-android";    cc="aarch64-linux-android${API}-clang";;
    armeabi-v7a) triple="armv7-linux-androideabi";  cc="armv7a-linux-androideabi${API}-clang";;
    x86_64)      triple="x86_64-linux-android";     cc="x86_64-linux-android${API}-clang";;
  esac
  upper="$(echo "$triple" | tr 'a-z-' 'A-Z_')"
  cc_upper="$(echo "$triple" | tr '-' '_')"
  echo "== lansync-native: $triple ($abi)"
  env \
    "CARGO_TARGET_${upper}_LINKER=$TOOLCHAIN/$cc$EXE" \
    "CC_${cc_upper}=$TOOLCHAIN/$cc$EXE" \
    "AR_${cc_upper}=$TOOLCHAIN/llvm-ar" \
    cargo build --release -p lansync-native --target "$triple" --manifest-path rust/Cargo.toml
  mkdir -p "android/app/src/main/jniLibs/$abi"
  cp "rust/target/$triple/release/liblansync_native.so" \
    "android/app/src/main/jniLibs/$abi/liblansync_native.so"
  echo "   staged android/app/src/main/jniLibs/$abi/liblansync_native.so"
done
