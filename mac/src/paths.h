#pragma once

#include <string>

namespace mac {

// ~/Library/Application Support/RayNeo Spatial (created on first use).
std::string support_directory();
// Per-wearer head + compass calibration (written by orientation_calibrate).
std::string calibration_path();
// The active layout; copied from the bundled default on first use.
std::string layout_path();
// orientation_calibrate inside the app bundle (Contents/MacOS).
std::string calibration_tool_path();
// Session logs (raw IMU CSV of the last session).
std::string log_directory();

}  // namespace mac
