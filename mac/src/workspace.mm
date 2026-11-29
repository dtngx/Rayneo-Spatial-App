#include "workspace.h"

#include "calibration_fix.h"
#include "glasses_renderer.h"
#include "imu/imu_source.h"
#include "imu/orientation_calibration.h"
#include "imu/pose_smoother.h"
#include "layout/layout.h"
#include "paths.h"
#include "screen_capture.h"
#include "view_math.h"
#include "virtual_display.h"

#import <QuartzCore/QuartzCore.h>

#include <pthread.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <mutex>
#include <thread>
#include <vector>

namespace mac {
namespace {

using SteadyClock = std::chrono::steady_clock;

const char* head_phase_text(gt::ImuStartPhase phase) {
    switch (phase) {
        case gt::ImuStartPhase::connecting:
            return "verbinde mit der Brille";
        case gt::ImuStartPhase::warmup:
            return "Sensor wärmt auf";
        case gt::ImuStartPhase::hold_still:
            return "Kopf kurz still halten";
        case gt::ImuStartPhase::tracking:
            return "Tracking aktiv";
    }
    return "";
}

struct Slot {
    gt::ScreenLayout layout;
    CGDirectDisplayID display = kCGNullDirectDisplay;
    std::unique_ptr<DisplayCapture> capture;
    int fps = 0;
    unsigned width = 1920;
    unsigned height = 1080;
};

}  // namespace

struct Workspace::Impl {
    // Main thread only.
    std::function<void()> on_status;
    gt::Layout layout;
    VirtualDisplays displays;
    GlassesRenderer renderer;
    std::unique_ptr<gt::ImuSource> imu;
    std::vector<Slot> slots;
    id screen_observer = nil;
    NSTimer* main_timer = nil;
    CGDirectDisplayID glasses_display = kCGNullDirectDisplay;
    CGDisplayModeRef glasses_previous_mode = nullptr;
    int pending_captures = 0;
    bool flip_front_back = true;

    // Shared with the render thread; guarded by `mutex`.
    mutable std::mutex mutex;
    WorkspaceStatus status;
    gt::PoseSmoother smoother;
    gt::PoseSmoother::Config smoother_config;
    bool capture_yaw_hold = false;
    bool reset_smoother = false;
    gt::Quat held_yaw_twist;

    // Render thread.
    std::thread render_thread;
    std::atomic<bool> rendering{false};
    std::atomic<int> phase{-1};

    void notify() {
        if (on_status) {
            on_status();
        }
    }

    // The window must sit on the glasses even after macOS rearranges the
    // displays (it does so asynchronously once virtual displays appear).
    void follow_glasses() {
        renderer.follow_display();
    }

    // Keeps the pointer out of the glasses' display: it is covered by the
    // workspace window and only confuses as a fourth "screen".
    void fence_cursor() {
        if (glasses_display == kCGNullDirectDisplay) {
            return;
        }
        CGEventRef event = CGEventCreate(nullptr);
        if (event == nullptr) {
            return;
        }
        const CGPoint p = CGEventGetLocation(event);
        CFRelease(event);
        const CGRect glasses = CGDisplayBounds(glasses_display);
        if (!CGRectContainsPoint(glasses, p)) {
            return;
        }
        const CGRect main = CGDisplayBounds(CGMainDisplayID());
        const CGPoint target{std::clamp(p.x, CGRectGetMinX(main) + 2.0, CGRectGetMaxX(main) - 2.0),
                             std::clamp(p.y, CGRectGetMinY(main) + 2.0, CGRectGetMaxY(main) - 2.0)};
        CGWarpMouseCursorPosition(target);
        CGAssociateMouseAndMouseCursorPosition(true);
    }

    void render_loop() {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        auto last = SteadyClock::now();
        bool first = true;
        while (rendering.load(std::memory_order_relaxed)) {
            renderer.render([&](gt::Quat& head, float& fov_deg, std::vector<RenderScreen>& screens) {
                // Sampled right after the drawable is free: the newest pose.
                const auto now = SteadyClock::now();
                const float dt = first ? 1.0f / 120.0f
                                       : std::clamp(std::chrono::duration<float>(now - last).count(), 1e-4f, 0.1f);
                first = false;
                last = now;
                head = pose(dt);
                fov_deg = layout.fov_deg;
                build_screens(head, screens);
            });
            const int p = static_cast<int>(imu->start_phase());
            if (phase.exchange(p) != p) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    std::lock_guard<std::mutex> lock(mutex);
                    status.head = head_phase_text(static_cast<gt::ImuStartPhase>(p));
                });
                dispatch_async(dispatch_get_main_queue(), ^{
                    notify();
                });
            }
        }
    }

    // Raw pose -> yaw hold -> smoother, as spatial_desk.cpp does.
    gt::Quat pose(float dt) {
        uint32_t epoch = 0;
        gt::Quat head = imu->orientation(epoch);
        std::lock_guard<std::mutex> lock(mutex);
        if (reset_smoother) {
            smoother.reset();
            reset_smoother = false;
        }
        if (capture_yaw_hold) {
            held_yaw_twist = gt::quat_twist_about(head, 0.0f, 0.0f, 1.0f);
            capture_yaw_hold = false;
        }
        if (!status.yaw_tracking) {
            const gt::Quat twist = gt::quat_twist_about(head, 0.0f, 0.0f, 1.0f);
            const gt::Quat swing = gt::quat_multiply(gt::quat_conjugate(twist), head);
            head = gt::quat_multiply(held_yaw_twist, swing);
        }
        smoother.note_source_epoch(epoch);
        return smoother.update(head, dt);
    }

    // Capture tiering: full rate for screens in or near view, a trickle for
    // the rest (CapturePolicy, simplified to the screen centre's position).
    void build_screens(const gt::Quat& head, std::vector<RenderScreen>& screens) {
        const gt::Mat4 vp = gt::view_projection(head, layout.fov_deg, 16.0f / 9.0f);
        screens.reserve(slots.size());
        for (Slot& slot : slots) {
            RenderScreen screen;
            screen.layout = slot.layout;
            if (slot.capture) {
                screen.texture = slot.capture->latest_texture();
                const gt::ScreenLayout& l = slot.layout;
                const float yaw = l.yaw_deg * static_cast<float>(M_PI) / 180.0f;
                const float pitch = l.pitch_deg * static_cast<float>(M_PI) / 180.0f;
                const auto clip = gt::mat4_transform_point(vp, std::sin(yaw) * std::cos(pitch) * l.distance_m,
                                                           std::sin(pitch) * l.distance_m,
                                                           std::cos(yaw) * std::cos(pitch) * l.distance_m);
                const bool in_view = clip[3] > 0.0f && std::fabs(clip[0] / clip[3]) < 2.0f &&
                                     std::fabs(clip[1] / clip[3]) < 2.5f;
                const int active = std::clamp(layout.capture_policy.active_fps, 30, 120);
                const int want = in_view ? active : std::max(1, layout.capture_policy.mid_fps);
                if (want != slot.fps) {
                    slot.fps = want;
                    slot.capture->set_fps(want);
                }
            }
            screens.push_back(screen);
        }
    }
};

Workspace::Workspace() : impl_(std::make_unique<Impl>()) {}

Workspace::~Workspace() {
    stop();
}

void Workspace::set_status_callback(std::function<void()> callback) {
    impl_->on_status = std::move(callback);
}

void Workspace::set_flip_front_back(bool flip) {
    impl_->flip_front_back = flip;
}

WorkspaceStatus Workspace::status() const {
    WorkspaceStatus s;
    {
        std::lock_guard<std::mutex> lock(impl_->mutex);
        s = impl_->status;
    }
    if (impl_->imu) {
        s.imu_rate_hz = impl_->imu->sample_rate_hz();
    }
    return s;
}

bool Workspace::start(bool preview, std::string& error) {
    Impl& w = *impl_;
    if (w.status.state != WorkspaceState::stopped) {
        error = "läuft bereits";
        return false;
    }

    // 1. Calibration: required for head tracking (AGENTS.md invariant 3).
    std::array<float, 9> sensor_to_head{};
    if (!gt::load_orientation_calibration(calibration_path(), sensor_to_head, error)) {
        error = "Kopfkalibrierung fehlt. Bitte zuerst \"Kopf kalibrieren…\" ausführen (" + error + ")";
        return false;
    }
    if (w.flip_front_back) {
        flip_front_back(sensor_to_head);
    }
    gt::MagCalibration mag;
    std::string mag_error;
    const bool have_mag = gt::load_mag_calibration(calibration_path(), mag, mag_error) && mag.valid;

    // 2. Layout.
    std::string layout_error;
    w.status.message.clear();
    if (!gt::load_layout(layout_path(), w.layout, layout_error)) {
        w.layout = gt::default_layout();
        w.status.message = "layout.json nicht lesbar, Standard-Anordnung wird verwendet: " + layout_error;
    }

    // 3. Virtual displays, sorted left to right so the cursor crosses them in
    //    the order the wearer sees them.
    std::vector<gt::ScreenLayout> ordered = w.layout.screens;
    std::stable_sort(ordered.begin(), ordered.end(),
                     [](const gt::ScreenLayout& a, const gt::ScreenLayout& b) { return a.yaw_deg < b.yaw_deg; });
    w.slots.clear();
    std::vector<CGDirectDisplayID> row;
    for (const gt::ScreenLayout& screen : ordered) {
        Slot slot;
        slot.layout = screen;
        slot.width = screen.portrait ? 1080 : 1920;
        slot.height = screen.portrait ? 1920 : 1080;
        if (!preview) {
            VirtualDisplaySpec spec;
            spec.name = "RayNeo " + screen.id;
            spec.width = slot.width;
            spec.height = slot.height;
            spec.refresh_hz = 120.0;
            slot.display = w.displays.create(spec, error);
            if (slot.display == kCGNullDirectDisplay) {
                w.displays.destroy_all();
                w.slots.clear();
                return false;
            }
            row.push_back(slot.display);
        }
        w.slots.push_back(std::move(slot));
    }

    // 4. The glasses' display: 120 Hz if offered, parked out of the cursor's way.
    NSScreen* glasses = find_glasses_screen(w.displays.ids());
    if (glasses == nil) {
        w.displays.destroy_all();
        w.slots.clear();
        error = "Brillen-Display nicht gefunden. RayNeo per USB-C anschließen und in Systemeinstellungen > Displays "
                "als erweiterten Bildschirm (nicht gespiegelt) einstellen";
        return false;
    }
    w.glasses_display = display_id_of(glasses);
    w.glasses_previous_mode = VirtualDisplays::prefer_high_refresh(w.glasses_display);
    if (!row.empty()) {
        std::string arrange_error;
        if (!VirtualDisplays::arrange(CGMainDisplayID(), row, w.glasses_display, arrange_error)) {
            w.status.message = arrange_error;
        }
    }
    if (!w.renderer.init(glasses, error)) {
        VirtualDisplays::restore_mode(w.glasses_display, w.glasses_previous_mode);
        w.glasses_previous_mode = nullptr;
        w.displays.destroy_all();
        w.slots.clear();
        return false;
    }

    // 5. Capture each virtual display.
    w.status.state = WorkspaceState::starting;
    w.status.preview = preview;
    w.status.screens = static_cast<int>(w.slots.size());
    w.pending_captures = 0;
    Impl* impl = impl_.get();
    if (!preview) {
        for (Slot& slot : w.slots) {
            slot.capture = std::make_unique<DisplayCapture>(w.renderer.device(), w.renderer.texture_cache());
            slot.fps = std::clamp(w.layout.capture_policy.active_fps, 30, 120);
            ++w.pending_captures;
            slot.capture->start(slot.display, slot.width, slot.height, slot.fps, [impl](const std::string& result) {
                impl->pending_captures = std::max(0, impl->pending_captures - 1);
                {
                    std::lock_guard<std::mutex> lock(impl->mutex);
                    if (!result.empty()) {
                        impl->status.message = result;
                    }
                    if (impl->pending_captures == 0 && impl->status.state == WorkspaceState::starting) {
                        impl->status.state = WorkspaceState::running;
                    }
                }
                impl->notify();
            });
        }
    } else {
        w.status.state = WorkspaceState::running;
    }

    // 6. Head tracking.
    w.imu = std::make_unique<gt::ImuSource>();
    w.imu->set_sensor_to_head(sensor_to_head);
    if (have_mag) {
        w.imu->set_mag_calibration(mag);
        w.imu->set_mag_hard_iron_tracking(mag.earbuds);
    }
    w.imu->start();
    gt::apply_reading_hold(w.status.reading_hold, w.smoother_config);
    w.smoother.configure(w.smoother_config);
    w.smoother.reset();
    w.status.yaw_tracking = true;
    if (!have_mag) {
        w.status.message = "Tipp: Kompass kalibrieren verhindert langsames Wegdriften";
    }

    // 7. Rendering on its own high-priority thread, paced by the glasses'
    //    vsync (CAMetalLayer nextDrawable), independent of the main thread.
    w.phase.store(-1);
    w.rendering.store(true);
    w.render_thread = std::thread([impl]() { impl->render_loop(); });

    // 8. Main-thread housekeeping: follow display rearrangements, fence the cursor.
    w.screen_observer = [[NSNotificationCenter defaultCenter]
        addObserverForName:NSApplicationDidChangeScreenParametersNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification*) {
                    impl->follow_glasses();
                }];
    __block int ticks = 0;
    w.main_timer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 120.0
                                                   repeats:YES
                                                     block:^(NSTimer*) {
                                                         impl->fence_cursor();
                                                         if (++ticks % 60 == 0) {
                                                             impl->follow_glasses();
                                                         }
                                                     }];
    [[NSRunLoop mainRunLoop] addTimer:w.main_timer forMode:NSRunLoopCommonModes];
    w.notify();
    return true;
}

void Workspace::stop() {
    Impl& w = *impl_;
    if (w.main_timer != nil) {
        [w.main_timer invalidate];
        w.main_timer = nil;
    }
    if (w.screen_observer != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:w.screen_observer];
        w.screen_observer = nil;
    }
    w.rendering.store(false);
    if (w.render_thread.joinable()) {
        w.render_thread.join();  // nextDrawable times out after at most 1 s
    }
    for (Slot& slot : w.slots) {
        if (slot.capture) {
            slot.capture->stop();
        }
    }
    w.slots.clear();
    if (w.imu) {
        w.imu->stop();
        w.imu.reset();
    }
    w.renderer.close();
    w.displays.destroy_all();  // macOS moves any windows back to the real displays
    VirtualDisplays::restore_mode(w.glasses_display, w.glasses_previous_mode);
    w.glasses_previous_mode = nullptr;
    w.glasses_display = kCGNullDirectDisplay;
    bool was_running = false;
    {
        std::lock_guard<std::mutex> lock(w.mutex);
        was_running = w.status.state != WorkspaceState::stopped;
        w.status.state = WorkspaceState::stopped;
        w.status.head.clear();
    }
    if (was_running) {
        w.notify();
    }
}

void Workspace::recenter() {
    Impl& w = *impl_;
    if (w.imu) {
        w.imu->recenter();
        std::lock_guard<std::mutex> lock(w.mutex);
        w.reset_smoother = true;
    }
}

void Workspace::cycle_reading_hold() {
    Impl& w = *impl_;
    {
        std::lock_guard<std::mutex> lock(w.mutex);
        w.status.reading_hold = (w.status.reading_hold + 1) % gt::kReadingHoldLevels;
        gt::apply_reading_hold(w.status.reading_hold, w.smoother_config);
        w.smoother.configure(w.smoother_config);
    }
    w.notify();
}

void Workspace::toggle_yaw_tracking() {
    Impl& w = *impl_;
    {
        std::lock_guard<std::mutex> lock(w.mutex);
        w.status.yaw_tracking = !w.status.yaw_tracking;
        if (!w.status.yaw_tracking) {
            w.capture_yaw_hold = true;
        }
        w.smoother.restart_prediction();  // the view steps; not a turn
    }
    w.notify();
}

}  // namespace mac
