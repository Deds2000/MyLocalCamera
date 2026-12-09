cmake_minimum_required(VERSION 3.25)
project(LocalCameraVirtualCamera LANGUAGES CXX)

if(NOT WIN32 OR NOT MSVC)
  message(FATAL_ERROR "LocalCamera virtual camera requires the Windows MSVC toolchain.")
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

# Canal de quadros (F4-T02/T03): sem dependencias de Media Foundation.
add_library(LocalCameraChannel STATIC
  src/frame_channel.cpp
  src/frame_slot.cpp
  src/peer_check.cpp
  src/frame_scheduler.cpp
  src/pipe_client.cpp
  src/placeholder.cpp
)
target_include_directories(LocalCameraChannel PUBLIC include)
target_link_libraries(LocalCameraChannel PUBLIC advapi32)
target_compile_definitions(LocalCameraChannel PRIVATE
  UNICODE
  _UNICODE
  WIN32_LEAN_AND_MEAN
  NOMINMAX
)
target_compile_options(LocalCameraChannel PRIVATE /W4 /WX /permissive-)

add_library(LocalCameraMediaSource SHARED
  LocalCameraMediaSource.def
  src/dll.cpp
  src/frame_pattern.cpp
  src/media_source_activate.cpp
  src/media_source_allocator.cpp
  src/media_source.cpp
  src/media_source_runtime.cpp
  src/media_stream.cpp
  src/media_stream_pacer.cpp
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
  LocalCameraChannel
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

  foreach(t frame_channel_tests peer_check_tests scheduler_tests pipe_client_tests)
    add_executable(${t} tests/${t}.cpp)
    target_include_directories(${t} PRIVATE include tests)
    target_compile_definitions(${t} PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
    target_compile_options(${t} PRIVATE /W4 /WX /permissive-)
    target_link_libraries(${t} PRIVATE LocalCameraChannel)
  endforeach()
  add_test(NAME UT-4.01_ST-4.04_frame_channel COMMAND frame_channel_tests)
  add_test(NAME F4-T02_peer_check COMMAND peer_check_tests)
  add_test(NAME UT-4.02-04_scheduler COMMAND scheduler_tests)
  add_test(NAME F4-T02_pipe_reconnect COMMAND pipe_client_tests)
  set_tests_properties(F4-T02_pipe_reconnect PROPERTIES TIMEOUT 30)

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
