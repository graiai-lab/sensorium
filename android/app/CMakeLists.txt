cmake_minimum_required(VERSION 3.22.1)
project(lens_ort C)

# liblens_ort.so is compiled with a versioned undefined reference to
# OrtGetApiBase@VERS_<ort-minor> that is bound at link time to whichever
# libonnxruntime.so we link against. At runtime Android's dynamic linker
# requires the version tag on the exported symbol to match exactly, so this
# module MUST link against the same libonnxruntime.so that ships in the APK
# (sherpa-onnx's, from pub.dev). If sherpa-onnx's ORT version changes,
# rebuilding from this CMake is what keeps the tags aligned.
#
# Root cause of the 2026-04-17 MDM load failure (memory:
# lens_ort_symbol_version_coupling.md) was that the hand-built .so referenced
# VERS_1.17.1 while the vendored sherpa v1.12.38 exports VERS_1.24.3.

set(LENS_SRC_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../lens/dart/src")

# sherpa-onnx comes from pub.dev (pubspec.yaml pins the version), one package
# per ABI, each shipping its libonnxruntime.so under
# android/src/main/jniLibs/<abi>/. Find this ABI's package where `flutter pub
# get` resolved it (.dart_tool/package_config.json), so lens_ort links the
# very file the APK packs.
set(SHERPA_ABI_PACKAGE_arm64-v8a sherpa_onnx_android_arm64)
set(SHERPA_ABI_PACKAGE_armeabi-v7a sherpa_onnx_android_armeabi)
set(SHERPA_ABI_PACKAGE_x86 sherpa_onnx_android_x86)
set(SHERPA_ABI_PACKAGE_x86_64 sherpa_onnx_android_x86_64)
set(SHERPA_PACKAGE "${SHERPA_ABI_PACKAGE_${ANDROID_ABI}}")
if(NOT SHERPA_PACKAGE)
    message(FATAL_ERROR "no sherpa-onnx package for ABI ${ANDROID_ABI}")
endif()
set(PACKAGE_CONFIG "${CMAKE_CURRENT_SOURCE_DIR}/../../.dart_tool/package_config.json")
if(NOT EXISTS "${PACKAGE_CONFIG}")
    message(FATAL_ERROR "${PACKAGE_CONFIG} missing: run flutter pub get")
endif()
file(READ "${PACKAGE_CONFIG}" PACKAGE_CONFIG_JSON)
string(JSON PACKAGE_COUNT LENGTH "${PACKAGE_CONFIG_JSON}" packages)
math(EXPR PACKAGE_LAST "${PACKAGE_COUNT} - 1")
set(SHERPA_ROOT "")
foreach(i RANGE ${PACKAGE_LAST})
    string(JSON NAME GET "${PACKAGE_CONFIG_JSON}" packages ${i} name)
    if(NAME STREQUAL SHERPA_PACKAGE)
        string(JSON SHERPA_ROOT GET "${PACKAGE_CONFIG_JSON}" packages ${i} rootUri)
    endif()
endforeach()
if(NOT SHERPA_ROOT MATCHES "^file://")
    message(FATAL_ERROR "${SHERPA_PACKAGE} not resolved to a pub-cache path "
                        "in ${PACKAGE_CONFIG} (got '${SHERPA_ROOT}')")
endif()
string(REGEX REPLACE "^file://" "" SHERPA_ROOT "${SHERPA_ROOT}")
set(ORT_LIB "${SHERPA_ROOT}/android/src/main/jniLibs/${ANDROID_ABI}/libonnxruntime.so")
if(NOT EXISTS "${ORT_LIB}")
    message(FATAL_ERROR "no ${ORT_LIB}")
endif()

add_library(onnxruntime SHARED IMPORTED)
set_target_properties(onnxruntime PROPERTIES IMPORTED_LOCATION "${ORT_LIB}")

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
