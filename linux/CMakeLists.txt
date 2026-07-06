# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "sensorium")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "com.example.sensorium")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# === lens_ort native library (ONNX Runtime C wrapper for NER) ===
# Build the thin C wrapper that calls libonnxruntime.so (bundled by sherpa-onnx).
enable_language(C)
add_library(lens_ort SHARED
  "${CMAKE_CURRENT_SOURCE_DIR}/../../lens/dart/src/lens_ort.c"
)
target_include_directories(lens_ort PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/../../lens/dart/src"
)
find_library(ONNXRUNTIME_LIB onnxruntime
  HINTS
    "${CMAKE_CURRENT_SOURCE_DIR}/../../sherpa-onnx/flutter/sherpa_onnx_linux/linux/x64"
    "/usr/local/lib"
    "/usr/lib"
)
if(ONNXRUNTIME_LIB)
  target_link_libraries(lens_ort PRIVATE ${ONNXRUNTIME_LIB})
else()
  target_link_libraries(lens_ort PRIVATE dl)
endif()
set_target_properties(lens_ort PROPERTIES
  INSTALL_RPATH "$ORIGIN"
  BUILD_WITH_INSTALL_RPATH TRUE
)
list(APPEND PLUGIN_BUNDLED_LIBRARIES "$<TARGET_FILE:lens_ort>")

# === sensorium_whisper_shim (sim-mode whisper.cpp fork, SPEC Stage 8) ===
# Shim over the vendored Linux builds of the whisper.cpp fork (produced by
# third_party/build_whisper.sh). The vendored libs are installed into the
# bundle lib/ dir below; the Dart loader opens them leaf-first by absolute
# path, so no RUNPATH gymnastics are needed at runtime.
set(WHISPER_NATIVE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/whisper_native")
if(EXISTS "${WHISPER_NATIVE_DIR}/linux/x64/libwhisper.so.1")
  add_library(sensorium_whisper_shim SHARED
    "${WHISPER_NATIVE_DIR}/src/sensorium_whisper_shim.c"
  )
  target_include_directories(sensorium_whisper_shim PRIVATE
    "${WHISPER_NATIVE_DIR}/include"
  )
  target_link_libraries(sensorium_whisper_shim PRIVATE
    "${WHISPER_NATIVE_DIR}/linux/x64/libwhisper.so.1"
  )
  target_link_options(sensorium_whisper_shim PRIVATE
    "-Wl,-rpath-link,${WHISPER_NATIVE_DIR}/linux/x64"
  )
  set_target_properties(sensorium_whisper_shim PROPERTIES
    INSTALL_RPATH "$ORIGIN"
    BUILD_WITH_INSTALL_RPATH TRUE
  )
  list(APPEND PLUGIN_BUNDLED_LIBRARIES "$<TARGET_FILE:sensorium_whisper_shim>")
endif()

# === sensorium_silero_shim (sim-mode VAD probs, SPEC Stage 8) ===
# fw-exact silero v6 via a runtime-dlopen'd libonnxruntime.so (sherpa's
# bundled copy, falling back to /usr/local/lib for bare test runs) — no
# link-time ORT dependency, so no guard on vendored libs is needed.
add_library(sensorium_silero_shim SHARED
  "${WHISPER_NATIVE_DIR}/src/sensorium_silero_shim.c"
)
target_include_directories(sensorium_silero_shim PRIVATE
  "${WHISPER_NATIVE_DIR}/include"
)
target_link_libraries(sensorium_silero_shim PRIVATE dl)
set_target_properties(sensorium_silero_shim PROPERTIES
  INSTALL_RPATH "$ORIGIN"
  BUILD_WITH_INSTALL_RPATH TRUE
)
list(APPEND PLUGIN_BUNDLED_LIBRARIES "$<TARGET_FILE:sensorium_silero_shim>")

# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()
