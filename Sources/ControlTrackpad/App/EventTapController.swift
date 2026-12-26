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

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var controlDown = false
    /// nil = any Control key; otherwise the specific left/right Control key code.
    private var triggerKeyCode: CGKeyCode?

    // Strong self-reference while the C tap callback is alive.
    private static var retained: [ObjectIdentifier: EventTapController] = [:]

    /// Stops every live tap (used by FailSafe on sleep / terminate / signal).
    static func shutdownAll() {
        let live = Array(retained.values)
        retained.removeAll()
        for controller in live { controller.stop() }
    }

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
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.rightMouseDragged.rawValue)
            | (1 << CGEventType.otherMouseDragged.rawValue)
            | (1 << CGEventType.scrollWheel.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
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
        ) else {
            Self.retained.removeValue(forKey: ObjectIdentifier(self))
            return false
        }

        self.tap = tap
        if let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) {
            runLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        runLoopSource = nil
        tap = nil
        let wasDown = controlDown
        controlDown = false
        Self.retained.removeValue(forKey: ObjectIdentifier(self))
        if wasDown { onTriggerUp?() }
    }

    /// Re-point trigger tracking when the user changes the trigger key.
    /// `nil` = any Control key; otherwise only that Control key (left 59 / right 60).
    func setTrigger(keyCode: CGKeyCode?) {
        triggerKeyCode = keyCode
        let wasDown = controlDown
        controlDown = false
        if wasDown { onTriggerUp?() }
    }

    // MARK: - Tap callback

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            DispatchQueue.main.async { [weak self] in self?.failControlState() }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            let flags = event.flags
            let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            let held: Bool
            if let triggerKeyCode {
                // Ignore flagsChanged for unrelated modifiers (shift, cmd, the
                // other Control key) while tracking a specific Control key.
                if keyCode == triggerKeyCode {
                    held = flags.contains(.maskControl)
                } else {
                    held = controlDown
                }
            } else {
                held = flags.contains(.maskControl)
            }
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

        // Mouse events: suppress only while the trigger is held, and only
        // while a finger is on the built-in trackpad (wired by MainController),
        // so an external mouse keeps working.
        if controlDown, suppressionActive, isMouseEvent(type), shouldSuppressMouseEvents() {
            return nil // swallow the event
        }
        return Unmanaged.passUnretained(event)
    }

    private func isMouseEvent(_ type: CGEventType) -> Bool {
        switch type {
        case .mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
             .otherMouseDragged, .scrollWheel:
            return true
        default:
            return false
        }
    }

    /// After the tap was silently disabled we cannot trust key state.
    private func failControlState() {
        let flags = NSEvent.modifierFlags
        // When tracking one specific Control key we cannot tell which key is
        // down from flags alone; dropping to "not held" is the safe choice.
        let held = triggerKeyCode == nil && flags.contains(.control)
        if controlDown && !held {
            controlDown = false
            onTriggerUp?()
        } else if !controlDown && held {
            controlDown = true
            onTriggerDown?()
        }
    }
}
