#pragma once

#import <AppKit/AppKit.h>

// Menu-bar app (no Dock icon): start/stop, recenter, reading hold,
// calibration, permissions.
@interface RNAppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@end
