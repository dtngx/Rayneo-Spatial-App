# macOS build of RayNeo Spatial.
#
# Standalone project: it reuses the portable core in ../src (IMU protocol,
# pose estimator, smoothing, compass lock, calibration, layout) and adds a
# native macOS engine in mac/src (CGVirtualDisplay, ScreenCaptureKit, Metal,
# AppKit menu-bar app). The Windows build in ../CMakeLists.txt is untouched.
#
#   cmake -S mac -B build-mac -DCMAKE_BUILD_TYPE=Release
#   cmake --build build-mac
#   ctest --test-dir build-mac
#
# Dependencies (hidapi, nlohmann_json) are fetched and linked statically, so
# the app bundle needs nothing installed.

cmake_minimum_required(VERSION 3.25)
project(rayneo_spatial_mac VERSION 0.1.0 LANGUAGES C CXX)

if(APPLE)
  enable_language(OBJCXX)
  set(CMAKE_OSX_DEPLOYMENT_TARGET "14.0" CACHE STRING "Minimum macOS version")
endif()

enable_testing()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_OBJCXX_STANDARD 20)

get_filename_component(RAYNEO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
set(CORE "${RAYNEO_ROOT}/src")

# --- Dependencies ------------------------------------------------------------
include(FetchContent)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)

FetchContent_Declare(nlohmann_json
  URL https://github.com/nlohmann/json/releases/download/v3.11.3/json.tar.xz
  URL_HASH SHA256=d6c65aca6b1ed68e7a182f4757257b107ae403032760ed6ef121c9d55e81757d
  DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
FetchContent_MakeAvailable(nlohmann_json)

# RAYNEO_HID_STUB builds the core without a real HID backend (for compiling
# and running the self tests on a non-Apple CI host).
option(RAYNEO_HID_STUB "Use a stub hidapi (no device access)" OFF)
if(RAYNEO_HID_STUB)
  add_library(hidapi_stub STATIC tests/hidapi_stub.c)
  target_include_directories(hidapi_stub PUBLIC tests/hidapi_stub_include)
  add_library(hidapi::hidapi ALIAS hidapi_stub)
else()
  # hidapi 0.14's CMakeLists predates CMake 4's minimum-version policy.
  set(CMAKE_POLICY_VERSION_MINIMUM 3.5)
  FetchContent_Declare(hidapi
    GIT_REPOSITORY https://github.com/libusb/hidapi.git
    GIT_TAG hidapi-0.14.0
    GIT_SHALLOW TRUE)
  FetchContent_MakeAvailable(hidapi)
endif()

# --- Portable core (shared with the Windows build) --------------------------
add_library(rayneo_core STATIC
  ${CORE}/imu/gt_protocol.cpp
  ${CORE}/imu/gt_hid.cpp
  ${CORE}/imu/fusion.cpp
  ${CORE}/imu/orientation_calibration.cpp
  ${CORE}/imu/calibration_live.cpp
  ${CORE}/imu/pose_estimator.cpp
  ${CORE}/imu/pose_smoother.cpp
  ${CORE}/imu/mag_heading.cpp
  ${CORE}/imu/imu_source.cpp
  ${CORE}/layout/layout.cpp
  ${CORE}/render/screen_geometry.cpp
  src/view_math.cpp
  src/calibration_fix.cpp
)
target_include_directories(rayneo_core PUBLIC ${CORE} src)
target_link_libraries(rayneo_core PUBLIC hidapi::hidapi nlohmann_json::nlohmann_json)
find_package(Threads REQUIRED)
target_link_libraries(rayneo_core PUBLIC Threads::Threads)

# --- Command-line tools ------------------------------------------------------
add_executable(orientation_calibrate ${CORE}/tools/orientation_calibrate.cpp)
target_link_libraries(orientation_calibrate PRIVATE rayneo_core)

add_executable(gt_imu_probe ${CORE}/tools/gt_imu_probe.cpp)
target_link_libraries(gt_imu_probe PRIVATE rayneo_core)

add_executable(imu_replay ${CORE}/tools/imu_replay.cpp)
target_link_libraries(imu_replay PRIVATE rayneo_core)

# --- Self tests (the platform-independent suites of the Windows build) ------
foreach(test_name pose_selftest mag_heading_selftest pose_scenarios
                  orientation_calibration_selftest protocol_selftest layout_selftest)
  add_executable(${test_name} ${CORE}/tools/${test_name}.cpp)
  target_link_libraries(${test_name} PRIVATE rayneo_core)
  add_test(NAME ${test_name} COMMAND ${test_name})
endforeach()

target_compile_definitions(orientation_calibration_selftest PRIVATE
  RAYNEO_CALIBRATE_TOOL="$<TARGET_FILE:orientation_calibrate>")
add_dependencies(orientation_calibration_selftest orientation_calibrate)

add_executable(view_math_selftest tests/view_math_selftest.cpp)
target_link_libraries(view_math_selftest PRIVATE rayneo_core)
add_test(NAME view_math_selftest COMMAND view_math_selftest)

add_executable(calibration_fix_selftest tests/calibration_fix_selftest.cpp)
target_link_libraries(calibration_fix_selftest PRIVATE rayneo_core)
add_test(NAME calibration_fix_selftest COMMAND calibration_fix_selftest)

# --- The macOS app -----------------------------------------------------------
if(APPLE)
  set(APP_NAME "RayNeo Spatial")
  add_executable(rayneo_spatial_mac MACOSX_BUNDLE
    src/main.mm
    src/app_delegate.mm
    src/workspace.mm
    src/virtual_display.mm
    src/screen_capture.mm
    src/glasses_renderer.mm
    src/hotkey.mm
    src/paths.mm
  )
  set_target_properties(rayneo_spatial_mac PROPERTIES
    OUTPUT_NAME "${APP_NAME}"
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/Info.plist.in"
    MACOSX_BUNDLE_BUNDLE_NAME "${APP_NAME}"
    MACOSX_BUNDLE_GUI_IDENTIFIER "io.github.rayneo-spatial.mac"
    MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
    MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
  )
  target_compile_options(rayneo_spatial_mac PRIVATE -fobjc-arc)
  target_link_libraries(rayneo_spatial_mac PRIVATE rayneo_core
    "-framework AppKit"
    "-framework Metal"
    "-framework QuartzCore"
    "-framework CoreVideo"
    "-framework CoreMedia"
    "-framework CoreGraphics"
    "-framework ScreenCaptureKit"
    "-framework Carbon"
    "-framework IOKit")

  # Ship the calibration tool and the default layout inside the bundle.
  add_dependencies(rayneo_spatial_mac orientation_calibrate)
  add_custom_command(TARGET rayneo_spatial_mac POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            $<TARGET_FILE:orientation_calibrate>
            $<TARGET_BUNDLE_CONTENT_DIR:rayneo_spatial_mac>/MacOS/orientation_calibrate
    COMMAND ${CMAKE_COMMAND} -E make_directory
            $<TARGET_BUNDLE_CONTENT_DIR:rayneo_spatial_mac>/Resources/layouts
    COMMAND ${CMAKE_COMMAND} -E copy_directory
            ${RAYNEO_ROOT}/config/layouts
            $<TARGET_BUNDLE_CONTENT_DIR:rayneo_spatial_mac>/Resources/layouts
    COMMAND codesign --force --deep --sign - $<TARGET_BUNDLE_DIR:rayneo_spatial_mac>
    VERBATIM)
endif()
