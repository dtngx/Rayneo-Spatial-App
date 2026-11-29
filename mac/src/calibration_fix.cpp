#include "calibration_fix.h"

#include <nlohmann/json.hpp>

#include <filesystem>
#include <fstream>

namespace mac {

bool flip_calibration_front_back(const std::string& path, std::string& error) {
    nlohmann::ordered_json root;
    {
        std::ifstream input(path);
        if (!input) {
            error = "Kalibrierungsdatei nicht gefunden";
            return false;
        }
        root = nlohmann::ordered_json::parse(input, nullptr, false);
    }
    if (root.is_discarded() || !root.contains("sensor_to_head") || !root["sensor_to_head"].is_array() ||
        root["sensor_to_head"].size() != 9) {
        error = "Kalibrierungsdatei ist ungültig";
        return false;
    }
    // Rows are (right, forward, up) in sensor coordinates; keep up.
    for (size_t i = 0; i < 6; ++i) {
        root["sensor_to_head"][i] = -root["sensor_to_head"][i].get<double>();
    }
    const bool flipped = root.value("mac_front_back_flipped", false);
    root["mac_front_back_flipped"] = !flipped;

    const std::string temporary = path + ".tmp";
    {
        std::ofstream output(temporary, std::ios::trunc);
        output << root.dump(2) << "\n";
        if (!output) {
            error = "Kalibrierungsdatei konnte nicht geschrieben werden";
            return false;
        }
    }
    std::error_code rename_error;
    std::filesystem::rename(temporary, path, rename_error);
    if (rename_error) {
        error = "Kalibrierungsdatei konnte nicht ersetzt werden: " + rename_error.message();
        return false;
    }
    return true;
}

bool calibration_marked_flipped(const std::string& path) {
    std::ifstream input(path);
    if (!input) {
        return false;
    }
    const nlohmann::ordered_json root = nlohmann::ordered_json::parse(input, nullptr, false);
    return !root.is_discarded() && root.is_object() && root.value("mac_front_back_flipped", false);
}

void flip_front_back(std::array<float, 9>& sensor_to_head) {
    for (size_t i = 0; i < 6; ++i) {
        sensor_to_head[i] = -sensor_to_head[i];
    }
}

}  // namespace mac
