#pragma once

#include <string>

namespace mac {

// Turns a head calibration whose front and back came out swapped (yaw is
// right, but nod and tilt are mirrored) into the correct one: a 180 degree
// rotation about the head's up axis, i.e. head-right and head-forward
// negated. Rewrites the file in place; every other key is kept.
bool flip_calibration_front_back(const std::string& path, std::string& error);

}  // namespace mac
