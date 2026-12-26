import Foundation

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
// ⚠️⚠️ PRIVATE API WARNING ⚠️⚠️
//
// The declarations below bind to Apple's *undocumented* MultitouchSupport
// framework. This framework is NOT a public API: its symbols and struct
// layouts are undocumented, can (and have) changed between macOS versions,
// and are not covered by any compatibility promise. To stay honest to the
// linker and to avoid any linkage that would make the binary hard-depend on
// a private framework, the framework is loaded at runtime with `dlopen` /
// `dlsym` only — it is NEVER linked at build time (no linker flags, no
// `import`, no SPM linker settings). If loading ever fails the app must keep
// working with raw trackpad input disabled; see `MTReader.devicePresent`.
//
// The struct/ABI definitions below were validated against the community
// reference implementation mhuusko5/M5MultitouchSupport and are used
// verbatim. Layout correctness matters: `MTTouch` is received as a packed
// C struct array pointer from the kernel-side multitouch driver and is read
// field-by-field on every contact frame. If Apple ever reshuffles this
// struct, the reads become garbage — which is exactly the risk profile of
// private APIs. Guard rails: the framework is only ever touched after a
// successful dlopen, and every symbol is resolved defensively to an optional.

/// Opaque handle to one multitouch device (an `__MTDevice` object).
typealias MTDeviceRef = UnsafeMutableRawPointer

/// Tracking state of a single contact, as reported by the driver.
enum MTTouchState: Int32 {
    case notTracking = 0
    case hovering = 1
    case makingTouch = 2
    case touching = 3
    case leavingTouch = 4
    case hoveringTouch = 5
}

/// 2-D point used inside `MTVector` (normalized position or velocity).
struct MTPoint {
    var x: Double = 0
    var y: Double = 0
}

/// Position + velocity pair.
struct MTVector {
    var position = MTPoint()
    var velocity = MTPoint()
}

/// One contact (finger) in a contact frame. Field layout mirrors the
/// undocumented driver struct; `fieldN` members are known-but-unnamed
/// padding/annotation fields that MUST be kept to preserve the layout.
struct MTTouch {
    var frame: Int32 = 0
    var timestamp: Double = 0
    var identifier: Int32 = 0
    var state: MTTouchState = .notTracking
    var fingerID: Int32 = 0
    var handID: Int32 = 0
    var normalizedVector: MTVector = MTVector()
    var zTotal: Float = 0
    var field9: Int32 = 0
    var angle: Float = 0
    var majorAxis: Float = 0
    var minorAxis: Float = 0
    var absoluteVector: MTVector = MTVector()
    var field14: Int32 = 0
    var field15: Int32 = 0
    var density: Float = 0
    var unknown: UInt8 = 0
}

/// `CFArrayRef MTDeviceCreateList(void)` — lists multitouch devices.
/// Returns a +0 (autoreleased) CoreFoundation array, hence `Unmanaged`.
typealias MTDeviceRefFn = @convention(c) () -> Unmanaged<CFArray>?

/// `void MTRegisterContactFrameCallback(MTDeviceRef, void *context, MTContactCallbackFunction)`
typealias MTRegisterFn = @convention(c) (MTDeviceRef, UnsafeMutableRawPointer, MTContactCallbackFunction) -> Void

/// `void MTUnregisterContactFrameCallback(MTDeviceRef, void *context)`
/// Present on the same framework on recent macOS builds; resolved optionally.
typealias MTUnregisterFn = @convention(c) (MTDeviceRef, UnsafeMutableRawPointer) -> Void

/// `void MTDeviceStart(MTDeviceRef, int mido)` / `MTDeviceStop`.
typealias MTStartStopFn = @convention(c) (MTDeviceRef, Int32) -> Void

/// Contact-frame callback invoked by the framework on a private driver
/// thread. The touch pointer array is only valid for the duration of the
/// call — implementations MUST copy before hopping queues.
typealias MTContactCallbackFunction = @convention(c) (Int32, UnsafePointer<MTTouch>, Int32, UnsafeMutableRawPointer?) -> Void

// MARK: - Touch sample

/// A single finger on the trackpad, in a screen-like coordinate space.
struct TouchSample {
    /// Normalized horizontal position, 0...1 (0 = left edge).
    var x: Double
    /// Normalized vertical position, 0...1, FLIPPED so that `1.0` is the
    /// *physical top* of the trackpad (screen-like coordinate space).
    var y: Double
    /// Stable per-finger identifier for the lifetime of the physical touch
    /// (`MTTouch.fingerID`, falling back to `identifier`).
    var fingerprint: Int
    /// Seconds elapsed since this finger first made contact (0 on the
    /// first frame the fingerprint is seen).
    var age: Double
}

// MARK: - Library loader

/// Single dlopen/dlsym gateway into MultitouchSupport. One process-wide
/// instance guarantees there is exactly ONE load path — `MTReader` and
/// `TrackpadProbe` both go through it, which matters because repeatedly
/// nudging `MTDeviceCreateList` is what coaxes macOS into showing the
/// Input Monitoring prompt (see `TrackpadProbe`).
final class MultitouchLibrary {
    static let shared = MultitouchLibrary()

    /// Absolute path to the private framework's main binary. Loaded purely
    /// with `dlopen`; never linked.
    static let frameworkPath = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/Versions/A/MultitouchSupport"

    /// True when the framework binary itself was mapped successfully.
    let isAvailable: Bool
    let createList: MTDeviceRefFn?
    let deviceStart: MTStartStopFn?
    let deviceStop: MTStartStopFn?
    let registerContactCallback: MTRegisterFn?
    let unregisterContactCallback: MTUnregisterFn?

    private init() {
        let handle = dlopen(MultitouchLibrary.frameworkPath, RTLD_NOW)
        isAvailable = handle != nil
        if handle == nil {
            ct_log("dlopen(MultitouchSupport) failed — multitouch input disabled")
        }
        createList = MultitouchLibrary.resolve(handle, symbol: "MTDeviceCreateList", as: MTDeviceRefFn.self)
        deviceStart = MultitouchLibrary.resolve(handle, symbol: "MTDeviceStart", as: MTStartStopFn.self)
        deviceStop = MultitouchLibrary.resolve(handle, symbol: "MTDeviceStop", as: MTStartStopFn.self)
        registerContactCallback = MultitouchLibrary.resolve(handle, symbol: "MTRegisterContactFrameCallback", as: MTRegisterFn.self)
        // Unregistration is a nicety; older builds may lack it.
        unregisterContactCallback = MultitouchLibrary.resolve(handle, symbol: "MTUnregisterContactFrameCallback", as: MTUnregisterFn.self)
    }

    private static func resolve<T>(_ handle: UnsafeMutableRawPointer?, symbol: String, as type: T.Type) -> T? {
        guard let handle, let address = dlsym(handle, symbol) else {
            ct_log("dlsym(\(symbol)) failed")
            return nil
        }
        return unsafeBitCast(address, to: T.self)
    }

    /// Snapshot of the current device list. The returned `CFArray` is owned
    /// by Swift ARC from this point on (the C return value is +0, so the
    /// `toUnretainedValue()` bridge borrows and ARC retains).
    func deviceList() -> CFArray? {
        guard let createList else { return nil }
        return createList()?.toUnretainedValue()
    }

    /// Current number of multitouch devices (0 when the framework is
    /// unavailable, the call returns NULL, or permission has not been
    /// granted yet — the list is empty while Input Monitoring is denied).
    func deviceCount() -> Int {
        guard let array = deviceList() else { return 0 }
        return CFArrayGetCount(array)
    }

    /// Extract raw device refs out of a `CFArray` returned by
    /// `MTDeviceCreateList`.
    static func deviceRefs(in array: CFArray) -> [MTDeviceRef] {
        var refs: [MTDeviceRef] = []
        refs.reserveCapacity(CFArrayGetCount(array))
        for index in 0..<CFArrayGetCount(array) {
            guard let raw = CFArrayGetValueAtIndex(array, index) else { continue }
            refs.append(UnsafeMutableRawPointer(mutating: raw))
        }
        return refs
    }
}

// MARK: - C trampoline

/// The `@convention(c)` entry point registered with
/// `MTRegisterContactFrameCallback`. Closures used as C function pointers
/// must not capture anything, so `self` travels as the opaque context.
/// Runs on a private multitouch driver thread: touch memory is only valid
/// for the duration of this call, so everything is copied immediately.
private let mtTouchTrampoline: MTContactCallbackFunction = { _, touchPointer, touchCount, context in
    guard let context else { return }
    let reader = Unmanaged<MTReader>.fromOpaque(context).takeUnretainedValue()
    reader.handleContactFrame(touchPointer: touchPointer, touchCount: touchCount)
}

// MARK: - Reader

/// Bridges Apple's private MultitouchSupport framework to a safe Swift
/// stream of `TouchSample` frames.
///
/// Thread-safety model:
/// - All mutable state is guarded by one `NSLock` (never held across a
///   user-callback invocation).
/// - The driver calls in on a private thread; samples are copied there
///   synchronously and then dispatched to a dedicated serial queue.
/// - `onTouches` fires on `dev.controltrackpad.multitouch`; any main-thread
///   work is the caller's responsibility.
final class MTReader {
    static let shared = MTReader()

    /// Internal serial queue the `onTouches` callback runs on.
    let callbackQueue = DispatchQueue(label: "dev.controltrackpad.multitouch")

    private let lib = MultitouchLibrary.shared
    private let lock = NSLock()

    private var _onTouches: (([TouchSample]) -> Void)?
    /// Called with every contact frame on `callbackQueue`. Setting to nil
    /// silences delivery. Thread-safe.
    var onTouches: (([TouchSample]) -> Void)? {
        get { lock.withLock { _onTouches } }
        set { lock.withLock { _onTouches = newValue } }
    }

    private var _isActive = false
    /// True once at least one device has been started successfully.
    /// Read-only (computed under lock to stay race-free for external
    /// readers; internal code mutates `_isActive` under the same lock).
    var isActive: Bool { lock.withLock { _isActive } }

    private var _devicePresent = false
    /// True when at least one multitouch device is visible to the private
    /// framework. False also means "not yet permitted": while Input
    /// Monitoring is denied the device list comes back empty.
    var devicePresent: Bool { lock.withLock { _devicePresent } }

    /// Retains the CFArray so the opaque device refs inside it stay valid.
    private var deviceList: CFArray?
    private var devices: [MTDeviceRef] = []
    /// (device, context) pairs we registered, for symmetric unregistration.
    private var registrations: [(device: MTDeviceRef, context: UnsafeMutableRawPointer)] = []
    /// First-seen wall-clock (systemUptime) per fingerprint, for `age`.
    private var firstSeenUptime: [Int: Double] = [:]

    private init() {
        // One cheap list query at first use so `devicePresent` reflects
        // reality before anyone calls start(). A single query does not
        // trigger the permission prompt; repeated nudging is deliberately
        // confined to TrackpadProbe.
        _devicePresent = (lib.deviceCount() > 0)
        ct_log("initialized: framework=\(lib.isAvailable) devicePresent=\(_devicePresent)")
    }

    /// Number of devices currently visible to the private framework,
    /// queried through the SAME dlopen'd handle `MTReader` uses. Used by
    /// `TrackpadProbe` to keep exactly one load path in the process.
    static func probeDeviceCount() -> Int {
        MultitouchLibrary.shared.deviceCount()
    }

    /// Idempotent, thread-safe start: resolves the device list, registers
    /// the contact-frame callback and starts every device. When the
    /// framework or a device list is unavailable this is a harmless no-op
    /// that leaves `isActive`/`devicePresent` false — the app must keep
    /// working without multitouch data.
    func start() {
        lock.lock()
        guard !_isActive else { lock.unlock(); return }
        guard lib.isAvailable,
              let register = lib.registerContactCallback,
              let startFn = lib.deviceStart,
              let array = lib.deviceList() else {
            _devicePresent = false
            ct_log("start(): framework or device list unavailable — no-op")
            lock.unlock()
            return
        }
        deviceList = array
        let refs = MultitouchLibrary.deviceRefs(in: array)
        _devicePresent = !refs.isEmpty
        guard !refs.isEmpty else {
            ct_log("start(): no devices (permission not granted or no hardware?)")
            lock.unlock()
            return
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for device in refs {
            register(device, context, mtTouchTrampoline)
            startFn(device, 0)
            registrations.append((device, context))
        }
        devices = refs
        _isActive = true
        lock.unlock()
        ct_log("start(): started \(refs.count) device(s)")
    }

    /// Idempotent, thread-safe stop: stops every device and unregisters the
    /// callback when the (optional) symbol is present.
    func stop() {
        lock.lock()
        guard !_isActive && registrations.isEmpty else {
            let unregister = lib.unregisterContactCallback
            for registration in registrations {
                lib.deviceStop?(registration.device, 0)
                unregister?(registration.device, registration.context)
            }
            registrations.removeAll()
            devices.removeAll()
            deviceList = nil
            firstSeenUptime.removeAll()
            _isActive = false
            lock.unlock()
            ct_log("stop(): devices stopped")
            return
        }
        lock.unlock()
    }

    // MARK: Frame handling (runs on the private multitouch driver thread)

    /// Copies the raw touch array into `[TouchSample]` immediately — raw
    /// pointers are NEVER captured into the dispatched closure — stamps
    /// each sample with a contact age, and delivers on the serial queue.
    fileprivate func handleContactFrame(touchPointer: UnsafePointer<MTTouch>, touchCount: Int32) {
        var samples: [TouchSample] = []
        if touchCount > 0 {
            samples.reserveCapacity(Int(touchCount))
            for index in 0..<Int(touchCount) {
                let touch = touchPointer[index]
                switch touch.state {
                case .makingTouch, .touching, .hoveringTouch:
                    let fingerprint = Int(touch.fingerID != 0 ? touch.fingerID : touch.identifier)
                    samples.append(TouchSample(
                        x: touch.normalizedVector.position.x,
                        // Flip Y: the driver reports 0 at the physical top;
                        // consumers want 1.0 = physical top (screen space).
                        y: 1.0 - touch.normalizedVector.position.y,
                        fingerprint: fingerprint,
                        age: 0
                    ))
                default:
                    continue
                }
            }
        }

        // Stamp contact ages and read the callback with one lock
        // acquisition; invoke the callback later, outside the lock.
        let callback = lock.withLock { () -> (([TouchSample]) -> Void)? in
            let now = ProcessInfo.processInfo.systemUptime
            var liveFingerprints = Set<Int>()
            liveFingerprints.reserveCapacity(samples.count)
            for index in samples.indices {
                let fingerprint = samples[index].fingerprint
                liveFingerprints.insert(fingerprint)
                if let first = firstSeenUptime[fingerprint] {
                    samples[index].age = now - first
                } else {
                    firstSeenUptime[fingerprint] = now
                    samples[index].age = 0
                }
            }
            if !firstSeenUptime.isEmpty {
                firstSeenUptime = firstSeenUptime.filter { liveFingerprints.contains($0.key) }
            }
            return _onTouches
        }

        callbackQueue.async {
            callback?(samples)
        }
    }
}
