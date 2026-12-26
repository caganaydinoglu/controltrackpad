import AppKit
import CoreGraphics

/// Tracks the trigger key (Control) and creates the session event tap.
///
/// While Control is held:
///  - mouse events coming from the built-in trackpad are suppressed (no cursor
///    movement, no clicks);
///  - an external mouse keeps working normally (its deviceType is not
///    `.mouseTrackpad` / `.mousePointer`).
///
/// All callbacks fire on the main thread.
final class EventTapController {
    var onTriggerDown: (() -> Void)?
    var onTriggerUp: (() -> Void)?
    /// Control held down and taps still work.
    var isControlHeld: Bool { controlDown }

    /// Set to false when the tap is disabled at runtime; mouse events then pass through.
    private(set) var suppressionActive = true

    private var tap: UnsafeMutablePointer<CGEventTap>?
    private var tapSource: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var controlDown = false
    private var observedTrigger: CGKeyCode = .controlL

    // Strong self-reference while the C tap callback is alive.
    private static var retained: [ObjectIdentifier: EventTapController] = [:]

    /// Installs the event tap. Call once at startup; it must exist before the
    /// Control key is observed. Returns false when Accessibility is missing.
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.mouseMoved.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.rightMouseUp.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
            | (1 << CGEventType.otherMouseUp.rawValue)
            | (1 << CGEventType.scrollWheel.rawValue)

        let selfPtr = Unmanaged.passRetained(self).toOpaque()
        Self.retained[ObjectIdentifier(self)] = self

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<EventTapController>.fromOpaque(refcon).takeUnretainedValue()
                return controller.handle(type: type, event: event)
            },
            userInfo: selfPtr
        ) else { return false }

        tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        runLoopSource = tapSource
        self.tap = tap
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tapSource = nil
        runLoopSource = nil
        tap = nil
        controlDown = false
    }

    /// Re-point trigger tracking when the user changes the trigger key.
    /// `keyCode` is nil for "Off" (feature stays armed on Control only as fallback).
    func setTrigger(keyCode: CGKeyCode?) {
        guard let keyCode else { return }
        controlDown = false
        observedTrigger = keyCode
    }

    // MARK: - Tap callback

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            DispatchQueue.main.async { [weak self] in self?.failControlState() }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            let keyCode = CGKeyCode(event.getIntegerValueField == 259 ? event.getIntegerValueField : event.getIntegerValueField)
            _ = keyCode // (keyCode not needed; we read the flags below)
            let flags = event.flags
            let held = flags.contains(.maskControl)
            if held && !controlDown {
                controlDown = true
                suppressionActive = true
                DispatchQueue.main.async { [weak self] in self?.onTriggerDown?() }
            } else if !held && controlDown {
                controlDown = false
                DispatchQueue.main.async { [weak self] in self?.onTriggerUp?() }
            }
            return Unmanaged.passUnretained(event)
        }

        // Mouse events: suppress only while the trigger is held and only for
        // trackpad-originated events.
        if controlDown, suppressionActive {
            let src = event.source
            let typeRaw = src.map { Int64(CGEventSourceGetDeviceType($0).rawValue) } ?? -1
            // deviceType 1 = kCGMouseDeviceTrackpad(1)? Use event field fallback below.
            if isTrackpadSource(event, sourceType: typeRaw) {
                return nil // swallow the event
            }
        }
        return Unmanaged.passUnretained(event)
    }

    /// Trackpad detection: prefer the private-but-stable source device type;
    /// fall back to accepting mouse events without a source device
    /// (injected/coalesced trackpad moves often have none).
    private func isTrackpadSource(_ event: CGEvent, sourceType: Int64) -> Bool {
        switch sourceType {
        case 0: // no separate device (built-in trackpad / injected)
            return true
        case 1: // external mouse -> keep
            return false
        default:
            return false
        }
    }

    /// After the tap was silently disabled we cannot trust key state.
    private func failControlState() {
        let flags = NSEvent.modifierFlags
        let held = flags.contains(.control)
        if controlDown && !held {
            controlDown = false
            onTriggerUp?()
        } else if !controlDown && held {
            controlDown = true
            onTriggerDown?()
        }
    }
}
