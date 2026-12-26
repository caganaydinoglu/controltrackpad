//
//  BrightnessController.swift
//
//  Display brightness control.
//
//  Apple exposes brightness through two routes, neither of which is a
//  stable public Swift API on macOS 13:
//
//  1. The private `DisplayServices` framework
//     (/System/Library/PrivateFrameworks/DisplayServices.framework):
//     `DisplayServicesGetBrightness` / `DisplayServicesSetBrightness`,
//     keyed by a CGDirectDisplayID. This has worked on every macOS release
//     since 10.6 and is what the keyboard brightness keys drive.
//  2. `CGDisplaySetDisplayBrightness` / `CGDisplayCopyDisplayBrightness`,
//     newly public in macOS 15. On macOS 13/14 the symbols may or may not
//     exist in CoreGraphics, and a direct Swift call would fail to compile
//     against the macOS 13 SDK, so we resolve them lazily with dlsym and
//     gate on the running OS version.
//
//  Everything is resolved at runtime (dlopen/dlsym), so the binary never
//  hard-links a private framework and degrades gracefully when nothing is
//  available (e.g. a Mac mini with a display whose firmware blocks writes).
//

import Foundation
import CoreGraphics
import AppKit
import os.log

/// Reads and writes the brightness of the built-in (or main) display.
///
/// All public members are main-thread only.
final class BrightnessController {

    static let shared = BrightnessController()

    private let log = Logger(subsystem: "com.controltrackpad.app", category: "BrightnessController")

    /// Posted after the brightness value changes.
    static let didChangeNotification = Notification.Name("ControlTrackpad.brightnessDidChange")

    /// Raw brightness, already normalized to 0...1 on both code paths.
    private(set) var brightness: Float = -1

    /// True when at least one brightness backend resolved successfully and
    /// the target display accepted a read. Cached after the first probe.
    private(set) var isSupported: Bool?

    // MARK: - dlsym'd function types

    // DisplayServices (private): Boolean DisplayServicesGetBrightness(CGDirectDisplayID, float *)
    private typealias GetBrightnessFN = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    // Boolean DisplayServicesSetBrightness(CGDirectDisplayID, float)
    private typealias SetBrightnessFN = @convention(c) (UInt32, Float) -> Int32
    // CGDisplaySetDisplayBrightness (public on macOS 15+):
    // CFDictionary *CGDisplaySetDisplayBrightness(CGDirectDisplayID, CFDictionaryRef, CFErrorRef *)
    // We call it with a {"CGDisplayBrightness": value} dictionary.
    private typealias CGSetBrightnessFN = @convention(c) (
        UInt32, CFDictionary, UnsafeMutablePointer<Unmanaged<CFError>?>?
    ) -> Unmanaged<CFDictionary>?

    private let displayServicesGet: GetBrightnessFN?
    private let displayServicesSet: SetBrightnessFN?
    private let cgSetBrightness: CGSetBrightnessFN?

    private init() {
        displayServicesGet = BrightnessController.loadDisplayServicesSymbol("DisplayServicesGetBrightness")
        displayServicesSet = BrightnessController.loadDisplayServicesSymbol("DisplayServicesSetBrightness")

        // Resolve the macOS 15 CoreGraphics entry point without linking it.
        // dlopen(nil) hands back the already-loaded default namespace, i.e.
        // the CoreGraphics the process is using; the symbol is simply absent
        // on older systems, where dlsym returns nil.
        cgSetBrightness = dlopen(nil, RTLD_NOW).flatMap { handle in
            dlsym(handle, "CGDisplaySetDisplayBrightness").map { ptr in
                unsafeBitCast(ptr, to: CGSetBrightnessFN.self)
            }
        }

        refresh()
    }

    private static func loadDisplayServicesSymbol<T>(_ name: String) -> T? {
        // RTLD_NOLOAD first: the framework is usually already resident in
        // every GUI process; fall back to a real dlopen otherwise.
        var handle = dlopen(
            "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
            RTLD_LAZY | RTLD_NOLOAD
        )
        if handle == nil {
            handle = dlopen(
                "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                RTLD_LAZY
            )
        }
        guard let handle, let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }

    // MARK: - Target display

    /// The display to drive: prefer the built-in panel, else the main display.
    /// On Macs without a built-in display, external panels generally reject
    /// writes and `isSupported` settles to false.
    private var targetDisplay: CGDirectDisplayID {
        if CGDisplayIsBuiltin(CGMainDisplayID()) != 0 {
            return CGMainDisplayID()
        }
        // Scan the online displays for the first built-in one.
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return CGMainDisplayID()
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return CGMainDisplayID()
        }
        for id in ids where CGDisplayIsBuiltin(id) != 0 {
            return id
        }
        return CGMainDisplayID()
    }

    // MARK: - Public API

    /// Re-reads the current brightness from hardware. Returns false when no
    /// backend is available.
    @discardableResult
    func refresh() -> Bool {
        let id = targetDisplay
        if let get = displayServicesGet {
            var value: Float = 0
            // DisplayServices returns a Boolean (Obj-C BOOL, 32-bit here)
            // indicating whether the read succeeded.
            if get(id, &value) != 0 {
                brightness = min(max(value, 0), 1)
                isSupported = true
                return true
            }
        }
        // macOS 15+: the getter half of the public CG API.
        if cgSetBrightness != nil,
           processIsAtLeastMacOS15(),
           let value = cgCopyBrightness(id) {
            brightness = min(max(value, 0), 1)
            isSupported = true
            return true
        }
        isSupported = false
        return false
    }

    /// Writes a normalized brightness (clamped to 0...1). Returns the value
    /// actually applied, or nil when brightness control is unsupported.
    @discardableResult
    func setBrightness(_ value: Float) -> Float? {
        let clamped = min(max(value, 0), 1)
        let id = targetDisplay

        if let set = displayServicesSet {
            if set(id, clamped) != 0 {
                apply(clamped)
                return clamped
            }
        }

        if let cgSet = cgSetBrightness, processIsAtLeastMacOS15() {
            // The "CGDisplayBrightness" key constant only exists in the
            // macOS 15 SDK, so use the literal string.
            let dict: CFDictionary = ["CGDisplayBrightness": NSNumber(value: clamped)] as NSDictionary
            var error: Unmanaged<CFError>?
            let result = cgSet(id, dict, &error)
            if result != nil {
                apply(clamped)
                return clamped
            }
            if let error = error?.takeRetainedValue() {
                log.error("CGDisplaySetDisplayBrightness failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        isSupported = false
        return nil
    }

    /// Moves brightness by `delta` (in 0...1 units).
    @discardableResult
    func changeBrightness(by delta: Float) -> Float? {
        let base = brightness >= 0 ? brightness : (refresh() ? brightness : 0.5)
        return setBrightness(base + delta)
    }

    /// Whether the user can control brightness right now. Cached: the first
    /// call probes the hardware, later calls reuse the answer.
    func supportsBrightness() -> Bool {
        if let cached = isSupported { return cached }
        return refresh()
    }

    // MARK: - Internals

    private func apply(_ value: Float) {
        brightness = value
        isSupported = true
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// Reads brightness through the macOS 15 public getter via dlsym so we
    /// keep compiling against the macOS 13 SDK.
    private func cgCopyBrightness(_ id: CGDirectDisplayID) -> Float? {
        typealias CopyFN = @convention(c) (UInt32, UnsafeMutablePointer<Unmanaged<CFError>?>?)
            -> Unmanaged<CFDictionary>?
        guard let handle = dlopen(nil, RTLD_NOW),
              let sym = dlsym(handle, "CGDisplayCopyDisplayBrightness") else { return nil }
        let fn = unsafeBitCast(sym, to: CopyFN.self)
        var error: Unmanaged<CFError>?
        guard let dict = fn(id, &error)?.takeRetainedValue() as? [String: Any],
              let number = dict["CGDisplayBrightness"] as? NSNumber else { return nil }
        return number.floatValue
    }

    private func processIsAtLeastMacOS15() -> Bool {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.majorVersion >= 15
    }
}
