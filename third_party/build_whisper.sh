#!/bin/bash
# Build + vendor the whisper.cpp fork for sensorium's sim mode (Stage 8).
#
# Produces:
#   whisper_android/android/src/main/jniLibs/arm64-v8a/   4 shared libs (Android)
#   whisper_native/linux/x64/                             4 shared libs (Linux dev)
#   whisper_native/include/                               pinned whisper.h + ggml headers
#   whisper_android/VENDORED_VERSION                      fork commit + flags provenance
#
# RERUN THIS AFTER EVERY FORK CHANGE. The C shim compiles against the pinned
# headers vendored here; header/lib mismatch = silent decode-param corruption.
#
# Flags are load-bearing (validated on OnePlus 15, 2026-07-06):
#   GGML_CPU_ARM_ARCH=armv8.7-a+dotprod+i8mm+fp16  — without it RTF ~16 (no int8 SIMD)
#   GGML_OPENMP=OFF                                — libomp.so does not exist on devices
set -euo pipefail

WHISPER_SRC="${WHISPER_SRC:-$HOME/dev/graiai/whisper.cpp}"
NDK="${NDK:-$HOME/Android/Sdk/ndk/28.2.13676358}"
HERE="$(cd "$(dirname "$0")" && pwd)"
JNILIBS="$HERE/whisper_android/android/src/main/jniLibs/arm64-v8a"
LINUX_OUT="$HERE/whisper_native/linux/x64"
INCLUDE_OUT="$HERE/whisper_native/include"

BRANCH="$(git -C "$WHISPER_SRC" rev-parse --abbrev-ref HEAD)"
COMMIT="$(git -C "$WHISPER_SRC" rev-parse HEAD)"
if [ "$BRANCH" != "dtw-seek" ]; then
  echo "WARNING: fork is on branch '$BRANCH', expected 'dtw-seek'" >&2
fi
if [ -n "$(git -C "$WHISPER_SRC" status --porcelain -- src include ggml 2>/dev/null)" ]; then
  echo "WARNING: fork working tree has uncommitted src/include changes — provenance will be inexact" >&2
fi

ANDROID_FLAGS=(
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake"
  -DANDROID_ABI=arm64-v8a
  -DANDROID_PLATFORM=android-28
  -DGGML_CPU_ARM_ARCH=armv8.7-a+dotprod+i8mm+fp16
)
COMMON_FLAGS=(
  -DCMAKE_BUILD_TYPE=Release
  -DBUILD_SHARED_LIBS=ON
  -DGGML_OPENMP=OFF
  -DWHISPER_BUILD_TESTS=OFF
  -DWHISPER_BUILD_EXAMPLES=OFF
)

echo "[1/4] Android arm64 shared build (fork @ ${COMMIT:0:9})"
cmake -S "$WHISPER_SRC" -B "$WHISPER_SRC/build-android-shared" \
  "${ANDROID_FLAGS[@]}" "${COMMON_FLAGS[@]}"
cmake --build "$WHISPER_SRC/build-android-shared" -j8 --target whisper

mkdir -p "$JNILIBS"
for lib in libwhisper.so libggml.so libggml-base.so libggml-cpu.so; do
  src="$(find "$WHISPER_SRC/build-android-shared" -name "$lib" | head -1)"
  [ -n "$src" ] || { echo "FATAL: $lib not produced by Android build" >&2; exit 1; }
  cp -v "$src" "$JNILIBS/$lib"
done

echo "[2/4] Verifying Android libs (no libomp, arm64, deps present)"
READELF="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf"
if "$READELF" -d "$JNILIBS/libwhisper.so" | grep -q libomp; then
  echo "FATAL: libwhisper.so depends on libomp.so — GGML_OPENMP leaked in" >&2
  exit 1
fi
"$READELF" -d "$JNILIBS/libwhisper.so" | grep NEEDED

echo "[3/4] Linux x64 shared build (dev/desktop parity: OpenMP OFF)"
cmake -S "$WHISPER_SRC" -B "$WHISPER_SRC/build-linux-shared" "${COMMON_FLAGS[@]}"
cmake --build "$WHISPER_SRC/build-linux-shared" -j8 --target whisper

mkdir -p "$LINUX_OUT"
# vendor the real files under their SONAME names (desktop NEEDED entries are
# versioned: real file = libwhisper.so.1.9.1, SONAME = libwhisper.so.1)
for base in libwhisper libggml libggml-base libggml-cpu; do
  src="$(find "$WHISPER_SRC/build-linux-shared" -name "$base.so*" ! -type l -type f | head -1)"
  [ -n "$src" ] || { echo "FATAL: $base.so* not produced by Linux build" >&2; exit 1; }
  soname="$(readelf -d "$src" | sed -n 's/.*SONAME.*\[\(.*\)\].*/\1/p')"
  [ -n "$soname" ] || { echo "FATAL: no SONAME in $src" >&2; exit 1; }
  cp -v "$src" "$LINUX_OUT/$soname"
done

echo "[3b/4] Building Linux shims into the vendored dir (used by desktop tests)"
cp -v "$WHISPER_SRC/include/whisper.h" "$WHISPER_SRC"/ggml/include/*.h "$HERE/whisper_native/include/" >/dev/null
gcc -shared -fPIC -O2 -Wall -Werror \
  -I "$HERE/whisper_native/include" \
  "$HERE/whisper_native/src/sensorium_whisper_shim.c" \
  -o "$LINUX_OUT/libsensorium_whisper_shim.so" \
  -L "$LINUX_OUT" -l:libwhisper.so.1 \
  "-Wl,-rpath-link,$LINUX_OUT" "-Wl,-rpath,\$ORIGIN"
echo "  -> $LINUX_OUT/libsensorium_whisper_shim.so"

# Silero VAD shim: fw-exact silero v6 probs via the sherpa-bundled ONNX
# Runtime (dlopen'd at runtime — NO link-time ORT dependency, per the
# lens_ort coupling rule). Independent of the whisper fork libs.
gcc -shared -fPIC -O2 -Wall -Werror \
  -I "$HERE/whisper_native/include" \
  "$HERE/whisper_native/src/sensorium_silero_shim.c" \
  -o "$LINUX_OUT/libsensorium_silero_shim.so" \
  -ldl
echo "  -> $LINUX_OUT/libsensorium_silero_shim.so"

echo "[4/4] Pinning headers + provenance"
mkdir -p "$INCLUDE_OUT"
cp -v "$WHISPER_SRC/include/whisper.h" "$WHISPER_SRC"/ggml/include/*.h "$INCLUDE_OUT/"

cat > "$HERE/whisper_android/VENDORED_VERSION" <<EOF
repo: https://github.com/Dokotela/whisper.cpp
branch: $BRANCH
commit: $COMMIT
android flags: ANDROID_ABI=arm64-v8a ANDROID_PLATFORM=android-28 GGML_CPU_ARM_ARCH=armv8.7-a+dotprod+i8mm+fp16 GGML_OPENMP=OFF BUILD_SHARED_LIBS=ON Release
linux flags: GGML_OPENMP=OFF BUILD_SHARED_LIBS=ON Release
built: $(date -u -Iseconds)
EOF
cat "$HERE/whisper_android/VENDORED_VERSION"
echo "BUILD_WHISPER DONE"
