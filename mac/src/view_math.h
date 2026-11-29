#pragma once

// Portable replacement for the DirectXMath parts of render/camera.cpp.
//
// Conventions are kept bit-for-bit compatible with the Windows renderer
// (AGENTS.md invariant 1): row-vector matrices (v' = v * M), a left-handed
// Y-up render world, the head->render quaternion swap (x,y,z) -> (x,z,y) with
// the fixed sign triple (-1,-1,-1), and a D3D-style projection whose clip z
// is 0..1, which is also Metal's clip convention.
//
// A row-major Mat4 stored as-is in memory is read by Metal (column-major) as
// its transpose, so a shader computes `vp * float4(p, 1)` and gets exactly
// D3D's `mul(float4(p, 1), vp)`.

#include "imu/fusion.h"

#include <array>

namespace gt {

struct Mat4 {
    std::array<float, 16> m{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    float& at(int row, int col) { return m[static_cast<size_t>(row * 4 + col)]; }
    float at(int row, int col) const { return m[static_cast<size_t>(row * 4 + col)]; }
};

struct ViewSigns {
    float yaw = -1.0f;
    float pitch = -1.0f;
    float roll = -1.0f;
};

Mat4 mat4_multiply(const Mat4& a, const Mat4& b);
// XMMatrixRotationQuaternion (row-vector convention).
Mat4 mat4_rotation_quaternion(float x, float y, float z, float w);
// XMMatrixPerspectiveFovLH.
Mat4 mat4_perspective_fov_lh(float fov_y_rad, float aspect, float near_z, float far_z);
// v * M for a point (w = 1); returns clip-space xyzw.
std::array<float, 4> mat4_transform_point(const Mat4& m, float x, float y, float z);

// Same as camera_view_matrix() in render/camera.cpp.
Mat4 view_matrix(const Quat& head_relative, const ViewSigns& signs = {});
// Same projection as Renderer::render(): horizontal FOV in degrees.
Mat4 projection_matrix(float fov_horizontal_deg, float aspect);
Mat4 view_projection(const Quat& head_relative, float fov_horizontal_deg, float aspect);

}  // namespace gt
