#pragma once

#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>

#include "imu/fusion.h"
#include "layout/layout.h"

#include <array>
#include <memory>
#include <vector>

namespace mac {

struct RenderScreen {
    gt::ScreenLayout layout;
    id<MTLTexture> texture = nil;  // nil: draw the screen's placeholder colour
    float brightness = 1.0f;
};

// Full-screen borderless window on the glasses' display, drawn with Metal.
// The world is the Windows renderer's: world-locked quads from
// render/screen_geometry, viewed through view_math's camera.
class GlassesRenderer {
public:
    GlassesRenderer();
    ~GlassesRenderer();
    GlassesRenderer(const GlassesRenderer&) = delete;
    GlassesRenderer& operator=(const GlassesRenderer&) = delete;

    bool init(NSScreen* glasses, std::string& error);
    void close();

    id<MTLDevice> device() const;
    CVMetalTextureCacheRef texture_cache() const;
    NSScreen* screen() const;

    // Draws one frame (blocks until a drawable is free).
    void render(const gt::Quat& head, float fov_horizontal_deg, const std::vector<RenderScreen>& screens);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

// The glasses: a non-built-in screen whose name looks like RayNeo, else the
// first non-built-in screen that is not one of `exclude`. nil if none.
NSScreen* find_glasses_screen(const std::vector<CGDirectDisplayID>& exclude);
CGDirectDisplayID display_id_of(NSScreen* screen);

}  // namespace mac
