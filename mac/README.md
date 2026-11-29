# RayNeo Spatial für macOS

Mac-Version der Windows-App: mehrere echte macOS-Bildschirme, die mit der
RayNeo GT / GT Max im Raum stehen bleiben und per Kopfbewegung angeschaut werden.

**Stand: erste Version (MVP), noch nicht mit Brille getestet.**

## Voraussetzungen

| | |
|---|---|
| Brille | RayNeo GT oder GT Max per USB-C, als **erweiterter** Bildschirm (nicht gespiegelt) |
| Mac | Apple Silicon, macOS 14 oder neuer |
| Berechtigung | „Bildschirm- und Systemaudioaufnahme“ (wird beim ersten Start abgefragt) |

## Installation (fertiger Build)

1. Auf GitHub unter **Actions › macOS build** den neuesten Lauf öffnen und
   `RayNeo-Spatial-macOS` herunterladen, entpacken.
2. `RayNeo Spatial.app` nach *Programme* ziehen.
3. Die App ist nicht notariell signiert. Einmalig im Terminal:
   `xattr -dr com.apple.quarantine "/Applications/RayNeo Spatial.app"`
4. App starten. Sie erscheint als Brillen-Symbol in der Menüleiste.

## Benutzung

1. **Kopf kalibrieren…** (einmalig, Pflicht): öffnet ein Terminal mit der
   Kalibrier-Anleitung: still halten, nach links drehen, nicken, neigen.
2. **Kompass kalibrieren…** (optional): verhindert langsames Wegdriften.
3. **Workspace starten**: drei virtuelle Bildschirme (links, Mitte, rechts bei
   −45°, 0°, +45°) erscheinen in der Brille und in *Systemeinstellungen › Displays*.
   Fenster einfach mit der Maus nach rechts auf die virtuellen Bildschirme ziehen.
4. **⌃⇧R** zentriert die Ansicht, **⌃⌥S** wechselt die Lese-Stabilisierung,
   **⌃⌥Y** hält die Drehung an, **⌃⌥Q** beendet den Workspace.
5. **Vorschau starten** zeigt Testbildschirme ohne virtuelle Displays.

Einstellungen liegen in `~/Library/Application Support/RayNeo Spatial/`
(`orientation.json` = Kalibrierung, `layout.json` = Anordnung der Bildschirme,
gleiches Format wie unter Windows).

## Selbst bauen

```sh
xcode-select --install          # Compiler
brew install cmake
cmake -S mac -B build-mac -DCMAKE_BUILD_TYPE=Release
cmake --build build-mac
ctest --test-dir build-mac      # Selbsttests
open "build-mac/RayNeo Spatial.app"
```

## Aufbau

| Windows | macOS |
|---|---|
| Parsec Virtual Display Driver | `CGVirtualDisplay` (systemeigen, kein Treiber) |
| DXGI Desktop Duplication | ScreenCaptureKit |
| Direct3D 11 | Metal |
| Win32-Steuerzentrale | Menüleisten-App (AppKit) |
| IMU, Pose, Kompass, Kalibrierung | unverändert übernommen (`src/imu`, `src/layout`) |

Der Kamera-Code (`mac/src/view_math.cpp`) ist eine exakte Nachbildung von
`src/render/camera.cpp` ohne DirectXMath; `view_math_selftest` prüft das.

## Noch nicht portiert

Layout-Editor, Einrichtungsassistent mit Anzeige in der Brille, Dimmen /
Nachtfarbe, Cursor-Heimholen, Sitzungs-Log-Archiv.
