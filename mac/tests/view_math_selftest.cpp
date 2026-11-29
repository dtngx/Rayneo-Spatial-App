// Checks that mac/src/view_math reproduces the Windows camera exactly
// (the basis-transform test of src/tools/camera_selftest.cpp, without
// DirectXMath) and that head turns move the right screen into view.

#include "layout/layout.h"
#include "render/screen_geometry.h"
#include "view_math.h"

#include <algorithm>
#include <cmath>
#include <cstdio>

namespace {

int failures = 0;

void check(bool condition, const char* label) {
    std::printf("  [%s] %s\n", condition ? "PASS" : "FAIL", label);
    if (!condition) {
        ++failures;
    }
}

gt::Quat axis_angle(float ax, float ay, float az, float degrees) {
    const float length = std::sqrt(ax * ax + ay * ay + az * az);
    const float half = degrees * 3.14159265358979323846f / 360.0f;
    const float s = std::sin(half) / length;
    return gt::Quat{std::cos(half), ax * s, ay * s, az * s};
}

gt::Quat multiply(const gt::Quat& a, const gt::Quat& b) {
    return gt::Quat{a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
                    a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
                    a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
                    a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w};
}

// Inverse of the view (= the camera rotation) applied to a direction.
std::array<float, 3> camera_transform(const gt::Quat& q, const std::array<float, 3>& v) {
    const gt::Mat4 view = gt::view_matrix(q);
    // view is orthonormal: camera = transpose(view); v * camera = view * v.
    std::array<float, 3> out{};
    for (int i = 0; i < 3; ++i) {
        out[static_cast<size_t>(i)] = view.at(i, 0) * v[0] + view.at(i, 1) * v[1] + view.at(i, 2) * v[2];
    }
    return out;
}

void check_exact_basis_transform() {
    float maximum_error = 0.0f;
    const std::array<float, 3> input{0.37f, -0.22f, 1.41f};
    for (int i = 0; i < 200; ++i) {
        const float ax = std::sin(static_cast<float>(i) * 0.37f) + 0.2f;
        const float ay = std::cos(static_cast<float>(i) * 0.23f) - 0.1f;
        const float az = std::sin(static_cast<float>(i) * 0.11f + 0.4f);
        const float angle = -170.0f + static_cast<float>(i) * (340.0f / 199.0f);
        const gt::Quat q = axis_angle(ax, ay, az, angle);
        const std::array<float, 3> actual = camera_transform(q, input);
        const gt::Quat vector{0.0f, input[0], input[2], input[1]};
        const gt::Quat rotated = multiply(multiply(q, vector), gt::Quat{q.w, -q.x, -q.y, -q.z});
        const std::array<float, 3> expected{rotated.x, rotated.z, rotated.y};
        float error = 0.0f;
        for (int k = 0; k < 3; ++k) {
            error += (actual[k] - expected[k]) * (actual[k] - expected[k]);
        }
        maximum_error = std::max(maximum_error, std::sqrt(error));
    }
    std::printf("  maximum basis error: %.8f\n", maximum_error);
    check(maximum_error < 2e-5f, "view matrix is the exact head-to-render basis transform");
}

// NDC x/y of a screen's centre for a given head pose.
std::array<float, 2> screen_centre_ndc(const gt::ScreenLayout& screen, const gt::Quat& head) {
    const auto quad = gt::make_screen_quad(screen);
    float cx = 0.0f, cy = 0.0f, cz = 0.0f;
    for (const auto& v : quad) {
        cx += v.x / 6.0f;
        cy += v.y / 6.0f;
        cz += v.z / 6.0f;
    }
    const gt::Mat4 vp = gt::view_projection(head, 46.0f, 16.0f / 9.0f);
    const auto clip = gt::mat4_transform_point(vp, cx, cy, cz);
    return {clip[0] / clip[3], clip[1] / clip[3]};
}

}  // namespace

int main() {
    check_exact_basis_transform();

    const gt::Layout layout = gt::default_layout();
    const gt::ScreenLayout& left = layout.screens[0];
    const gt::ScreenLayout& centre = layout.screens[1];
    const gt::ScreenLayout& right = layout.screens[2];

    const auto ahead = screen_centre_ndc(centre, gt::Quat{});
    check(std::fabs(ahead[0]) < 1e-4f && std::fabs(ahead[1]) < 1e-4f, "centre screen is centred when looking ahead");

    // Head turned right 45 deg = rotation about head -Z (camera_selftest case 1).
    const auto turned_right = screen_centre_ndc(right, axis_angle(0.0f, 0.0f, 1.0f, -45.0f));
    check(std::fabs(turned_right[0]) < 1e-3f, "turning right 45 deg centres the right screen");
    const auto turned_left = screen_centre_ndc(left, axis_angle(0.0f, 0.0f, 1.0f, 45.0f));
    check(std::fabs(turned_left[0]) < 1e-3f, "turning left 45 deg centres the left screen");
    const auto centre_when_right = screen_centre_ndc(centre, axis_angle(0.0f, 0.0f, 1.0f, -20.0f));
    check(centre_when_right[0] < -0.1f, "turning right moves the centre screen to the left");

    // Nod down (head -X): the world moves up in view.
    const auto nod_down = screen_centre_ndc(centre, axis_angle(1.0f, 0.0f, 0.0f, -10.0f));
    check(nod_down[1] > 0.1f, "nodding down moves the centre screen up");

    std::printf("view_math_selftest: %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
