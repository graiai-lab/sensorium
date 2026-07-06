cmake_minimum_required(VERSION 3.22.1)
project(lens_ort C)

# liblens_ort.so is compiled with a versioned undefined reference to
# OrtGetApiBase@VERS_<ort-minor> that is bound at link time to whichever
# libonnxruntime.so we link against. At runtime Android's dynamic linker
# requires the version tag on the exported symbol to match exactly, so this
# module MUST link against the same libonnxruntime.so that ships in the APK
# (vendored from sherpa-onnx under third_party/). If sherpa-onnx's ORT version
# changes, rebuilding from this CMake is what keeps the tags aligned.
#
# Root cause of the 2026-04-17 MDM load failure (memory:
# lens_ort_symbol_version_coupling.md) was that the hand-built .so referenced
# VERS_1.17.1 while the vendored sherpa v1.12.38 exports VERS_1.24.3.

set(LENS_SRC_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../lens/dart/src")
set(ORT_JNILIBS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../third_party/sherpa_onnx_android/android/src/main/jniLibs")

add_library(onnxruntime SHARED IMPORTED)
set_target_properties(onnxruntime PROPERTIES
    IMPORTED_LOCATION "${ORT_JNILIBS_DIR}/${ANDROID_ABI}/libonnxruntime.so")

add_library(lens_ort SHARED "${LENS_SRC_DIR}/lens_ort.c")
target_include_directories(lens_ort PRIVATE "${LENS_SRC_DIR}")
target_link_libraries(lens_ort onnxruntime)
target_compile_options(lens_ort PRIVATE -O2 -Wall)

# === sensorium_whisper_shim (sim-mode whisper.cpp fork, SPEC Stage 8) ===
# Thin C shim over the vendored whisper.cpp fork libs (third_party/
# whisper_android). Compiles against the PINNED headers vendored by
# third_party/build_whisper.sh — rerun that script after any fork change so
# header and .so stay in lockstep (whisper_full_params layout coupling).
# Guarded so non-arm64 ABIs (x86_64 emulator) build without the sim engine.
set(WHISPER_NATIVE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../third_party/whisper_native")
set(WHISPER_JNILIBS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../third_party/whisper_android/android/src/main/jniLibs")
if(EXISTS "${WHISPER_JNILIBS_DIR}/${ANDROID_ABI}/libwhisper.so")
    add_library(whisper SHARED IMPORTED)
    set_target_properties(whisper PROPERTIES
        IMPORTED_LOCATION "${WHISPER_JNILIBS_DIR}/${ANDROID_ABI}/libwhisper.so")

    add_library(sensorium_whisper_shim SHARED
        "${WHISPER_NATIVE_DIR}/src/sensorium_whisper_shim.c")
    target_include_directories(sensorium_whisper_shim PRIVATE
        "${WHISPER_NATIVE_DIR}/include")
    target_link_libraries(sensorium_whisper_shim whisper log)
    target_compile_options(sensorium_whisper_shim PRIVATE -O2 -Wall)
endif()

# === sensorium_silero_shim (sim-mode VAD probs, SPEC Stage 8) ===
# fw-exact silero v6 through the libonnxruntime.so that sherpa-onnx already
# bundles in the APK. The shim dlopen()s ORT at runtime and resolves the API
# via OrtGetApiBase (lens_ort's compatibility pattern) — NO link-time ORT
# dependency, so the symbol-version coupling above does not apply and no
# ABI guard is needed (dlopen simply fails cleanly where ORT is absent).
add_library(sensorium_silero_shim SHARED
    "${WHISPER_NATIVE_DIR}/src/sensorium_silero_shim.c")
target_include_directories(sensorium_silero_shim PRIVATE
    "${WHISPER_NATIVE_DIR}/include")
target_compile_options(sensorium_silero_shim PRIVATE -O2 -Wall)
