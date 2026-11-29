#pragma once

#include <array>
#include <string>

namespace mac {

// Turns a head calibration whose front and back came out swapped (yaw is
// right, but nod and tilt are mirrored) into the correct one: a 180 degree
// rotation about the head's up axis, i.e. head-right and head-forward
// negated. Rewrites the file in place; every other key is kept.
bool flip_calibration_front_back(const std::string& path, std::string& error);

// True when the file was flipped in place by flip_calibration_front_back
// (older app versions did that from the menu).
bool calibration_marked_flipped(const std::string& path);

// The same correction applied to a loaded matrix (the app now applies it at
// load time, so it survives a new calibration).
void flip_front_back(std::array<float, 9>& sensor_to_head);

}  // namespace mac
