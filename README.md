# ControlTrackpad

Turn the built-in MacBook trackpad into a multi-zone control surface while you hold **Control (⌃)**. A menu-bar utility for macOS 13+, built with Swift, SwiftUI and AppKit.

> **Private API & distribution warning**
> ControlTrackpad reads raw per-finger data through Apple's private `MultitouchSupport.framework` (`dlopen` at runtime) and uses private `DisplayServices` APIs for brightness on Apple Silicon. It is therefore **not eligible for the Mac App Store** and must be built and signed locally. These private interfaces are unsupported and may change in future macOS releases.

## Features

- **Right edge** — drag vertically to change output volume (CoreAudio), with a live meter HUD.
- **Left edge** — drag vertically to change display brightness (private DisplayServices with CoreGraphics fallback).
- **Top edge** — 5-slot shortcut bar: hover to preview a slot, dwell briefly to run its action (apps, shortcuts, shell commands, presets).
- **Bottom edge** — drag horizontally to seek media (hardware fast-forward / rewind keys).
- **Center** — draw `$1 Unistroke` gestures: built-in shapes (circle, check, V, L) plus your own recorded shapes bound to any action.
- **Cursor suppression** — while Control is held and a finger is on the trackpad, trackpad cursor movement and clicks are swallowed by an event tap; an external mouse keeps working.
- **Fail-safe** — every exit path (Control release, sleep, terminate, SIGINT/SIGTERM/SIGHUP) restores the pointer and resets state; the feature has a master on/off switch.
- **Zone guide overlay & HUD** — toggleable on-screen pads showing active zones, slot chips, live stroke trail and value meters.
- **Onboarding** — Accessibility and Input Monitoring status in Settings with deep links to System Settings.
- **No Dock icon** — runs as an accessory (`LSUIElement`) with a menu-bar status item.

## Requirements

- macOS 13 or newer (Apple Silicon or Intel; brightness control on Apple Silicon uses private DisplayServices).
- A built-in multi-touch trackpad.
- **Accessibility** permission (event tap & synthesized events).
- **Input Monitoring** permission (raw trackpad data via MultitouchSupport).
- Xcode Command Line Tools (Swift 5.9+). No third-party dependencies.

## Build & Run

```bash
Scripts/build-app.sh          # builds release and assembles build/ControlTrackpad.app
open build/ControlTrackpad.app
```

Or run straight from Swift Package Manager:

```bash
swift build -c release
```

Build artifacts are placed in `~/Library/Caches/ControlTrackpad-build` (override with `CONTROLTRACKPAD_SCRATCH`), keeping the repository clean.

### Permissions

1. On first launch, grant **Accessibility** in System Settings → Privacy & Security → Accessibility (the app opens the prompt / deep link).
2. Grant **Input Monitoring** in System Settings → Privacy & Security → Input Monitoring. Raw trackpad devices only appear after this grant; restart the app if needed (Settings → Permissions → *Restart ControlTrackpad*).

> **Ad-hoc signature caveat:** the build script signs the bundle ad-hoc (`codesign --sign -`). macOS treats every rebuilt binary as a new app, so permissions must be re-granted after each rebuild unless you sign with a stable Developer ID / local certificate.

## Usage

Hold **Control** (left, right, or either — configurable in Settings) and touch the trackpad:

| Area | Action |
| --- | --- |
| Left edge | Brightness (drag up = brighter) |
| Right edge | Volume (drag up = louder) |
| Top edge | Shortcut bar: hover a slot to preview, dwell to run |
| Bottom edge | Media seek (drag left/right) |
| Center | Draw a shape gesture |

Release Control or lift your fingers to end the session. All thresholds, feature toggles, top-bar slots and custom gesture shapes are editable in **Settings…** from the menu-bar item.

## Architecture

```
Sources/ControlTrackpad/
  main.swift                 manual NSApplication bootstrap
  App/                       AppDelegate, MainController, EventTapController, FailSafe
  Input/                     MultitouchReader (private framework), TrackpadProbe
  Gestures/                  ControlPadController (zone engine), GestureClassifier, Unistroke, ControlMode
  Actions/                   ActionRouter, PresetActions, AudioController, BrightnessController, ShortcutRunner
  Settings/                  AppSettings + SwiftUI settings tabs and window
  UI/                        HUD (NSPanel) and GuideOverlay (full-screen overlay)
  Permissions/               PermissionManager
Resources/Info.plist         LSUIElement bundle metadata
Resources/AppIcon.icns       app icon (generated from Resources/ControlTrackpadLogo.jpeg)
Scripts/build-app.sh         build + .app assembly + ad-hoc signing
Scripts/make-icon.sh         regenerates AppIcon.icns from the logo with a rounded mask
```

- Coordinates are normalized `0...1` with **y pointing up** everywhere (touch samples, zones, overlay, recorder).
- `ControlPadController` consumes normalized frames from `MTReader.onTouches` and dispatches through `ActionRouter`; it never executes actions directly.
- `CGEvent.tapCreate` suppresses mouse events only while Control is down (`shouldSuppressMouseEvents()` returns `ControlPadController.trackpadFingerActive`), so an external mouse is unaffected when the trackpad is idle.

## License

MIT — see [LICENSE](LICENSE).
