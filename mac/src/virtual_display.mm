#include "virtual_display.h"

#import "cg_virtual_display_private.h"

#import <Foundation/Foundation.h>

#include <cmath>

namespace mac {

struct VirtualDisplays::Impl {
    NSMutableArray<CGVirtualDisplay*>* displays = [NSMutableArray array];
    dispatch_queue_t queue = dispatch_queue_create("rayneo.virtual-display", DISPATCH_QUEUE_SERIAL);
};

VirtualDisplays::VirtualDisplays() : impl_(std::make_unique<Impl>()) {}

VirtualDisplays::~VirtualDisplays() {
    destroy_all();
}

CGDirectDisplayID VirtualDisplays::create(const VirtualDisplaySpec& spec, std::string& error) {
    if (NSClassFromString(@"CGVirtualDisplay") == nil) {
        error = "virtuelle Bildschirme werden von dieser macOS-Version nicht unterstützt";
        return kCGNullDirectDisplay;
    }
    CGVirtualDisplayDescriptor* descriptor = [[CGVirtualDisplayDescriptor alloc] init];
    descriptor.queue = impl_->queue;
    descriptor.name = [NSString stringWithUTF8String:spec.name.c_str()];
    const unsigned scale = spec.hidpi ? 2u : 1u;
    descriptor.maxPixelsWide = spec.width * scale;
    descriptor.maxPixelsHigh = spec.height * scale;
    // A ~27" 16:9 panel: macOS derives the default scaling from the size.
    const double diagonal_mm = 685.8;
    const double aspect = static_cast<double>(spec.width) / static_cast<double>(spec.height);
    const double height_mm = diagonal_mm / std::sqrt(1.0 + aspect * aspect);
    descriptor.sizeInMillimeters = CGSizeMake(height_mm * aspect, height_mm);
    descriptor.vendorID = 0x5253;  // "RS": never mistaken for the glasses (0x3941)
    descriptor.productID = 0x5300 + static_cast<unsigned>(ids_.size());
    descriptor.serialNum = 0x52530000u + static_cast<unsigned>(ids_.size());
    descriptor.redPrimary = CGPointMake(0.6797, 0.3203);
    descriptor.greenPrimary = CGPointMake(0.2559, 0.6983);
    descriptor.bluePrimary = CGPointMake(0.1494, 0.0557);
    descriptor.whitePoint = CGPointMake(0.3125, 0.3291);
    descriptor.terminationHandler = ^(id, CGVirtualDisplay*) {
    };

    CGVirtualDisplay* display = [[CGVirtualDisplay alloc] initWithDescriptor:descriptor];
    if (display == nil || display.displayID == kCGNullDirectDisplay) {
        error = "macOS hat den virtuellen Bildschirm abgelehnt";
        return kCGNullDirectDisplay;
    }

    CGVirtualDisplaySettings* settings = [[CGVirtualDisplaySettings alloc] init];
    settings.hiDPI = spec.hidpi ? 1 : 0;
    NSMutableArray<CGVirtualDisplayMode*>* modes = [NSMutableArray array];
    // In HiDPI mode the mode size is in points; the backing is 2x.
    [modes addObject:[[CGVirtualDisplayMode alloc] initWithWidth:spec.width
                                                          height:spec.height
                                                     refreshRate:spec.refresh_hz]];
    settings.modes = modes;
    if (![display applySettings:settings]) {
        error = "Auflösung des virtuellen Bildschirms konnte nicht gesetzt werden";
        return kCGNullDirectDisplay;
    }
    [impl_->displays addObject:display];
    ids_.push_back(display.displayID);
    return display.displayID;
}

void VirtualDisplays::destroy_all() {
    [impl_->displays removeAllObjects];  // releasing the object removes the display
    ids_.clear();
}

bool VirtualDisplays::arrange(CGDirectDisplayID anchor, const std::vector<CGDirectDisplayID>& row,
                              CGDirectDisplayID glasses, std::string& error) {
    if (row.empty()) {
        return true;
    }
    CGDisplayConfigRef config = nullptr;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) {
        error = "CGBeginDisplayConfiguration failed";
        return false;
    }
    const CGRect anchor_bounds = CGDisplayBounds(anchor);
    int32_t x = static_cast<int32_t>(CGRectGetMaxX(anchor_bounds));
    const int32_t y = static_cast<int32_t>(CGRectGetMinY(anchor_bounds));
    for (const CGDirectDisplayID display : row) {
        CGConfigureDisplayOrigin(config, display, x, y);
        x += static_cast<int32_t>(CGDisplayPixelsWide(display));
    }
    if (glasses != kCGNullDirectDisplay && glasses != anchor) {
        CGConfigureDisplayOrigin(config, glasses, static_cast<int32_t>(CGRectGetMinX(anchor_bounds)),
                                 static_cast<int32_t>(CGRectGetMaxY(anchor_bounds)));
    }
    if (CGCompleteDisplayConfiguration(config, kCGConfigureForSession) != kCGErrorSuccess) {
        error = "virtuelle Bildschirme konnten nicht angeordnet werden";
        return false;
    }
    return true;
}

}  // namespace mac
