#include "workspace.h"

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

#include <algorithm>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <vector>

@interface RNDisplayLinkTarget : NSObject
@property(nonatomic, assign) mac::Workspace* workspace;
- (void)onFrame:(CADisplayLink*)link;
@end

@implementation RNDisplayLinkTarget
- (void)onFrame:(CADisplayLink*)link {
    if (self.workspace != nullptr) {
        self.workspace->tick(link.targetTimestamp);
    }
}
@end

namespace mac {
namespace {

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
    WorkspaceStatus status;
    std::function<void()> on_status;
    gt::Layout layout;
    VirtualDisplays displays;
    GlassesRenderer renderer;
    std::unique_ptr<gt::ImuSource> imu;
    gt::PoseSmoother smoother;
    gt::PoseSmoother::Config smoother_config;
    std::vector<Slot> slots;
    CADisplayLink* link = nil;
    RNDisplayLinkTarget* link_target = nil;
    double last_timestamp = 0.0;
    bool capture_yaw_hold = false;
    gt::Quat held_yaw_twist;
    std::string last_head;
    int pending_captures = 0;
    id screen_observer = nil;
    uint64_t frame_count = 0;

    // The window must sit on the glasses even after macOS rearranges the
    // displays (it does so asynchronously once virtual displays appear).
    void follow_glasses() {
        if (renderer.follow_display()) {
            attach_display_link();
        }
    }

    void attach_display_link() {
        if (link != nil) {
            [link invalidate];
            link = nil;
        }
        NSScreen* glasses = renderer.screen();
        if (glasses == nil || link_target == nil) {
            return;
        }
        link = [glasses displayLinkWithTarget:link_target selector:@selector(onFrame:)];
        link.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
        [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }

    void notify() {
        if (on_status) {
            on_status();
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

WorkspaceStatus Workspace::status() const {
    WorkspaceStatus s = impl_->status;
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
    gt::MagCalibration mag;
    std::string mag_error;
    const bool have_mag = gt::load_mag_calibration(calibration_path(), mag, mag_error) && mag.valid;

    // 2. Layout.
    std::string layout_error;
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
            spec.refresh_hz = 60.0;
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

    // 4. The glasses' display.
    NSScreen* glasses = find_glasses_screen(w.displays.ids());
    if (glasses == nil) {
        w.displays.destroy_all();
        w.slots.clear();
        error = "Brillen-Display nicht gefunden. RayNeo per USB-C anschließen und in Systemeinstellungen > Displays "
                "als erweiterten Bildschirm (nicht gespiegelt) einstellen";
        return false;
    }
    if (!row.empty()) {
        std::string arrange_error;
        if (!VirtualDisplays::arrange(CGMainDisplayID(), row, display_id_of(glasses), arrange_error)) {
            w.status.message = arrange_error;
        }
    }
    if (!w.renderer.init(glasses, error)) {
        w.displays.destroy_all();
        w.slots.clear();
        return false;
    }

    // 5. Capture each virtual display.
    w.status.state = WorkspaceState::starting;
    w.status.preview = preview;
    w.status.screens = static_cast<int>(w.slots.size());
    w.pending_captures = 0;
    if (!preview) {
        for (Slot& slot : w.slots) {
            slot.capture = std::make_unique<DisplayCapture>(w.renderer.device(), w.renderer.texture_cache());
            slot.fps = w.layout.capture_policy.active_fps > 60 ? 60 : w.layout.capture_policy.active_fps;
            ++w.pending_captures;
            Impl* impl = impl_.get();
            slot.capture->start(slot.display, slot.width, slot.height, slot.fps, [impl](const std::string& result) {
                impl->pending_captures = std::max(0, impl->pending_captures - 1);
                if (!result.empty()) {
                    impl->status.message = result;
                }
                if (impl->pending_captures == 0 && impl->status.state == WorkspaceState::starting) {
                    impl->status.state = WorkspaceState::running;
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

    // 7. Frame pacing from the glasses' own refresh.
    w.link_target = [[RNDisplayLinkTarget alloc] init];
    w.link_target.workspace = this;
    w.attach_display_link();
    w.last_timestamp = 0.0;
    w.frame_count = 0;
    Impl* impl = impl_.get();
    w.screen_observer = [[NSNotificationCenter defaultCenter]
        addObserverForName:NSApplicationDidChangeScreenParametersNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification*) {
                    impl->follow_glasses();
                }];
    for (const double delay : {0.5, 1.5, 3.0}) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                           if (impl->status.state != WorkspaceState::stopped) {
                               impl->follow_glasses();
                           }
                       });
    }
    w.notify();
    return true;
}

void Workspace::stop() {
    Impl& w = *impl_;
    if (w.screen_observer != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:w.screen_observer];
        w.screen_observer = nil;
    }
    if (w.link != nil) {
        [w.link invalidate];
        w.link = nil;
    }
    if (w.link_target != nil) {
        w.link_target.workspace = nullptr;
        w.link_target = nil;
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
    const bool was_running = w.status.state != WorkspaceState::stopped;
    w.status.state = WorkspaceState::stopped;
    w.status.head.clear();
    if (was_running) {
        w.notify();
    }
}

void Workspace::recenter() {
    if (impl_->imu) {
        impl_->imu->recenter();
        impl_->smoother.reset();
    }
}

void Workspace::cycle_reading_hold() {
    Impl& w = *impl_;
    w.status.reading_hold = (w.status.reading_hold + 1) % gt::kReadingHoldLevels;
    gt::apply_reading_hold(w.status.reading_hold, w.smoother_config);
    w.smoother.configure(w.smoother_config);
    w.notify();
}

void Workspace::toggle_yaw_tracking() {
    Impl& w = *impl_;
    w.status.yaw_tracking = !w.status.yaw_tracking;
    if (!w.status.yaw_tracking) {
        w.capture_yaw_hold = true;
    }
    w.smoother.restart_prediction();  // the view steps; not a turn
    w.notify();
}

void Workspace::tick(double target_timestamp) {
    Impl& w = *impl_;
    if (w.status.state == WorkspaceState::stopped || !w.imu) {
        return;
    }
    const float dt = w.last_timestamp > 0.0
                         ? static_cast<float>(std::clamp(target_timestamp - w.last_timestamp, 1e-4, 0.1))
                         : 1.0f / 120.0f;
    w.last_timestamp = target_timestamp;
    if (++w.frame_count % 60 == 0) {
        w.follow_glasses();  // cheap safety net besides the notification
    }

    // Head pose: raw -> yaw hold -> smoother (as spatial_desk.cpp does).
    uint32_t epoch = 0;
    gt::Quat head = w.imu->orientation(epoch);
    if (w.capture_yaw_hold) {
        w.held_yaw_twist = gt::quat_twist_about(head, 0.0f, 0.0f, 1.0f);
        w.capture_yaw_hold = false;
    }
    if (!w.status.yaw_tracking) {
        const gt::Quat twist = gt::quat_twist_about(head, 0.0f, 0.0f, 1.0f);
        const gt::Quat swing = gt::quat_multiply(gt::quat_conjugate(twist), head);
        head = gt::quat_multiply(w.held_yaw_twist, swing);
    }
    w.smoother.note_source_epoch(epoch);
    head = w.smoother.update(head, dt);

    // Capture tiering: full rate for screens in or near view, a trickle for
    // the rest (CapturePolicy, simplified to the screen centre's position).
    const float aspect = 16.0f / 9.0f;
    const gt::Mat4 vp = gt::view_projection(head, w.layout.fov_deg, aspect);
    std::vector<RenderScreen> screens;
    screens.reserve(w.slots.size());
    for (Slot& slot : w.slots) {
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
            const int active = std::min(60, w.layout.capture_policy.active_fps);
            const int want = in_view ? active : std::max(1, w.layout.capture_policy.mid_fps);
            if (want != slot.fps) {
                slot.fps = want;
                slot.capture->set_fps(want);
            }
        }
        screens.push_back(screen);
    }
    w.renderer.render(head, w.layout.fov_deg, screens);

    const std::string phase = head_phase_text(w.imu->start_phase());
    if (phase != w.last_head) {
        w.last_head = phase;
        w.status.head = phase;
        w.notify();
    }
}

}  // namespace mac
