#include "screen_capture.h"

#import <AppKit/AppKit.h>
#import <CoreMedia/CoreMedia.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

#include <atomic>
#include <mutex>

@interface RNStreamOutput : NSObject <SCStreamOutput, SCStreamDelegate>
@property(nonatomic, copy) void (^onFrame)(CVPixelBufferRef);
@end

@implementation RNStreamOutput
- (void)stream:(SCStream*)stream didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(sampleBuffer)) {
        return;
    }
    // Only "complete" frames carry new pixels; idle/blank frames are skipped.
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, false);
    if (attachments != nullptr && CFArrayGetCount(attachments) > 0) {
        NSDictionary* info = (__bridge NSDictionary*)CFArrayGetValueAtIndex(attachments, 0);
        NSNumber* status = info[SCStreamFrameInfoStatus];
        if (status != nil && status.integerValue != SCFrameStatusComplete) {
            return;
        }
    }
    CVPixelBufferRef pixels = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (pixels != nullptr && self.onFrame != nil) {
        self.onFrame(pixels);
    }
}

- (void)stream:(SCStream*)stream didStopWithError:(NSError*)error {
    NSLog(@"RayNeo Spatial: capture stream stopped: %@", error.localizedDescription);
}
@end

namespace mac {

struct DisplayCapture::Impl {
    id<MTLDevice> device = nil;
    CVMetalTextureCacheRef cache = nullptr;
    SCStream* stream = nil;
    SCStreamConfiguration* configuration = nil;
    RNStreamOutput* output = nil;
    dispatch_queue_t queue = dispatch_queue_create("rayneo.capture", DISPATCH_QUEUE_SERIAL);
    std::mutex mutex;
    CVMetalTextureRef current = nullptr;   // newest frame
    CVMetalTextureRef previous = nullptr;  // kept one frame longer for the GPU
    std::atomic<uint64_t> frames{0};
    std::atomic<bool> stopped{false};

    ~Impl() {
        if (current != nullptr) {
            CFRelease(current);
        }
        if (previous != nullptr) {
            CFRelease(previous);
        }
    }

    void on_frame(CVPixelBufferRef pixels) {
        const size_t width = CVPixelBufferGetWidth(pixels);
        const size_t height = CVPixelBufferGetHeight(pixels);
        CVMetalTextureRef texture = nullptr;
        if (CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pixels, nullptr,
                                                      MTLPixelFormatBGRA8Unorm, width, height, 0,
                                                      &texture) != kCVReturnSuccess ||
            texture == nullptr) {
            return;
        }
        std::lock_guard<std::mutex> lock(mutex);
        if (previous != nullptr) {
            CFRelease(previous);
        }
        previous = current;
        current = texture;
        frames.fetch_add(1, std::memory_order_relaxed);
    }
};

DisplayCapture::DisplayCapture(id<MTLDevice> device, CVMetalTextureCacheRef cache)
    : impl_(std::make_shared<Impl>()) {
    impl_->device = device;
    impl_->cache = cache;
}

DisplayCapture::~DisplayCapture() {
    stop();
}

namespace {

void find_display(CGDirectDisplayID display, int attempts_left, void (^done)(SCDisplay*, NSError*)) {
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO
                                               onScreenWindowsOnly:YES
                                                 completionHandler:^(SCShareableContent* content, NSError* error) {
        if (error != nil) {
            done(nil, error);
            return;
        }
        for (SCDisplay* candidate in content.displays) {
            if (candidate.displayID == display) {
                done(candidate, nil);
                return;
            }
        }
        if (attempts_left <= 0) {
            done(nil, nil);
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            find_display(display, attempts_left - 1, done);
        });
    }];
}

}  // namespace

void DisplayCapture::start(CGDirectDisplayID display, unsigned width, unsigned height, int fps,
                           std::function<void(const std::string&)> done) {
    std::shared_ptr<Impl> impl = impl_;
    impl->stopped.store(false);
    auto finish = [done](const std::string& message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            done(message);
        });
    };
    find_display(display, 20, ^(SCDisplay* target, NSError* error) {
        if (impl->stopped.load()) {
            return;
        }
        if (target == nil) {
            finish(error != nil ? std::string("Bildschirmaufnahme nicht möglich (Berechtigung?): ") + error.localizedDescription.UTF8String
                                : std::string("virtueller Bildschirm ist nicht rechtzeitig erschienen"));
            return;
        }
        SCContentFilter* filter = [[SCContentFilter alloc] initWithDisplay:target excludingWindows:@[]];
        SCStreamConfiguration* configuration = [[SCStreamConfiguration alloc] init];
        configuration.width = width;
        configuration.height = height;
        configuration.pixelFormat = kCVPixelFormatType_32BGRA;
        configuration.minimumFrameInterval = CMTimeMake(1, fps > 0 ? fps : 60);
        configuration.queueDepth = 5;
        configuration.showsCursor = YES;
        configuration.scalesToFit = YES;
        configuration.colorSpaceName = kCGColorSpaceSRGB;

        RNStreamOutput* output = [[RNStreamOutput alloc] init];
        output.onFrame = ^(CVPixelBufferRef pixels) {
            impl->on_frame(pixels);
        };
        SCStream* stream = [[SCStream alloc] initWithFilter:filter configuration:configuration delegate:output];
        NSError* add_error = nil;
        if (![stream addStreamOutput:output type:SCStreamOutputTypeScreen sampleHandlerQueue:impl->queue
                               error:&add_error]) {
            finish(std::string("Aufnahme konnte nicht verbunden werden: ") + add_error.localizedDescription.UTF8String);
            return;
        }
        impl->stream = stream;
        impl->configuration = configuration;
        impl->output = output;
        [stream startCaptureWithCompletionHandler:^(NSError* start_error) {
            if (start_error != nil) {
                finish(std::string("Bildschirmaufnahme konnte nicht starten: ") +
                       start_error.localizedDescription.UTF8String);
                return;
            }
            finish(std::string());
        }];
    });
}

void DisplayCapture::stop() {
    impl_->stopped.store(true);
    if (impl_->stream != nil) {
        [impl_->stream stopCaptureWithCompletionHandler:^(NSError*) {
        }];
        impl_->stream = nil;
        impl_->output = nil;
        impl_->configuration = nil;
    }
}

void DisplayCapture::set_fps(int fps) {
    if (impl_->stream == nil || impl_->configuration == nil || fps <= 0) {
        return;
    }
    impl_->configuration.minimumFrameInterval = CMTimeMake(1, fps);
    [impl_->stream updateConfiguration:impl_->configuration completionHandler:^(NSError*) {
    }];
}

id<MTLTexture> DisplayCapture::latest_texture() {
    std::lock_guard<std::mutex> lock(impl_->mutex);
    return impl_->current != nullptr ? CVMetalTextureGetTexture(impl_->current) : nil;
}

uint64_t DisplayCapture::frames() const {
    return impl_->frames.load(std::memory_order_relaxed);
}

bool screen_capture_allowed() {
    return CGPreflightScreenCaptureAccess();
}

void request_screen_capture() {
    if (!CGRequestScreenCaptureAccess()) {
        NSURL* url = [NSURL URLWithString:
                                @"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"];
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

}  // namespace mac
