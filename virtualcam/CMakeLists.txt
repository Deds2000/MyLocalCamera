cmake_minimum_required(VERSION 3.25)
project(LocalCameraVirtualCamera LANGUAGES CXX)

if(NOT WIN32 OR NOT MSVC)
  message(FATAL_ERROR "LocalCamera virtual camera requires the Windows MSVC toolchain.")
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

add_library(LocalCameraMediaSource SHARED
  LocalCameraMediaSource.def
  src/dll.cpp
  src/frame_pattern.cpp
  src/media_source_activate.cpp
  src/media_source_allocator.cpp
  src/media_source.cpp
  src/media_source_runtime.cpp
  src/media_stream.cpp
)

target_include_directories(LocalCameraMediaSource PRIVATE include)
target_compile_definitions(LocalCameraMediaSource PRIVATE
  UNICODE
  _UNICODE
  WIN32_LEAN_AND_MEAN
  NOMINMAX
)
target_compile_options(LocalCameraMediaSource PRIVATE /W4 /WX /permissive-)
target_link_libraries(LocalCameraMediaSource PRIVATE
  mf
  mfplat
  mfuuid
  ole32
  strmiids
)

include(CTest)
if(BUILD_TESTING)
  add_executable(frame_pattern_tests
    tests/frame_pattern_tests.cpp
    src/frame_pattern.cpp
  )
  target_include_directories(frame_pattern_tests PRIVATE include)
  target_compile_options(frame_pattern_tests PRIVATE /W4 /WX /permissive-)
  add_test(NAME frame_pattern COMMAND frame_pattern_tests)

  add_executable(localcamera_virtualcam_harness
    harness/camera_run.cpp
    harness/harness_support.cpp
    harness/virtual_camera_harness.cpp
  )
  target_include_directories(localcamera_virtualcam_harness PRIVATE include)
  target_compile_definitions(localcamera_virtualcam_harness PRIVATE
    UNICODE
    _UNICODE
    WIN32_LEAN_AND_MEAN
    NOMINMAX
  )
  target_compile_options(localcamera_virtualcam_harness PRIVATE /W4 /WX /permissive-)
  target_link_libraries(localcamera_virtualcam_harness PRIVATE
    mf
    mfplat
    mfreadwrite
    mfsensorgroup
    mfuuid
    ole32
  )
endif()
