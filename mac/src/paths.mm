#include "paths.h"

#import <Foundation/Foundation.h>

#include <filesystem>

namespace mac {
namespace {

std::string ensure(const std::filesystem::path& directory) {
    std::error_code error;
    std::filesystem::create_directories(directory, error);
    return directory.string();
}

}  // namespace

std::string support_directory() {
    NSArray<NSURL*>* urls = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory
                                                                   inDomains:NSUserDomainMask];
    std::filesystem::path base = urls.count > 0 ? std::filesystem::path(urls.firstObject.path.UTF8String)
                                                : std::filesystem::path(NSHomeDirectory().UTF8String) / "Library" /
                                                      "Application Support";
    return ensure(base / "RayNeo Spatial");
}

std::string calibration_path() {
    return (std::filesystem::path(support_directory()) / "orientation.json").string();
}

std::string layout_path() {
    const std::filesystem::path target = std::filesystem::path(support_directory()) / "layout.json";
    std::error_code error;
    if (!std::filesystem::exists(target, error)) {
        NSString* bundled = [[NSBundle mainBundle] pathForResource:@"default"
                                                            ofType:@"json"
                                                       inDirectory:@"layouts"];
        if (bundled != nil) {
            std::filesystem::copy_file(bundled.UTF8String, target, error);
        }
    }
    return target.string();
}

std::string calibration_tool_path() {
    NSString* directory = [[NSBundle mainBundle] executablePath].stringByDeletingLastPathComponent;
    return (std::filesystem::path(directory.UTF8String) / "orientation_calibrate").string();
}

std::string log_directory() {
    return ensure(std::filesystem::path(support_directory()) / "logs");
}

}  // namespace mac
