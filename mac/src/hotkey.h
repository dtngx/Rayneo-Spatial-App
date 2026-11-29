#pragma once

#include <functional>

namespace mac {

// System-wide hotkeys through Carbon's RegisterEventHotKey: works while any
// app is in front and needs no Accessibility permission.
enum class Hotkey {
    recenter,       // Ctrl+Shift+R (as on Windows)
    reading_hold,   // Ctrl+Alt+S: cycle the reading hold level
    toggle_yaw,     // Ctrl+Alt+Y: hold / release yaw tracking
    stop,           // Ctrl+Alt+Q: leave the workspace (as on Windows)
};

void register_hotkeys(std::function<void(Hotkey)> handler);
void unregister_hotkeys();

}  // namespace mac
