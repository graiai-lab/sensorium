cmake_minimum_required(VERSION 3.10)
project(lens_ort_plugin LANGUAGES C)

# Build our C wrapper as a shared library
add_library(lens_ort SHARED
  "${CMAKE_CURRENT_SOURCE_DIR}/../src/lens_ort.c"
)

# Include dir for ORT header and our header
target_include_directories(lens_ort PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/../src"
)

# Link against libonnxruntime.so (already bundled by sherpa-onnx in the app)
# We use the one from sherpa-onnx's Flutter plugin directory.
find_library(ONNXRUNTIME_LIB onnxruntime
  HINTS
    "${CMAKE_CURRENT_SOURCE_DIR}/../../../sherpa-onnx/flutter/sherpa_onnx_linux/linux/x64"
    "/usr/local/lib"
    "/usr/lib"
)

if(ONNXRUNTIME_LIB)
  message(STATUS "Found onnxruntime: ${ONNXRUNTIME_LIB}")
  target_link_libraries(lens_ort PRIVATE ${ONNXRUNTIME_LIB})
else()
  message(WARNING "onnxruntime not found, will try runtime linking")
  target_link_libraries(lens_ort PRIVATE dl)
endif()

# Set RPATH so it finds libonnxruntime.so next to the binary at runtime
set_target_properties(lens_ort PROPERTIES
  INSTALL_RPATH "$ORIGIN"
  BUILD_WITH_INSTALL_RPATH TRUE
)

# Bundle into the Flutter app
set(lens_ort_bundled_libraries
  "$<TARGET_FILE:lens_ort>"
  PARENT_SCOPE
)
