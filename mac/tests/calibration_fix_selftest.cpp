#include "calibration_fix.h"
#include "imu/orientation_calibration.h"

#include <cstdio>
#include <filesystem>
#include <fstream>

int main() {
    int failures = 0;
    const auto check = [&](bool ok, const char* label) {
        std::printf("  [%s] %s\n", ok ? "PASS" : "FAIL", label);
        failures += ok ? 0 : 1;
    };
    const std::string path =
        (std::filesystem::temp_directory_path() / "rayneo-calibration-fix-selftest.json").string();
    {
        std::ofstream out(path, std::ios::trunc);
        out << "{\n  \"version\": 1,\n  \"sensor_to_head\": [1, 0, 0, 0, 1, 0, 0, 0, 1],\n"
               "  \"extra\": 42\n}\n";
    }
    std::string error;
    check(mac::flip_calibration_front_back(path, error), "flip succeeds");
    std::array<float, 9> m{};
    const bool loaded = gt::load_orientation_calibration(path, m, error);
    if (!loaded) {
        std::printf("    load error: %s\n", error.c_str());
    }
    check(loaded, "flipped file is still a valid calibration");
    check(m[0] == -1.0f && m[4] == -1.0f && m[8] == 1.0f, "right and forward negated, up kept");
    check(mac::calibration_marked_flipped(path), "file is marked as flipped");
    std::array<float, 9> copy = m;
    mac::flip_front_back(copy);
    check(copy[0] == 1.0f && copy[4] == 1.0f && copy[8] == 1.0f, "in-memory flip matches the file flip");
    check(mac::flip_calibration_front_back(path, error) && gt::load_orientation_calibration(path, m, error) &&
              m[0] == 1.0f && m[4] == 1.0f,
          "flipping twice restores the original");
    check(!mac::calibration_marked_flipped(path), "flipping twice clears the marker");
    std::ifstream in(path);
    const std::string text((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    check(text.find("\"extra\": 42") != std::string::npos, "other keys are kept");
    std::filesystem::remove(path);
    std::printf("calibration_fix_selftest: %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
