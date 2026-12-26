import Foundation
import CoreGraphics
import os.log

/// Reads and writes the brightness of the main display.
///
/// macOS has no public brightness API, so this walks the same three steps the
/// well-known open-source menu-bar dimmers use, from most to least capable:
///
///  1. **DisplayServices** (private, stable for many years):
///     `DisplayServicesGetBrightness` / `DisplayServicesSetBrightness`, taken
///     with `dlopen`/`dlsym` so the app links against no private timestamps and
///     degrades gracefully if Apple ever removes the framework.
///  2. **`CGDisplaySetDisplayBrightness`** (public but macOS 15+ only): also
///     resolved with `dlsym` and gated on the running OS version, so one binary
///     typechecks and runs on macOS 13.
///  3. Otherwise `isSupported` is false and callers should hide the feature
///     (e.g. a Mac mini driving a display with DDC-only control).
///
/// All members are main-thread only, like the rest of the action layer.
final class BrightnessController {

    static let shared = BrightnessController()

    /// Posted whenever brightness may have changed. `object` is nil.
    static let didChangeNotification = Notification.Name("BrightnessController.didChange")

    private let log = Logger(subsystem: "com.controltrackpad.app", category: "brightness")

    /// Brightness of the main display, 0...1 (0 when unsupported/unreadable).
    private(set) var brightness: Float = 0
    /// Whether any brightness path exists on this Mac. Cached; probing is
    /// cheap but never needs to happen more than once per launch.
    private(set) var isSupported: Bool = false

    private var probed = false
    /// The display id the brightness API works with. macOS convention: the
    /// built-in panel, else the main display.
    private var displayID: CGDirectDisplayID = 0

    private init() {}

    // MARK: - Public API

    /// Probes support (once) and reads the current brightness.
    func refresh() {
        probeIfNeeded()
        guard isSupported else { brightness = 0; return }
        brightness = readRaw() ?? brightness
    }

    /// Set brightness to `value` (clamped to 0...1). No-op when unsupported.
    func setBrightness(_ value: Float) {
        probeIfNeeded()
        guard isSupported else { return }
        let clamped = min(max(value, 0), 1)
        guard writeRaw(clamped) else {
            log.error("setBrightness(\(clamped)) failed")
            return
        }
        brightness = clamped
        postChange()
    }

    /// Nudge brightness by `delta` (e.g. ±0.02 per gesture tick) and return
    /// the new clamped value.
    @discardableResult
    func changeBrightness(by delta: Float) -> Float {
        probeIfNeeded()
        guard isSupported else { return brightness }
        setBrightness(brightness + delta)
        return brightness
    }

    // MARK: - Backend selection

    private enum Backend {
        case none
        case displayServices
        case coreGraphics15
    }

    private var backend: Backend = .none

    private func probeIfNeeded() {
        guard !probed else { return }
        probed = true
        displayID = Self.targetDisplay()

        if Self.displayServicesSet != nil {
            backend = .displayServices
        } else if Self.coreGraphicsSet != nil {
            backend = .coreGraphics15
        } else {
            backend = .none
            log.info("no brightness backend available")
        }
        isSupported = backend != .none
        if isSupported {
            brightness = readRaw() ?? 0
        }
    }

    /// Prefer the built-in panel (laptops), fall back to the main display.
    /// DisplayServices indexes by CGDirectDisplayID and behaves best for the
    /// integrated display; external displays may answer too (or no-op).
    private static func targetDisplay() -> CGDirectDisplayID {
        var displays = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(8, &displays, &count) == .success, count > 0 else {
            return CGMainDisplayID()
        }
        for id in displays.prefix(Int(count)) where CGDisplayIsBuiltin(id) != 0 {
            return id
        }
        return CGMainDisplayID()
    }

    // MARK: - Raw get/set through the selected backend

    private func readRaw() -> Float? {
        switch backend {
        case .none:
            return nil
        case .displayServices:
            guard let fn = Self.displayServicesGet else { return nil }
            var value: Float = 0
            let err = fn(displayID, &value)
            guard err == 0 else { return nil }
            return min(max(value, 0), 1)
        case .coreGraphics15:
            guard let copy = Self.coreGraphicsCopy else { return nil }
            guard let unmanaged = copy(displayID) else { return nil }
            let value = unmanaged.takeRetainedValue() as NSNumber
            return min(max(value.floatValue, 0), 1)
        }
    }

    private func writeRaw(_ value: Float) -> Bool {
        switch backend {
        case .none:
            return false
        case .displayServices:
            guard let fn = Self.displayServicesSet else { return false }
            return fn(displayID, value) == 0
        case .coreGraphics15:
            guard let fn = Self.coreGraphicsSet else { return false }
            let number = NSNumber(value: value)
            return fn(displayID, number) == 0
        }
    }

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    // MARK: - Dynamically resolved functions
    //
    // Every pointer below is resolved lazily with dlsym. Function-type casts
    // happen once at resolution time; calling through them is a normal C call.

    /// `kern_return_t DisplayServicesGetBrightness(CGDirectDisplayID, float *)`
    private static let displayServicesGet: ((CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                                  RTLD_NOW),
              let sym = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        typealias Fn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        return unsafeBitCast(sym, to: Fn.self)
    }()

    /// `kern_return_t DisplayServicesSetBrightness(CGDirectDisplayID, float)`
    private static let displayServicesSet: ((CGDirectDisplayID, Float) -> Int32)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                                  RTLD_NOW),
              let sym = dlsym(handle, "DisplayServicesSetBrightness") else { return nil }
        typealias Fn = @convention(c) (CGDirectDisplayID, Float) -> Int32
        return unsafeBitCast(sym, to: Fn.self)
    }()

    /// macOS 15 public API, resolved by name so the binary also loads on 13.
    /// `CGError CGDisplaySetDisplayBrightness(CGDirectDisplayID, CGFloat)` —
    /// note the value parameter is a real number, not the deprecated unit type.
    private static let coreGraphicsSet: ((CGDirectDisplayID, NSNumber) -> Int32)? = {
        // Availability gate: the symbol exists only on macOS 15+; on older
        // systems dlsym simply fails and we fall through to .none.
        let os = ProcessInfo.processInfo.operatingSystemVersion
        guard os.majorVersion >= 15 else { return nil }
        guard let sym = dlsym(dlopen(nil, RTLD_NOW), "CGDisplaySetDisplayBrightness") else { return nil }
        typealias Fn = @convention(c) (CGDirectDisplayID, NSNumber) -> Int32
        return unsafeBitCast(sym, to: Fn.self)
    }()

    /// `CFNumberRef _Nullable CGDisplayCopyDisplayBrightness(CGDirectDisplayID)` (macOS 15+).
    private static let coreGraphicsCopy: ((CGDirectDisplayID) -> Unmanaged<NSNumber>?)? = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        guard os.majorVersion >= 15 else { return nil }
        guard let sym = dlsym(dlopen(nil, RTLD_NOW), "CGDisplayCopyDisplayBrightness") else { return nil }
        typealias Fn = @convention(c) (CGDirectDisplayID) -> Unmanaged<NSNumber>?
        return unsafeBitCast(sym, to: Fn.self)
    }()
}
