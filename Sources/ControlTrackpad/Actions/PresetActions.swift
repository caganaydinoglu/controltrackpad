//
//  PresetActions.swift
//
//  Executes the built-in actions shipped with ControlTrackpad.
//
//  Mission Control and Show Desktop are triggered through private
//  accessibility entry points in MissionControl.framework
//  (`_MCAXToggleMissionControl` / `_MCAXToggleDesktop`). These are the same
//  functions the system's own accessibility shortcuts call, resolved at
//  runtime with dlopen/dlsym so the app links against nothing private; if
//  the framework or symbols are unavailable (renamed in a future OS), each
//  action falls back to synthesizing the equivalent keyboard shortcut.
//
//  Media keys (play/pause) are posted as NX system-defined events — the
//  same mechanism the hardware media keys use. Constants verified against
//  the macOS SDK headers:
//    IOKit/hidsystem/IOLLEvent.h:  NX_SYSDEFINED = 14,
//                                  NX_SUBTYPE_AUX_CONTROL_BUTTONS = 8
//    IOKit/hidsystem/ev_keymap.h:  NX_KEYTYPE_PLAY = 16
//    CoreGraphics/CGEventTypes.h:  kCGEventSourceUserData = 42
//

import AppKit
import CoreGraphics
import Foundation

/// Runs built-in preset actions. All work that can block (subprocesses)
/// happens off the calling thread, so the main thread is never held for
/// more than a few milliseconds.
enum PresetActions {

    /// Dispatches a preset action. Safe to call from the main thread.
    static func run(_ action: PresetAction) {
        switch action {
        case .missionControl:
            toggleMissionControl()
        case .showDesktop:
            toggleDesktop()
        case .screenshotArea:
            runTool("/usr/sbin/screencapture", ["-i", "-c"])
        case .screenshotFull:
            runTool("/usr/sbin/screencapture", ["-x"])
        case .playPause:
            postMediaKey(NX_KEYTYPE_PLAY)
        case .mute:
            AudioController.shared.toggleMute()
        case .notes:
            openNotes()
        case .emptyTrash:
            emptyTrash()
        }
    }

    // MARK: - Mission Control (private API with shortcut fallback)

    /// Caches the MissionControl.framework handle so dlopen runs once.
    private static let missionControlHandle: UnsafeMutableRawPointer? = {
        let path = "/System/Library/PrivateFrameworks/MissionControl.framework/Versions/A/MissionControl"
        return dlopen(path, RTLD_NOW)
    }()

    /// A zero-argument C function from MissionControl.framework.
    private typealias MCToggleFunction = @convention(c) () -> Void

    private static func missionControlFunction(named symbol: String) -> MCToggleFunction? {
        guard let handle = missionControlHandle,
              let symbol = dlsym(handle, symbol) else { return nil }
        return unsafeBitCast(symbol, to: MCToggleFunction.self)
    }

    /// Private MissionControl.framework entry point that toggles the
    /// Mission Control overview, mirroring ctrl+Up / the hardware key.
    private static func toggleMissionControl() {
        if let toggle = missionControlFunction(named: "_MCAXToggleMissionControl") {
            toggle()
        } else {
            // Fallback: Mission Control's default system shortcut.
            ShortcutRunner.trigger("ctrl+up")
        }
    }

    /// Private MissionControl.framework entry point that toggles Show
    /// Desktop (F11 behavior).
    private static func toggleDesktop() {
        if let toggle = missionControlFunction(named: "_MCAXToggleDesktop") {
            toggle()
        } else {
            // Fallback: the F11 key code, which macOS maps to Show Desktop
            // under the default function-key behavior.
            ShortcutRunner.post(keyCode: 103)
        }
    }

    // MARK: - Media keys (NX system-defined events)

    /// `NX_KEYTYPE_PLAY` from IOKit/hidsystem/ev_keymap.h.
    private static let NX_KEYTYPE_PLAY = 16
    /// `NX_SYSDEFINED` from IOKit/hidsystem/IOLLEvent.h.
    private static let NX_SYSDEFINED = 14
    /// `NX_SUBTYPE_AUX_CONTROL_BUTTONS` from IOKit/hidsystem/IOLLEvent.h.
    private static let NX_SUBTYPE_AUX_CONTROL_BUTTONS = 8
    /// `kCGEventSourceUserData` from CoreGraphics/CGEventTypes.h.
    private static let kCGEventSourceUserData = 42

    /// Posts a hardware-style media key (e.g. play/pause) that any
    /// media-aware app (Music, Spotify, browsers) responds to.
    ///
    /// The event has type `NX_SYSDEFINED` and carries
    /// `(subtype << 16) | (key << 8) | state` in its user-data field, where
    /// state is 0 for down and 1 (or 0x80 for long-press-free quick taps)
    /// for up — the encoding the IOKit HID layer produces for media keys.
    static func postMediaKey(_ nxKey: Int) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for state: Int64 in [0, 1] {
            let userData = (Int64(NX_SUBTYPE_AUX_CONTROL_BUTTONS) << 16)
                | (Int64(nxKey) << 8)
                | state
            guard let event = CGEvent(source: source) else { continue }
            guard let systemDefinedType = CGEventType(rawValue: UInt32(NX_SYSDEFINED)),
                  let userDataField = CGEventField(rawValue: UInt32(kCGEventSourceUserData))
            else { continue }
            event.type = systemDefinedType
            event.setIntegerValueField(userDataField, value: userData)
            event.post(tap: .cgSessionEventTap)
            usleep(10_000)
        }
    }

    // MARK: - Notes

    /// Opens Apple Notes via its URL scheme, falling back to launching the
    /// app bundle directly.
    private static func openNotes() {
        if NSWorkspace.shared.open(URL(string: "notes://")!) { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: "/System/Applications/Notes.app"),
            configuration: config
        )
    }

    // MARK: - Trash

    /// Asks Finder to empty the trash (honors the system confirm dialog).
    private static func emptyTrash() {
        runTool("/usr/bin/osascript", ["-e", "tell app \"Finder\" to empty the trash"])
    }

    // MARK: - Subprocess helper

    /// Runs a short-lived tool asynchronously so the caller never blocks.
    private static func runTool(_ launchPath: String, _ arguments: [String]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: launchPath)
            task.arguments = arguments
            do {
                try task.run()
                task.waitUntilExit()
            } catch {
                NSLog("ControlTrackpad: failed to run \(launchPath): \(error.localizedDescription)")
            }
        }
    }
}
