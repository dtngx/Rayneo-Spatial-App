#include "hotkey.h"

#import <Carbon/Carbon.h>

#include <vector>

namespace mac {
namespace {

std::function<void(Hotkey)> g_handler;
std::vector<EventHotKeyRef> g_refs;
EventHandlerRef g_event_handler = nullptr;

OSStatus on_hotkey(EventHandlerCallRef, EventRef event, void*) {
    EventHotKeyID hotkey_id{};
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, nullptr, sizeof(hotkey_id), nullptr, &hotkey_id) !=
        noErr) {
        return noErr;
    }
    if (g_handler) {
        g_handler(static_cast<Hotkey>(hotkey_id.id));
    }
    return noErr;
}

void add(Hotkey which, UInt32 key_code, UInt32 modifiers) {
    EventHotKeyRef ref = nullptr;
    const EventHotKeyID hotkey_id{'RNSP', static_cast<UInt32>(which)};
    if (RegisterEventHotKey(key_code, modifiers, hotkey_id, GetApplicationEventTarget(), 0, &ref) == noErr) {
        g_refs.push_back(ref);
    }
}

}  // namespace

void register_hotkeys(std::function<void(Hotkey)> handler) {
    unregister_hotkeys();
    g_handler = std::move(handler);
    const EventTypeSpec spec{kEventClassKeyboard, kEventHotKeyPressed};
    InstallApplicationEventHandler(NewEventHandlerUPP(on_hotkey), 1, &spec, nullptr, &g_event_handler);
    add(Hotkey::recenter, kVK_ANSI_R, controlKey | shiftKey);
    add(Hotkey::reading_hold, kVK_ANSI_S, controlKey | optionKey);
    add(Hotkey::toggle_yaw, kVK_ANSI_Y, controlKey | optionKey);
    add(Hotkey::stop, kVK_ANSI_Q, controlKey | optionKey);
}

void unregister_hotkeys() {
    for (EventHotKeyRef ref : g_refs) {
        UnregisterEventHotKey(ref);
    }
    g_refs.clear();
    if (g_event_handler != nullptr) {
        RemoveEventHandler(g_event_handler);
        g_event_handler = nullptr;
    }
    g_handler = nullptr;
}

}  // namespace mac
