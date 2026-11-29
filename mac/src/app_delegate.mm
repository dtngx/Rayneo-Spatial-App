#import "app_delegate.h"

#include "calibration_fix.h"

#include "hotkey.h"
#include "imu/pose_smoother.h"
#include "paths.h"
#include "screen_capture.h"
#include "workspace.h"

#include <filesystem>
#include <fstream>
#include <memory>
#include <string>

namespace {

NSString* ns(const std::string& text) {
    return [NSString stringWithUTF8String:text.c_str()] ?: @"";
}

const char* kReadingHoldNames[gt::kReadingHoldLevels] = {"Aus", "Niedrig", "Mittel", "Hoch", "Ultra"};

std::string shell_quote(const std::string& text) {
    std::string out = "'";
    for (const char c : text) {
        if (c == '\'') {
            out += "'\\''";
        } else {
            out += c;
        }
    }
    return out + "'";
}

}  // namespace

@implementation RNAppDelegate {
    NSStatusItem* _item;
    std::unique_ptr<mac::Workspace> _workspace;
}

- (void)applicationDidFinishLaunching:(NSNotification*)notification {
    _workspace = std::make_unique<mac::Workspace>();
    // Front/back correction: on by default (it fixed Kevin's GT Max), applied
    // at load time so it survives a new calibration. An older build flipped
    // the file itself; undo that once so the correction is not applied twice.
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{@"RNFlipFrontBack" : @YES}];
    if (mac::calibration_marked_flipped(mac::calibration_path())) {
        std::string ignored;
        mac::flip_calibration_front_back(mac::calibration_path(), ignored);
    }
    _workspace->set_flip_front_back([[NSUserDefaults standardUserDefaults] boolForKey:@"RNFlipFrontBack"]);
    __weak RNAppDelegate* weak_self = self;
    _workspace->set_status_callback([weak_self]() {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weak_self refreshIcon];
        });
    });
    mac::Workspace* workspace = _workspace.get();
    mac::register_hotkeys([workspace, weak_self](mac::Hotkey key) {
        switch (key) {
            case mac::Hotkey::recenter:
                workspace->recenter();
                break;
            case mac::Hotkey::reading_hold:
                workspace->cycle_reading_hold();
                break;
            case mac::Hotkey::toggle_yaw:
                workspace->toggle_yaw_tracking();
                break;
            case mac::Hotkey::stop:
                workspace->stop();
                [weak_self refreshIcon];
                break;
        }
    });

    _item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@"RayNeo Spatial"];
    menu.delegate = self;
    menu.autoenablesItems = NO;
    _item.menu = menu;
    [self refreshIcon];

    // Stop cleanly on logout / shutdown / sleep: the virtual displays go away
    // with the process anyway, but the glasses should stop streaming.
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self
                                                           selector:@selector(stopWorkspace:)
                                                               name:NSWorkspaceWillSleepNotification
                                                             object:nil];

    if (!std::filesystem::exists(mac::calibration_path())) {
        [self showFirstRunHint];
    }
}

- (void)applicationWillTerminate:(NSNotification*)notification {
    mac::unregister_hotkeys();
    _workspace->stop();
}

- (void)refreshIcon {
    const mac::WorkspaceStatus status = _workspace->status();
    NSString* symbol = status.state == mac::WorkspaceState::running ? @"eyeglasses" : @"eyeglasses.slash";
    NSImage* image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:@"RayNeo Spatial"];
    if (image == nil) {
        _item.button.title = status.state == mac::WorkspaceState::running ? @"◉ RayNeo" : @"○ RayNeo";
    } else {
        [image setTemplate:YES];
        _item.button.image = image;
    }
}

- (NSMenuItem*)add:(NSMenu*)menu title:(NSString*)title action:(SEL)action key:(NSString*)key {
    NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key ?: @""];
    item.target = self;
    [menu addItem:item];
    return item;
}

- (void)menuNeedsUpdate:(NSMenu*)menu {
    [menu removeAllItems];
    const mac::WorkspaceStatus status = _workspace->status();
    const bool stopped = status.state == mac::WorkspaceState::stopped;

    std::string line;
    if (stopped) {
        line = "Gestoppt";
    } else {
        line = std::string(status.preview ? "Vorschau" : "Workspace") + " läuft · " +
               std::to_string(status.screens) + " Bildschirme";
        if (!status.head.empty()) {
            line += " · " + status.head;
        }
        if (status.imu_rate_hz > 1.0) {
            line += " (" + std::to_string(static_cast<int>(status.imu_rate_hz + 0.5)) + " Hz)";
        }
    }
    NSMenuItem* header = [self add:menu title:ns(line) action:nil key:nil];
    header.enabled = NO;
    if (!status.message.empty()) {
        NSMenuItem* note = [self add:menu title:ns("⚠︎ " + status.message) action:nil key:nil];
        note.enabled = NO;
    }
    [menu addItem:[NSMenuItem separatorItem]];

    if (stopped) {
        [self add:menu title:@"Workspace starten" action:@selector(startWorkspace:) key:@""];
        [self add:menu title:@"Vorschau starten (Testbildschirme)" action:@selector(startPreview:) key:@""];
    } else {
        [self add:menu title:@"Stoppen (⌃⌥Q)" action:@selector(stopWorkspace:) key:@""];
        NSMenuItem* recenter = [self add:menu title:@"Zentrieren (⌃⇧R)" action:@selector(recenter:) key:@""];
        recenter.enabled = YES;
        NSMenuItem* yaw = [self add:menu title:@"Drehung mitführen (⌃⌥Y)" action:@selector(toggleYaw:) key:@""];
        yaw.state = status.yaw_tracking ? NSControlStateValueOn : NSControlStateValueOff;
    }

    NSMenuItem* hold = [self add:menu title:@"Lese-Stabilisierung (⌃⌥S)" action:nil key:nil];
    NSMenu* hold_menu = [[NSMenu alloc] initWithTitle:@"Lese-Stabilisierung"];
    for (int level = 0; level < gt::kReadingHoldLevels; ++level) {
        NSMenuItem* entry = [self add:hold_menu title:ns(kReadingHoldNames[level]) action:@selector(setHold:) key:nil];
        entry.tag = level;
        entry.state = level == status.reading_hold ? NSControlStateValueOn : NSControlStateValueOff;
    }
    hold.submenu = hold_menu;

    [menu addItem:[NSMenuItem separatorItem]];
    const bool calibrated = std::filesystem::exists(mac::calibration_path());
    [self add:menu
         title:calibrated ? @"Kopf neu kalibrieren…" : @"Kopf kalibrieren… (erforderlich)"
        action:@selector(calibrateHead:)
           key:@""]
        .enabled = stopped;
    NSMenuItem* flip = [self add:menu
                           title:@"Nicken/Neigen umkehren"
                          action:@selector(flipFrontBack:)
                             key:@""];
    flip.state = [[NSUserDefaults standardUserDefaults] boolForKey:@"RNFlipFrontBack"] ? NSControlStateValueOn
                                                                                       : NSControlStateValueOff;
    [self add:menu title:@"Kompass kalibrieren… (optional)" action:@selector(calibrateCompass:) key:@""].enabled =
        stopped && calibrated;
    if (!mac::screen_capture_allowed()) {
        [self add:menu title:@"Bildschirmaufnahme erlauben…" action:@selector(requestCapture:) key:@""];
    }
    [self add:menu title:@"Einstellungsordner öffnen" action:@selector(openSupport:) key:@""];
    [menu addItem:[NSMenuItem separatorItem]];
    [self add:menu title:@"Beenden" action:@selector(quit:) key:@"q"];
}

- (void)startWith:(bool)preview {
    if (!preview && !mac::screen_capture_allowed()) {
        mac::request_screen_capture();
        [self alert:@"Bildschirmaufnahme erlauben"
               text:@"RayNeo Spatial braucht die Berechtigung „Bildschirm- und Systemaudioaufnahme“, um die "
                    @"virtuellen Bildschirme in die Brille zu bringen. Bitte in den Systemeinstellungen erlauben "
                    @"und die App danach neu starten."];
        return;
    }
    std::string error;
    if (!_workspace->start(preview, error)) {
        [self alert:@"Start nicht möglich" text:ns(error)];
    }
    [self refreshIcon];
}

- (void)startWorkspace:(id)sender {
    [self startWith:false];
}

- (void)startPreview:(id)sender {
    [self startWith:true];
}

- (void)stopWorkspace:(id)sender {
    _workspace->stop();
    [self refreshIcon];
}

- (void)recenter:(id)sender {
    _workspace->recenter();
}

- (void)toggleYaw:(id)sender {
    _workspace->toggle_yaw_tracking();
}

- (void)setHold:(NSMenuItem*)sender {
    while (_workspace->status().reading_hold != static_cast<int>(sender.tag)) {
        _workspace->cycle_reading_hold();
    }
}

// Runs the bundled orientation_calibrate in Terminal: it is an interactive
// console guide, identical to the Windows tool.
- (void)runCalibration:(const std::string&)arguments title:(const std::string&)title {
    const std::filesystem::path script = std::filesystem::path(mac::support_directory()) / "calibrate.command";
    {
        std::ofstream out(script, std::ios::trunc);
        out << "#!/bin/zsh\n"
            << "clear\n"
            << "echo " << shell_quote("RayNeo Spatial - " + title) << "\n"
            << "echo 'Brille aufsetzen, aufrecht sitzen, den Anweisungen folgen. Abbrechen mit Ctrl+C.'\n"
            << "echo\n"
            << "echo 'Die Anweisungen sind Englisch. Bedeutung der Schritte:'\n"
            << "echo '  hold still         = Kopf ruhig halten'\n"
            << "echo '  turn LEFT          = Kopf nach LINKS drehen, dann zurück'\n"
            << "echo '  nod DOWN           = Kinn Richtung BRUST senken (nach UNTEN), dann zurück'\n"
            << "echo '  tilt RIGHT         = Kopf zur RECHTEN Schulter neigen, dann zurück'\n"
            << "echo 'Wichtig: genau diese Richtungen. Eine falsche Richtung beim Nicken UND Neigen'\n"
            << "echo 'dreht Nicken und Neigen in der Brille um.'\n"
            << "echo\n"
            << shell_quote(mac::calibration_tool_path()) << " --output " << shell_quote(mac::calibration_path())
            << " " << arguments << "\n"
            << "echo\n"
            << "echo 'Fertig. Dieses Fenster kann geschlossen werden.'\n";
    }
    std::filesystem::permissions(script, std::filesystem::perms::owner_all, std::filesystem::perm_options::add);
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:ns(script.string())]];
}

// Nod and tilt mirrored while yaw is right: the calibration swapped front
// and back. Fix the file and restart the running workspace with it.
- (void)flipFrontBack:(id)sender {
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    const bool flip = ![defaults boolForKey:@"RNFlipFrontBack"];
    [defaults setBool:flip forKey:@"RNFlipFrontBack"];
    _workspace->set_flip_front_back(flip);
    const mac::WorkspaceStatus before = _workspace->status();
    if (before.state != mac::WorkspaceState::stopped) {
        _workspace->stop();
        std::string error;
        if (!_workspace->start(before.preview, error)) {
            [self alert:@"Neustart nicht möglich" text:ns(error)];
        }
    }
    [self refreshIcon];
}

- (void)calibrateHead:(id)sender {
    [self runCalibration:"--repeats 3" title:"Kopfkalibrierung"];
}

- (void)calibrateCompass:(id)sender {
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"Kompass kalibrieren";
    alert.informativeText = @"Trägst du dabei In-Ear-Kopfhörer? Bitte so tragen wie im Alltag und von Magneten "
                            @"fernhalten. Du drehst dich einmal ganz um dich selbst (Drehstuhl geht gut).";
    [alert addButtonWithTitle:@"Ohne Kopfhörer"];
    [alert addButtonWithTitle:@"Mit Kopfhörern"];
    [alert addButtonWithTitle:@"Abbrechen"];
    [NSApp activateIgnoringOtherApps:YES];
    const NSModalResponse answer = [alert runModal];
    if (answer == NSAlertFirstButtonReturn) {
        [self runCalibration:"--mag" title:"Kompasskalibrierung"];
    } else if (answer == NSAlertSecondButtonReturn) {
        [self runCalibration:"--mag --earbuds" title:"Kompasskalibrierung (mit Kopfhörern)"];
    }
}

- (void)requestCapture:(id)sender {
    mac::request_screen_capture();
}

- (void)openSupport:(id)sender {
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:ns(mac::support_directory())]];
}

- (void)quit:(id)sender {
    [NSApp terminate:nil];
}

- (void)alert:(NSString*)title text:(NSString*)text {
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = text;
    [NSApp activateIgnoringOtherApps:YES];
    [alert runModal];
}

- (void)showFirstRunHint {
    [self alert:@"Willkommen bei RayNeo Spatial"
           text:@"Die App sitzt oben in der Menüleiste (Brillen-Symbol).\n\n"
                @"1. Brille per USB-C anschließen (erweiterter Bildschirm, nicht gespiegelt).\n"
                @"2. Menü › „Kopf kalibrieren…“ einmal ausführen.\n"
                @"3. Optional: „Kompass kalibrieren…“ gegen langsames Wegdriften.\n"
                @"4. „Workspace starten“. Mit ⌃⇧R zentrierst du die Ansicht."];
}

@end
