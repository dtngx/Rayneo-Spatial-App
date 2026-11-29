#pragma once

#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>

#include <functional>
#include <memory>
#include <string>

namespace mac {

// Streams one display through ScreenCaptureKit into Metal textures.
// Needs the Screen Recording permission (System Settings > Privacy &
// Security > Screen & System Audio Recording).
class DisplayCapture {
public:
    DisplayCapture(id<MTLDevice> device, CVMetalTextureCacheRef cache);
    ~DisplayCapture();
    DisplayCapture(const DisplayCapture&) = delete;
    DisplayCapture& operator=(const DisplayCapture&) = delete;

    // Asynchronous: `done` runs on the main queue with an empty string on
    // success or the error text. Retries for a few seconds while a freshly
    // created virtual display is still coming online.
    void start(CGDirectDisplayID display, unsigned width, unsigned height, int fps,
               std::function<void(const std::string&)> done);
    void stop();
    // Changes the capture rate of a running stream (cheap; no restart).
    void set_fps(int fps);

    // Newest frame, or nil before the first one. Safe to call every frame
    // from the render thread; the texture stays valid until the next call.
    id<MTLTexture> latest_texture();
    uint64_t frames() const;

private:
    struct Impl;
    std::shared_ptr<Impl> impl_;
};

// True when this process may capture the screen (does not prompt).
bool screen_capture_allowed();
// Shows the system prompt (once per app) and opens the settings page.
void request_screen_capture();

}  // namespace mac
