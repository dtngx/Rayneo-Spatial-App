#pragma once

#import <CoreGraphics/CoreGraphics.h>

#include <memory>
#include <string>
#include <vector>

namespace mac {

struct VirtualDisplaySpec {
    std::string name;      // shown in System Settings > Displays
    unsigned width = 1920;  // pixels (portrait: 1080 x 1920)
    unsigned height = 1080;
    double refresh_hz = 120.0;
    bool hidpi = false;     // true: 2x backing, UI at width/2 x height/2 points
};

// Owns a set of virtual displays; they disappear when this is destroyed or
// destroy_all() runs. macOS takes ~0.5-1 s to bring each one online.
class VirtualDisplays {
public:
    VirtualDisplays();
    ~VirtualDisplays();
    VirtualDisplays(const VirtualDisplays&) = delete;
    VirtualDisplays& operator=(const VirtualDisplays&) = delete;

    // Returns the new display id, or kCGNullDirectDisplay on failure.
    CGDirectDisplayID create(const VirtualDisplaySpec& spec, std::string& error);
    void destroy_all();
    const std::vector<CGDirectDisplayID>& ids() const { return ids_; }

    // Places `row` left to right (in vector order) along the top of
    // `anchor`'s right edge, so the cursor walks across them in the order the
    // wearer sees them, and parks `glasses` (if set) below `anchor`, out of
    // that path.
    static bool arrange(CGDirectDisplayID anchor, const std::vector<CGDirectDisplayID>& row,
                        CGDirectDisplayID glasses, std::string& error);

    // Switches a display to its highest refresh rate at the current
    // resolution (the GT Max offers 120 Hz). Returns the previous mode for
    // restore_mode(), or nullptr if nothing changed.
    static CGDisplayModeRef prefer_high_refresh(CGDirectDisplayID display);
    static void restore_mode(CGDirectDisplayID display, CGDisplayModeRef mode);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
    std::vector<CGDirectDisplayID> ids_;
};

}  // namespace mac
