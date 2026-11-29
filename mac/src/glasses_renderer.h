#pragma once

#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>

#include "imu/fusion.h"
#include "layout/layout.h"

#include <array>
#include <functional>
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
    CGDirectDisplayID display() const;

    // Re-finds the glasses' screen by display id and moves the window onto
    // it. macOS rearranges displays asynchronously after virtual displays
    // appear, which can leave the window on another screen. Returns true
    // when the window had to move (the NSScreen may be a new object).
    bool follow_display();

    // Draws one frame. Blocks until a drawable is free, THEN calls `prepare`
    // to sample the head pose and textures as late as possible, so the frame
    // shows the newest pose. Safe to call from a render thread.
    void render(const std::function<void(gt::Quat& head, float& fov_deg, std::vector<RenderScreen>& screens)>& prepare);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

// The glasses: a non-built-in screen whose name looks like RayNeo, else the
// first non-built-in screen that is not one of `exclude`. nil if none.
NSScreen* find_glasses_screen(const std::vector<CGDirectDisplayID>& exclude);
CGDirectDisplayID display_id_of(NSScreen* screen);

}  // namespace mac
