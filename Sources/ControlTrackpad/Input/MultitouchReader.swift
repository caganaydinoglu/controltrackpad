import Foundation
import CoreMedia

// MARK: - Debug logging

/// Debug logging gate. Enabled by setting the environment variable
/// `CONTROLTRACKPAD_DEBUG` to a non-empty, non-"0" value.
private let ctDebugEnabled: Bool = {
    guard let value = ProcessInfo.processInfo.environment["CONTROLTRACKPAD_DEBUG"] else { return false }
    return !value.isEmpty && value != "0"
}()

/// Minimal internal logger for the Input subsystem. Writes to stderr only when
/// `CONTROLTRACKPAD_DEBUG` is set. Declared file-private on purpose so other
/// modules are free to define their own logging helper without collisions.
private func ct_log(_ message: String) {
    guard ctDebugEnabled else { return }
    FileHandle.standardError.write(Data("[ControlTrackpad][Input] \(message)\n".utf8))
}

// MARK: - MultitouchSupport private API bindings
//
// ⚠️⚠️ PRIVATE / UNDOCUMENTED API WARNING ⚠️⚠️
//
// The declarations below bind to Apple's *undocumented* MultitouchSupport
// framework. None of this is a public API: the symbols and struct layouts are
// undocumented and can (and have) changed between macOS versions. The
// framework is deliberately NEVER linked at build time — there are no linker
// flags for it anywhere in this project. Everything is loaded lazily and
// dynamically with `dlopen` / `dlsym` at runtime, and every entry point is
// treated as optional so the app degrades gracefully (the trackpad simply
// reports itself as absent) on systems where anything is missing.
//
// The struct definitions below are copied *verbatim* from the MIT-licensed
// mhuusko5/M5MultitouchSupport package
// (https://github.com/mhuusko5/M5MultitouchSupport), which has validated the
// ABI across macOS versions. Field order and types are load-bearing: they
// must match the binary layout the framework produces byte-for-byte.
//
// Unit notes for the touch geometry (all values are unitless except time):
//  - `position` is normalized against the digitizer's major axis: x ∈ [0, 1]
//    left→right, y ∈ [0, 1] BOTTOM→top (the framework's y-axis points up, so
//    we flip it when exposing `TouchSample`, where 1.0 means physical top).
//  - `size` / `majorAxis` / `minorAxis` are relative to the major axis;
//    `diameter` is in millimeters.
//  - `angle` / `absoluteAngle` are radians in [-π/2, π/2].
//  - Timestamps are `CMTime` values on the mach continuous clock.

/// Opaque per-device handle returned by `MTDeviceCreateList`.
typealias MTDeviceRef = Unmanaged<CFTypeRef>

/// State of a single touch contact in a frame.
enum MTTouchState: Int32 {
    /// Used as the initial state for touch points that don't exist yet.
    case makingTouch = 0
    /// Finger is on the surface.
    case touching = 1
    /// Finger is near the surface.
    case hoveringTouch = 2
    /// Used as the final state when the touch is completed; touch data is
    /// essentially invalid.
    case leavingTouch = 3
    /// Miscellaneous state that is rarely seen.
    case miscellaneous = 4
}

/// A normalized point on the trackpad surface.
struct MTPoint {
    var x: Float
    var y: Float
}

/// A position plus its velocity, expressed in the normalized coordinate space.
struct MTVector {
    var position: MTPoint
    var velocity: MTPoint
}

/// Cursor data returned by `MTCopyCurrentCursor` (included for ABI
/// completeness; not used by this module).
struct MTCursor {
    var frame: Int32
    var timestamp: CMTime
    var position: MTPoint
    var velocity: MTPoint
    var pressure: Float
    var size: Float
    var angle: Float
}

/// One contact (finger) reported in a multitouch frame.
struct MTTouch {
    /// A 64-bit field with 4 useful bytes. Lowest 2 bytes of the first 4 bytes
    /// seem to be some kind of serial. Highest 2 bytes of the first 4 bytes
    /// increment on rapid touch. Highest 4 bytes increment per touch(?) of
    /// unknown origin. In other words, lowest 2 bytes are the device serial.
    /// Rest is counting up. Useful for comparing old and new events, e.g.
    /// Apple's code detects a "same finger" across frames with this.
    var frame: Int32
    var timestamp: CMTime

    /// Path identifier: stable per-contact id *within* a device session.
    var path: UInt64
    /// State of the contact in this frame.
    var state: MTTouchState
    /// Finger ID. Consistent serial number tied to a finger, not sequential.
    var fingerID: UInt64
    /// Hand ID. There is probably only ever 1 hand in a frame with 2 hands
    /// possible.
    var handID: UInt64

    /// Normalized finger tip. Note: doesn't change with finger size(?).
    var normalizedVector: MTVector
    /// Raw (unnormalized) position and velocity.
    var vector: MTVector

    /// Weird Z value, defaults to zero. Might be a normalized z-axis value.
    var zAngle: Float

    /// Normalized size of the finger (?), range [0, 1].
    var size: Float
    /// Unclear. Float in the range [1, 15].
    var unknown1: Float
    /// Density(?), range [0, 1].
    var density: Float
    /// Unknown — seems to be a Float with values around 3.
    var unknown2: Float
    /// Unknown — seems to be a Float with values between 0 and 1.
    var unknown3: Float
    /// Unknown — seems to be a Float with values between 0 and 1.
    var unknown4: Float

    /// Unknown — seems to be a Float with values between -1 and 1.
    var angle: Float
    /// Published absolute orientation in the range [-π/2, π/2].
    var absoluteAngle: Float
    /// Major axis length (normalized, relative to the digitizer's major axis).
    var majorAxis: Float
    /// Minor axis length (normalized, relative to the digitizer's major axis).
    var minorAxis: Float
    /// Diameter in millimeters.
    var diameter: Float

    /// The ambiguous 64-bit value described above, kept for ABI completeness.
    var rawMajorAxisLength: UInt64?
    var rawMinorAxisLength: UInt64?
    var angleAcceleration: Float?
    var velocity: Float?
    var unknown5: Float?
    var unknown6: Float?
    var unknown7: Float?
}

// Function typedefs.
//
// NOTE: the touches pointer of the contact callback is declared as a raw
// pointer because current Swift compilers refuse `UnsafePointer<SwiftStruct>`
// inside `@convention(c)` signatures ("not representable in Objective-C").
// The C ABI is identical; the trampoline binds the memory to `MTTouch` before
// reading it.
typealias MTContactCallbackFunction = @convention(c) (
    _ device: MTDeviceRef?,
    _ frameNumber: Int32,
    _ numTouchPoints: Int32,
    _ numExpandedTouchPoints: Int32,
    _ timeStamp: CMTime,
    _ touches: UnsafeRawPointer?,
    _ refCon: UnsafeMutableRawPointer?
) -> Void

// Opaque pointer parameters (`MTDeviceRef` is itself an opaque pointer type)
// are written as `UnsafeMutableRawPointer!` in these typedefs so that dlsym
// bit-casts stay trivial and callers can pass handles without conversion.
private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
private typealias MTDeviceStartFn = @convention(c) (_ device: UnsafeMutableRawPointer!, _ mode: Int32) -> Int32
private typealias MTDeviceStopFn = @convention(c) (_ device: UnsafeMutableRawPointer!) -> Void
private typealias MTRegisterFn = @convention(c) (
    _ device: UnsafeMutableRawPointer!,
    _ refCon: UnsafeMutableRawPointer?,
    _ callback: MTContactCallbackFunction?
) -> Void
private typealias MTUnregisterFn = @convention(c) (
    _ device: UnsafeMutableRawPointer!,
    _ refCon: UnsafeMutableRawPointer?
) -> Void

// MARK: - TouchSample

/// A single finger sampled from the trackpad at one point in time.
struct TouchSample: Equatable {
    /// Normalized horizontal position, 0.0 = physical left edge, 1.0 = right.
    var x: Double
    /// Normalized vertical position, **y-flipped** relative to the private
    /// API: 0.0 = physical BOTTOM edge, 1.0 = physical TOP edge.
    var y: Double
    /// Stable identifier of the finger (the private API's `fingerID` when
    /// available, otherwise the per-contact `path` identifier). Same value
    /// across consecutive frames means the same finger.
    var fingerprint: Int
    /// Age of the touch in seconds: time elapsed since this fingerprint was
    /// first observed by the reader. 0 for a brand-new touch.
    var age: Double
}

// MARK: - MultitouchLibrary

/// Owns the single `dlopen` handle into MultitouchSupport and the lazily
/// resolved function pointers. This is the *only* place in the process that
/// loads the framework, so probes and the reader can never diverge between
/// two different views of the (private) world.
final class MultitouchLibrary {
    static let shared = MultitouchLibrary()

    private static let frameworkPath =
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/Versions/A/MultitouchSupport"

    /// Handle to the loaded framework, `nil` if `dlopen` failed or has not
    /// been attempted yet.
    private var handle: UnsafeMutableRawPointer?
    private var attemptedLoad = false

    // Lazily resolved entry points. `nil` means "absent" (or "not attempted
    // yet"), which callers must treat as "feature unavailable".
    private(set) var createList: MTDeviceCreateListFn?
    private(set) var deviceStart: MTDeviceStartFn?
    private(set) var deviceStop: MTDeviceStopFn?
    private(set) var registerCallback: MTRegisterFn?
    /// Optional per Apple's framework evolution; unregister support is
    /// best-effort.
    private(set) var unregisterCallback: MTUnregisterFn?

    /// Whether the framework could be loaded at all.
    var isAvailable: Bool { resolveHandle() != nil }

    private init() {}

    /// Loads the framework on first use (`RTLD_NOW` so a broken install
    /// fails fast and visibly rather than lazily at the first call).
    private func resolveHandle() -> UnsafeMutableRawPointer? {
        if attemptedLoad { return handle }
        attemptedLoad = true
        handle = dlopen(Self.frameworkPath, RTLD_NOW)
        if handle == nil {
            ct_log("dlopen failed for MultitouchSupport — trackpad will be reported as absent")
            return nil
        }
        ct_log("multitouch library loaded")
        createList = loadSymbol("MTDeviceCreateList")
        deviceStart = loadSymbol("MTDeviceStart")
        deviceStop = loadSymbol("MTDeviceStop")
        registerCallback = loadSymbol("MTRegisterContactFrameCallback")
        unregisterCallback = loadSymbol("MTUnregisterContactFrameCallback")
        if createList == nil || deviceStart == nil || deviceStop == nil || registerCallback == nil {
            ct_log("one or more required symbols missing (createList=\(createList != nil) "
                   + "start=\(deviceStart != nil) stop=\(deviceStop != nil) "
                   + "register=\(registerCallback != nil))")
        }
        return handle
    }

    /// Looks up a C symbol and rebinds it to the requested `@convention(c)`
    /// function type. Returns `nil` when the library or symbol is missing.
    private func loadSymbol<T>(_ name: String) -> T? {
        guard let handle, let sym = dlsym(handle, name) else { return nil }
        // `sym` is a `UnsafeMutableRawPointer` pointing at a function whose
        // ABI is described exactly by `T`, which is a non-optional
        // `@convention(c)` function type, so this cast is sound.
        return unsafeBitCast(sym, to: T.self)
    }

    /// Fresh device list from the framework, or `nil` when unavailable.
    /// The returned CFArray (and the opaque MTDeviceRefs inside it) are
    /// retained by the caller.
    func deviceList() -> CFArray? {
        guard let createList = resolveHandle() != nil ? createList : nil else { return nil }
        return createList()?.takeRetainedValue()
    }

    /// Number of multitouch devices currently visible to the framework.
    /// A list that stays empty is the documented symptom of missing Input
    /// Monitoring (ListenEvent) permission — or of there being no device.
    func deviceCount() -> Int {
        guard let list = deviceList() else { return 0 }
        return CFArrayGetCount(list)
    }
}

// MARK: - C trampoline

/// Non-capturing C-callable trampoline. The framework calls this with the
/// refCon we registered, which carries an unretained pointer to the
/// `MTReader` instance.
private let mtTouchTrampoline: MTContactCallbackFunction = { _, touchPointer, touchCount, context in
    guard let context else { return }
    let reader = Unmanaged<MTReader>.fromOpaque(context).takeUnretainedValue()
    reader.handleContactFrame(touchPointer: touchPointer, touchCount: touchCount)
}

// MARK: - MTReader

/// Reads raw multitouch frames from the built-in trackpad through the private
/// MultitouchSupport framework and republishes them as `TouchSample` arrays
/// on a dedicated serial queue.
///
/// Threading:
///  - The private framework invokes its callback on its own internal thread.
///    Samples are copied out of the C buffer immediately and dispatched to a
///    private serial queue (`dev.controltrackpad.multitouch`).
///  - `onTouches` is therefore always delivered off the main thread; consumers
///    must hop to main themselves if they touch UI.
///  - All mutable state is guarded by one `NSLock`.
final class MTReader {
    static let shared = MTReader()

    /// Called with the current set of fingers for every frame that contains
    /// at least one active touch. Always on the reader's serial queue.
    var onTouches: (([TouchSample]) -> Void)?

    /// True while at least one device has been started successfully.
    private(set) var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return _isActive
    }

    /// True when the framework loaded and at least one multitouch device was
    /// found. False on load failure or when the device list is empty (no
    /// trackpad, or Input Monitoring permission not yet granted).
    private(set) var devicePresent: Bool {
        lock.lock(); defer { lock.unlock() }
        return _devicePresent
    }

    private let lib = MultitouchLibrary.shared
    private let lock = NSLock()
    /// Serial queue the touches callback runs on. Kept alive for the process
    /// lifetime (singleton).
    private let queue = DispatchQueue(label: "dev.controltrackpad.multitouch")

    /// Retained so the opaque device refs stay valid for start/stop calls.
    private var deviceList: CFArray?
    private var devices: [MTDeviceRef] = []
    /// (device, context) pairs we registered, for symmetric unregistration.
    private var registrations: [(device: MTDeviceRef, context: UnsafeMutableRawPointer)] = []
    /// First-seen uptime (seconds since boot) per fingerprint, used for
    /// `TouchSample.age`.
    private var firstSeenUptime: [Int: Double] = [:]

    private init() {
        // One cheap list query at first use so `devicePresent` reflects
        // reality before anyone calls start(). A single query does not
        // trigger the permission prompt; repeated nudging is deliberately
        // confined to TrackpadProbe.
        _devicePresent = (lib.deviceCount() > 0)
        ct_log("initialized: framework=\(lib.isAvailable) devicePresent=\(_devicePresent)")
    }

    /// Number of devices visible through the SAME dlopen handle this class
    /// uses. `TrackpadProbe` goes through here so the process has exactly one
    /// MultitouchSupport load path.
    static func probeDeviceCount() -> Int {
        MultitouchLibrary.shared.deviceCount()
    }

    // MARK: Lifecycle

    /// Starts capturing on every discovered device. Idempotent; a harmless
    /// no-op when the framework is unavailable or no device is present.
    func start() {
        lock.lock()
        guard !_isActive else { lock.unlock(); return }
        guard lib.isAvailable else {
            lock.unlock()
            ct_log("start() skipped: framework unavailable")
            return
        }
        guard let list = lib.deviceList(), CFArrayGetCount(list) > 0 else {
            _devicePresent = false
            lock.unlock()
            ct_log("start() skipped: no device visible (missing permission?)")
            return
        }
        _devicePresent = true
        deviceList = list
        let count = CFArrayGetCount(list)
        var started = 0
        for i in 0..<count {
            guard let item = CFArrayGetValueAtIndex(list, i) else { continue }
            // The array holds +1-acked CFTypeRefs; re-taking an Unmanaged
            // handle for each element is the documented M5MultitouchSupport
            // idiom (the list itself keeps them alive).
            let device = Unmanaged<CFTypeRef>.fromOpaque(item).takeUnretainedValue()
            _ = device
            let deviceRef: MTDeviceRef = Unmanaged.passUnretained(device as CFTypeRef)
            devices.append(deviceRef)

            let context = Unmanaged.passUnretained(self).toOpaque()
            lib.registerCallback?(deviceRef.toOpaque(), context, mtTouchTrampoline)
            registrations.append((deviceRef, context))

            let status = lib.deviceStart?(deviceRef.toOpaque(), 0) ?? -1
            if status == 0 {
                started += 1
                ct_log("started on device 0x\(UInt(bitPattern: deviceRef.toOpaque()), radix: 16)")
            } else {
                ct_log("MTDeviceStart failed with status \(status)")
            }
        }
        _isActive = started > 0
        lock.unlock()
    }

    /// Stops capturing and unregisters callbacks. Idempotent.
    func stop() {
        lock.lock()
        guard _isActive else { lock.unlock(); return }
        for (device, context) in registrations {
            // Unregistration is optional (the symbol may be absent).
            lib.unregisterCallback?(device.toOpaque(), context)
        }
        registrations.removeAll()
        for device in devices {
            lib.deviceStop?(device.toOpaque())
        }
        devices.removeAll()
        deviceList = nil
        firstSeenUptime.removeAll()
        _isActive = false
        lock.unlock()
        ct_log("stopped")
    }

    // MARK: Frame handling

    /// Called from the C trampoline on the framework's own thread.
    /// `touches` points into the framework's buffer and is only valid for the
    /// duration of this call, so everything is copied out immediately.
    fileprivate func handleContactFrame(touchPointer: UnsafeRawPointer?, touchCount: Int32) {
        guard touchCount > 0, let base = touchPointer?.assumingMemoryBound(to: MTTouch.self) else { return }

        // Filter to contact states that mean "finger down".
        var samples: [TouchSample] = []
        samples.reserveCapacity(Int(touchCount))
        let now = ProcessInfo.processInfo.systemUptime
        var liveFingerprints = Set<Int>()

        for index in 0..<Int(touchCount) {
            let touch = base[index]
            switch touch.state {
            case .makingTouch, .touching, .hoveringTouch:
                break
            default:
                continue
            }

            // Fingerprint: the framework's per-finger serial; fall back to
            // the per-contact path id when the serial is degenerate.
            let rawID = touch.fingerID != 0 ? touch.fingerID : touch.path
            let fingerprint = Int(truncatingIfNeeded: rawID)
            liveFingerprints.insert(fingerprint)

            let seen = firstSeenUptime[fingerprint] ?? now
            if seen == now && firstSeenUptime[fingerprint] == nil {
                firstSeenUptime[fingerprint] = now
            }
            let age = max(0, now - seen)

            // Flip the framework's bottom-origin y into our top-origin
            // convention: 1.0 == physical top of the trackpad.
            let x = Double(touch.normalizedVector.position.x)
            let y = 1.0 - Double(touch.normalizedVector.position.y)

            samples.append(TouchSample(x: x, y: y, fingerprint: fingerprint, age: age))
        }

        // Forget fingers that lifted so a re-press starts at age 0.
        firstSeenUptime = firstSeenUptime.filter { liveFingerprints.contains($0.key) }

        guard !samples.isEmpty else { return }
        let callback = onTouches
        queue.async { callback?(samples) }
    }

    // Guarded-by-lock storage behind the computed `private(set)` views above.
    private var _isActive = false
    private var _devicePresent = false
}
