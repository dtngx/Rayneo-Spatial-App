#include "view_math.h"

#include <cmath>

namespace gt {
namespace {
constexpr float kPi = 3.14159265358979323846f;
constexpr float kNear = 0.05f;
constexpr float kFar = 200.0f;
}  // namespace

Mat4 mat4_multiply(const Mat4& a, const Mat4& b) {
    Mat4 r;
    for (int i = 0; i < 4; ++i) {
        for (int j = 0; j < 4; ++j) {
            float sum = 0.0f;
            for (int k = 0; k < 4; ++k) {
                sum += a.at(i, k) * b.at(k, j);
            }
            r.at(i, j) = sum;
        }
    }
    return r;
}

Mat4 mat4_rotation_quaternion(float x, float y, float z, float w) {
    const float n = std::sqrt(x * x + y * y + z * z + w * w);
    if (n > 0.0f) {
        x /= n;
        y /= n;
        z /= n;
        w /= n;
    }
    Mat4 r;
    r.at(0, 0) = 1.0f - 2.0f * (y * y + z * z);
    r.at(0, 1) = 2.0f * (x * y + z * w);
    r.at(0, 2) = 2.0f * (x * z - y * w);
    r.at(1, 0) = 2.0f * (x * y - z * w);
    r.at(1, 1) = 1.0f - 2.0f * (x * x + z * z);
    r.at(1, 2) = 2.0f * (y * z + x * w);
    r.at(2, 0) = 2.0f * (x * z + y * w);
    r.at(2, 1) = 2.0f * (y * z - x * w);
    r.at(2, 2) = 1.0f - 2.0f * (x * x + y * y);
    return r;
}

Mat4 mat4_perspective_fov_lh(float fov_y_rad, float aspect, float near_z, float far_z) {
    const float h = 1.0f / std::tan(fov_y_rad * 0.5f);
    const float w = h / aspect;
    const float range = far_z / (far_z - near_z);
    Mat4 r;
    r.m = {w, 0, 0, 0,  //
           0, h, 0, 0,  //
           0, 0, range, 1,  //
           0, 0, -range * near_z, 0};
    return r;
}

std::array<float, 4> mat4_transform_point(const Mat4& m, float x, float y, float z) {
    std::array<float, 4> out{};
    for (int j = 0; j < 4; ++j) {
        out[static_cast<size_t>(j)] = x * m.at(0, j) + y * m.at(1, j) + z * m.at(2, j) + m.at(3, j);
    }
    return out;
}

Mat4 view_matrix(const Quat& head_relative, const ViewSigns& signs) {
    // Head axes X=right, Y=forward, Z=up; render axes X=right, Y=up,
    // Z=forward (see render/camera.cpp). The camera matrix is a pure
    // rotation, so its inverse is its transpose.
    const Mat4 camera = mat4_rotation_quaternion(signs.pitch * head_relative.x, signs.yaw * head_relative.z,
                                                 signs.roll * head_relative.y, head_relative.w);
    Mat4 inverse;
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 3; ++j) {
            inverse.at(i, j) = camera.at(j, i);
        }
    }
    return inverse;
}

Mat4 projection_matrix(float fov_horizontal_deg, float aspect) {
    const float fov_y = 2.0f * std::atan(std::tan(fov_horizontal_deg * kPi / 360.0f) / aspect);
    return mat4_perspective_fov_lh(fov_y, aspect, kNear, kFar);
}

Mat4 view_projection(const Quat& head_relative, float fov_horizontal_deg, float aspect) {
    return mat4_multiply(view_matrix(head_relative), projection_matrix(fov_horizontal_deg, aspect));
}

}  // namespace gt
