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
