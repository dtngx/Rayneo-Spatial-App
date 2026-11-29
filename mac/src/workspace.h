#pragma once

#import <AppKit/AppKit.h>

#include <functional>
#include <memory>
#include <string>

namespace mac {

enum class WorkspaceState {
    stopped,
    starting,
    running,
};

struct WorkspaceStatus {
    WorkspaceState state = WorkspaceState::stopped;
    bool preview = false;
    std::string head;       // "connecting", "hold your head still", "tracking", ...
    std::string message;    // last error or note
    int reading_hold = 3;  // "high": steadiest text by default
    bool yaw_tracking = true;
    double imu_rate_hz = 0.0;
    int screens = 0;
};

// The macOS engine: virtual displays -> ScreenCaptureKit -> Metal on the
// glasses, posed by the portable ImuSource / PoseSmoother.
class Workspace {
public:
    Workspace();
    ~Workspace();
    Workspace(const Workspace&) = delete;
    Workspace& operator=(const Workspace&) = delete;

    // preview = true draws labelled test screens instead of real desktops
    // (no virtual displays, no screen recording permission needed).
    bool start(bool preview, std::string& error);
    void stop();

    void recenter();
    void cycle_reading_hold();
    void toggle_yaw_tracking();

    WorkspaceStatus status() const;
    // Called on the main queue whenever the status changes noticeably.
    void set_status_callback(std::function<void()> callback);

    // Applies the front/back correction (calibration_fix.h) to the loaded
    // head calibration. Takes effect on the next start().
    void set_flip_front_back(bool flip);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace mac
