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
// framework. None of this is a public API: the structures, constants and
// function signatures here are community reverse-engineering (cross-checked
// against mhuusko5/M5MultitouchSupport) and Apple may change or remove them in
// ANY macOS release, at any time, without notice. Anything built on top of
// this can break silently (wrong finger data) or loudly (crashes) on the next
// OS update. That is an accepted, deliberate risk for this app — App Store
// distribution is impossible with these symbols.
//
// Loading strategy: the framework is loaded at runtime with `dlopen` +
// `dlsym` (see `MultitouchLibrary` below) and is NEVER linked at build time.
// Linking would make the binary refuse to launch on any system where the
// framework path moves, and would advertise our use of private API in the
// Mach-O load commands. `dlopen` failure is handled gracefully as
// "trackpad reading unavailable" (`MTReader.devicePresent == false`), which
// also covers locked-down or future systems where the framework disappears.
//
// Struct layout notes:
//   * All members are 8-byte-aligned (int64/double) except the trailing
//     `state`/`identity` int32 pair and the bitfields, so the natural Swift
//     layout matches the C layout exactly with no padding surprises.
//   * `MTPoint`/`MTVector` are identical C structs (`{double x; double y;}`);
//     both spellings are kept because the upstream documentation uses both
//     names for different fields.
//   * `MTTouch` is read directly from the callback's `touches` array pointer;
//     we never construct one ourselves, so the layout must stay verbatim:
//     DO NOT reorder, rename or re-type any field below.

/// Opaque handle to a multitouch device (`MTDeviceRef` in the C headers).
typealias MTDeviceRef = Unmanaged<AnyObject>

/// Touch lifecycle state reported in `MTTouch.state`.
///
/// Values mirror the community-documented `MTTouchState` enum. Only
/// `makingTouch`, `touching` and `hoveringTouch` represent "this finger is
/// down (or intentionally hovering) right now"; all other values mean the
/// touch is being lifted, cancelled or otherwise retired.
enum MTTouchState: Int32 {
    /// Finger just made contact this frame.
    case makingTouch = 0
    /// Finger is down and being tracked.
    case touching = 1
    /// Finger just left the surface this frame.
    case breakingTouch = 2
    /// Finger is no longer tracked (lifted away).
    case lingeringTouch = 3
    /// (Unused/observed value 4 in some dumps.)
    case unused4 = 4
    /// (Unused/observed value 5 in some dumps.)
    case unused5 = 5
    /// Finger is in the air but still detected (hover).
    case hoveringTouch = 7
    /// Touch cancelled by the system.
    case cancelled = 31
}

/// A 2-D point in normalized trackpad coordinates (roughly 0...1).
struct MTPoint {
    var x: Double
    var y: Double
}

/// A 2-D vector. Layout-identical to `MTPoint`; kept as a separate type for
/// fidelity with the upstream field naming.
struct MTVector {
    var x: Double
    var y: Double
}

/// A single contact as delivered by `MTContactCallbackFunction`
/// (`struct MTTouch` in the C headers). Field order and types are verbatim.
struct MTTouch {
    /// Always 1 in observed frames.
    var frame: Int64
    /// Monotonic timestamp, seconds since some boot-anchored clock.
    var timestamp: Double
    /// Position in the sensor's raw coordinate space (size ~trackpad extents).
    var position: MTPoint
    /// Velocity in the sensor's raw coordinate space (units/second).
    var velocity: MTPoint
    /// Observed read-only position; usually equals `position`.
    var readonlyVector: MTVector
    /// Observed read-only velocity; usually equals `velocity`.
    var readonly2: MTVector
    /// Position normalized to 0...1 across the device surface.
    var normalizedVector: MTVector
    /// Velocity normalized to 0...1 per second.
    var normalizedVelocity: MTVector
    /// Finger size estimate (area-ish).
    var totalSize: Double
    /// Major axis length of the contact ellipse.
    var majorAxis: Double
    /// Minor axis length of the contact ellipse.
    var minorAxis: Double
    /// A confidence-like measure for the reported size values.
    var angle: Double
    /// Observed read-only size fields.
    var zero1: Double
    var zero2: Double
    /// Which finger this is, when the system can tell. -1 when unknown.
    /// Stable for the life of a touch and reused across lifetimes (so
    /// "left index of this user" keeps the same id across touches).
    var fingerID: Int32
    /// Hand identifier, when known. -1 when unknown.
    var handID: Int32
    /// Unique id of THIS touch instance; strictly increasing per device, so
    /// it is never reused while the process lives.
    var identifier: Int64
    /// Two bitfields packed as one int32:
    ///   bit  0     : hover flag
    ///   bits 1...14: a per-finger "continuous path identifier"-like value
    /// (unused by us; kept so `state` lands at the right offset).
    var zFrame: Int32
    /// The touch state; see `MTTouchState`. Raw int32 so the struct layout
    /// matches C exactly; interpret through `MTTouchState(rawValue:)`.
    var state: Int32
}

// C function typedefs. Device parameters are plain optional raw pointers at
// the dlsym boundary (the CF-style opaque handles are just pointers; they are
// bit-cast to `MTDeviceRef` once). The community-documented callback receives
// the full frame context — device, point, frame, frameTime (CMTime), touch
// count, touches array pointer and the registered refcon — so the trampoline
// below keeps all seven parameters; the C ABI passes the registers regardless
// of how many we declare, and declaring fewer would shift `touches` into the
// wrong register. `UnsafeRawPointer` is used for the touches array because
// this compiler refuses `UnsafePointer<SwiftStruct>` inside
// `@convention(c)` signatures.
private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
private typealias MTDeviceStartFn = @convention(c) (_ device: MTDeviceRef?, _ mode: Int32) -> Int32
private typealias MTDeviceStopFn = @convention(c) (_ device: MTDeviceRef?) -> Void
typealias MTContactCallbackFunction = @convention(c) (
    _ device: MTDeviceRef?,
    _ point: Int32,
    _ frame: Int32,
    _ frameTime: CMTime,
    _ touchCount: Int32,
    _ touches: UnsafeRawPointer?,
    _ refcon: UnsafeMutableRawPointer?
) -> Int32
private typealias MTRegisterContactFrameCallbackFn = @convention(c) (
    _ device: MTDeviceRef?,
    _ callback: MTContactCallbackFunction?
) -> Void
private typealias MTUnregisterContactFrameCallbackFn = @convention(c) (
    _ device: MTDeviceRef?,
    _ callback: MTContactCallbackFunction?
) -> Void

// MARK: - MultitouchLibrary

/// The one and only MultitouchSupport load path. `MTReader` and, through
/// `MTReader.probeDeviceCount()`, `TrackpadProbe` both route device access
/// here so the framework is `dlopen`ed exactly once per process.
private final class MultitouchLibrary {
    static let shared = MultitouchLibrary()

    let isLoaded: Bool
    private let handle: UnsafeMutableRawPointer?

    // Lazily resolved entry points. `nil` means "absent" (or "not attempted
    // yet"), which callers must treat as "feature unavailable".
    private var createList: MTDeviceCreateListFn?
    private var deviceStart: MTDeviceStartFn?
    private var deviceStop: MTDeviceStopFn?
    private var registerCallback: MTRegisterContactFrameCallbackFn?
    private var unregisterCallback: MTUnregisterContactFrameCallbackFn?
    private var resolved = false

    private init() {
        // RTLD_NOW: fail fast (and visibly in logs) if the framework exists
        // but is unloadable, instead of dying on first symbol call later.
        let h = dlopen(Self.frameworkPath, RTLD_NOW)
        handle = h
        isLoaded = h != nil
        if h == nil {
            ct_log("dlopen(MultitouchSupport) failed — trackpad reading disabled")
        }
    }

    private static let frameworkPath =
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/Versions/A/MultitouchSupport"

    /// Resolves every symbol once. Safe to call from any thread (the work is
    /// idempotent and `dlsym` itself is thread-safe).
    func resolveSymbols() {
        lock.lock()
        defer { lock.unlock() }
        guard isLoaded, !resolved, let handle else { resolved = isLoaded; return }
        createList = load(handle, "MTDeviceCreateList")
        deviceStart = load(handle, "MTDeviceStart")
        deviceStop = load(handle, "MTDeviceStop")
        registerCallback = load(handle, "MTRegisterContactFrameCallback")
        // Optional: absent on very old macOS only; guarded at every call site.
        unregisterCallback = load(handle, "MTUnregisterContactFrameCallback")
        resolved = true
        let missing = [
            ("MTDeviceCreateList", createList != nil),
            ("MTDeviceStart", deviceStart != nil),
            ("MTDeviceStop", deviceStop != nil),
            ("MTRegisterContactFrameCallback", registerCallback != nil),
        ].filter { !$0.1 }.map(\.0)
        if missing.isEmpty {
            ct_log("all MultitouchSupport symbols resolved")
        } else {
            ct_log("MISSING symbols: \(missing.joined(separator: ", "))")
        }
    }

    /// `CFArrayRef MTDeviceCreateList(void)`.
    ///
    /// Returns the current list of multitouch devices (built-in trackpads and
    /// Magic Trackpads). An empty array means "no device" — it does NOT mean
    /// "no permission" by itself, but in practice a denied Input Monitoring
    /// grant also yields an empty list, which is why the probe cannot
    /// distinguish the two and waits before declaring `blockedNoPermission`.
    /// The array is returned at +1 (documented by M5MultitouchSupport), so it
    /// is released with `takeRetainedValue()`.
    func deviceList() -> [MTDeviceRef] {
        resolveSymbolsIfNeeded()
        guard let createList else { return [] }
        guard let array = createList()?.takeRetainedValue() else { return [] }
        let count = CFArrayGetCount(array)
        var result: [MTDeviceRef] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(array, i) else { continue }
            // Unretained: the array owns the devices while we enumerate; the
            // caller retains whatever it keeps past this function.
            result.append(Unmanaged.fromOpaque(raw))
        }
        return result
    }

    func start(_ device: MTDeviceRef, mode: Int32 = 0) -> Bool {
        resolveSymbolsIfNeeded()
        guard let deviceStart else { return false }
        let status = deviceStart(device, mode)
        ct_log("MTDeviceStart -> \(status)")
        return status >= 0
    }

    func stop(_ device: MTDeviceRef) {
        resolveSymbolsIfNeeded()
        deviceStop?(device)
    }

    func register(_ device: MTDeviceRef, _ callback: MTContactCallbackFunction) -> Bool {
        resolveSymbolsIfNeeded()
        guard let registerCallback else { return false }
        registerCallback(device, callback)
        return true
    }

    /// Returns false when `MTUnregisterContactFrameCallback` is unavailable,
    /// so callers can fall back to `MTDeviceStop` alone.
    func unregister(_ device: MTDeviceRef, _ callback: MTContactCallbackFunction) -> Bool {
        resolveSymbolsIfNeeded()
        guard let unregisterCallback else { return false }
        unregisterCallback(device, callback)
        return true
    }

    private func resolveSymbolsIfNeeded() {
        if !resolved { resolveSymbols() }
    }

    private func load<T>(_ handle: UnsafeMutableRawPointer, _ symbol: String) -> T? {
        guard let address = dlsym(handle, symbol) else { return nil }
        return unsafeBitCast(address, to: T.self)
    }

    private let lock = NSLock()
}

// MARK: - Public model

/// One finger's worth of data, derived from a single `MTTouch`.
struct TouchSample: Equatable {
    /// Finger position, normalized so that (0,0) is the BOTTOM-LEFT of the
    /// physical trackpad and (1,1) the top-right.
    ///
    /// Note on orientation: the raw `normalizedVector.y` grows *downwards*
    /// (0 = physical top edge), which is inverted from the usual Cocoa
    /// bottom-left origin. We flip it here once, at the edge, so every
    /// consumer can reason in familiar "up is larger y" coordinates.
    let x: Double
    let y: Double
    /// Stable per-finger identity: `MTTouch.fingerID` (left/right × thumb…
    /// pinky mapping) when the system knows it, otherwise the strictly
    /// unique `identifier`, so it can never collide between live fingers.
    let fingerprint: Int
    /// How long this touch instance has existed, in seconds (0 on the frame
    /// where the finger first touched down). Measured against
    /// `ProcessInfo.systemUptime` when the touch was first observed, so it
    /// survives callback-queue scheduling jitter.
    let age: TimeInterval
}

// MARK: - Trampoline

/// The single C entry point handed to MultitouchSupport. `@convention(c)`
/// functions must capture nothing, so all state travels through the opaque
/// context pointer, which we point at `MTReader.shared` with
/// `passUnretained` — the reader lives for the whole process, so the pointer
/// never dangles. The framework invokes this on its own internal thread, so
/// we only copy POD values out of the `MTTouch` array here and hand the
/// snapshot off to our serial queue; the pointer and everything it owns are
/// never touched after this function returns.
///
/// Returns 0: the conventional "keep receiving frames" answer (the documented
/// by-usage behavior is that non-zero stops delivery for that registration on
/// some macOS versions, so we deliberately never stop ourselves).
private func mtTouchTrampoline(
    device: MTDeviceRef?,
    point: Int32,
    frame: Int32,
    frameTime: CMTime,
    touchCount: Int32,
    touches touchPointer: UnsafeRawPointer?,
    refcon: UnsafeMutableRawPointer?
) -> Int32 {
    guard let refcon else { return 0 }
    let reader = Unmanaged<MTReader>.fromOpaque(refcon).takeUnretainedValue()
    reader.mt_handleTouches(device: device,
                            touchCount: max(0, touchCount),
                            touches: touchPointer)
    return 0
}

// MARK: - MTReader

/// Live multitouch feed.
///
/// * `start()` — dlopens MultitouchSupport (first time), enumerates devices
///   via `MTDeviceCreateList`, registers the frame callback on every device
///   and calls `MTDeviceStart`. Safe to call repeatedly; extra calls are
///   no-ops. Fails silently (leaving `isActive == false`) when no device is
///   present — a later `start()` after devices appear will succeed.
/// * `stop()` — unregisters callbacks (when the symbol is available) and
///   calls `MTDeviceStop` on every device we started.
/// * `onTouches` — receives `[TouchSample]` for every frame, on a private
///   serial queue (never the framework's thread, never concurrently with
///   itself). Set it from any thread.
final class MTReader {
    static let shared = MTReader()

    /// Called with the current frame's active fingers. Runs on a dedicated
/// serial dispatch queue; readers that need main-queue work must hop.
    var onTouches: (([TouchSample]) -> Void)?

    /// True between a successful `start()` and the next `stop()`.
    private(set) var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return _isActive
    }

    /// Whether at least one multitouch device was present the last time we
    /// enumerated. Updated by `start()` and `probeDeviceCount()`.
    private(set) var devicePresent: Bool {
        lock.lock(); defer { lock.unlock() }
        return _devicePresent
    }

    private static let library = MultitouchLibrary.shared

    private let queue = DispatchQueue(label: "dev.controltrackpad.multitouch")
    private var callback: MTContactCallbackFunction?
    private let lock = NSLock()
    private var _isActive = false
    private var _devicePresent = false
    /// Retained device handles we registered callbacks on (+1 each, so they
    /// outlive the CFArray that `MTDeviceCreateList` returned). Paired with
    /// `passRetained` so `stop()` can call unregister/stop on valid pointers.
    private var startedDevices: [MTDeviceRef] = []
    /// finger identifier -> systemUptime when first seen. Rebuilt incrementally
    /// each frame; identifiers that vanish are pruned.
    private var firstSeen: [Int: TimeInterval] = [:]

    private init() {
        // A cheap presence check so `devicePresent` is meaningful before the
        // first start(). NOTE: on a freshly launched, not-yet-approved binary
        // MTDeviceCreateList can return 0 even though approval would succeed —
        // do NOT treat this as "no device" for UI purposes. That nudging is
        // deliberately the job of TrackpadProbe's polling, not of this
        // one-shot query.
        let count = Self.library.deviceList().count
        setDevicePresent(count > 0)
    }

    // MARK: Control

    /// Starts (or keeps running) the touch feed. See type documentation.
    func start() {
        lock.lock()
        guard !_isActive else { lock.unlock(); return }
        _isActive = true
        lock.unlock()

        let devices = Self.library.deviceList()
        setDevicePresent(!devices.isEmpty)
        guard !devices.isEmpty else {
            _isActive = false
            ct_log("start(): no multitouch device present")
            return
        }

        // One callback function pointer shared across devices. It is a
        // non-capturing global function, so its lifetime is the process's.
        let cb: MTContactCallbackFunction = mtTouchTrampoline
        callback = cb

        for device in devices {
            // Keep the device alive past the array's lifetime.
            retain(device)
            guard Self.library.register(device, cb) else {
                ct_log("start(): MTRegisterContactFrameCallback unavailable")
                releaseStarted()
                _isActive = false
                return
            }
            startedDevices.append(device)
            if Self.library.start(device) {
                ct_log("started device \(String(describing: device.toOpaque()))")
            } else {
                ct_log("MTDeviceStart failed for \(String(describing: device.toOpaque()))")
            }
        }
    }

    /// Stops the feed and releases the devices held since `start()`.
    func stop() {
        lock.lock()
        let wasActive = _isActive
        _isActive = false
        lock.unlock()
        guard wasActive else { return }

        if let cb = callback {
            for device in startedDevices where !Self.library.unregister(device, cb) {
                // Symbol absent: MTDeviceStop alone must carry the teardown.
                break
            }
        }
        for device in startedDevices { Self.library.stop(device) }
        releaseStarted()
        callback = nil
        lock.lock(); firstSeen.removeAll(keepingCapacity: true); lock.unlock()
        ct_log("stopped")
    }

    // MARK: Device presence (shared with TrackpadProbe)

    /// Current number of multitouch devices, 0 when the framework is absent.
    /// Also refreshes `devicePresent`. This is the one function
    /// `TrackpadProbe` needs from the bindings, exposed here so the whole
    /// process shares a single dlopen handle.
    static func probeDeviceCount() -> Int {
        let count = library.deviceList().count
        shared.setDevicePresent(count > 0)
        return count
    }

    // MARK: Framework-thread entry point (called only by the trampoline)

    func mt_handleTouches(device: MTDeviceRef?, touchCount: Int, touches touchPointer: UnsafeRawPointer?) {
        // The touches buffer belongs to the framework and is only valid for
        // the duration of the callback: copy exactly `touchCount` entries —
        // no more, no less — into Swift-owned memory, right now.
        guard touchCount > 0, let base = touchPointer?.assumingMemoryBound(to: MTTouch.self) else { return }
        var raw: [MTTouch] = Array(repeating: MTTouch(), count: touchCount)
        for i in 0..<touchCount { raw[i] = base[i] }
        let count = touchCount
        queue.async { [weak self] in self?.process(rawFrame: raw, count: count) }
    }

    // MARK: Touch processing (serial queue)

    private func process(rawFrame: [MTTouch], count: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        var seen = Set<Int>()
        var samples: [TouchSample] = []
        samples.reserveCapacity(count)

        for touch in rawFrame.prefix(count) {
            guard let state = MTTouchState(rawValue: touch.state) else { continue }
            switch state {
            case .makingTouch, .touching, .hoveringTouch:
                break
            default:
                continue // lifted, cancelled or retired — drop it.
            }
            // Prefer the semantic finger id (stable across lifetimes); fall
            // back to the strictly unique instance identifier when unknown.
            let fingerprint = touch.fingerID >= 0 ? Int(touch.fingerID) : Int(touch.identifier)
            seen.insert(fingerprint)
            if firstSeen[fingerprint] == nil {
                firstSeen[fingerprint] = now
            }
            samples.append(TouchSample(
                x: Self.flippedX(touch.normalizedVector.x),
                y: Self.flippedY(touch.normalizedVector.y),
                fingerprint: fingerprint,
                age: now - (firstSeen[fingerprint] ?? now)
            ))
        }
        // Prune identifiers that are no longer in the active set so a finger
        // that lifts and lands later starts a fresh age.
        firstSeen = firstSeen.filter { seen.contains($0.key) }

        onTouches?(samples)
    }

    /// `normalizedVector.y` grows downwards from the physical top edge (0 at
    /// top, 1 at bottom). Flipping to "1 = top" matches Cocoa's bottom-left
    /// origin convention, which every gesture consumer assumes. The same
    /// reasoning applies to x: raw 0 is the device's left edge as seen from
    /// the user, which is already Cocoa-left, so x passes through untouched.
    private static func flippedY(_ rawY: Double) -> Double { 1.0 - rawY }
    private static func flippedX(_ rawX: Double) -> Double { rawX }

    // MARK: Small helpers

    private func setDevicePresent(_ present: Bool) {
        lock.lock(); _devicePresent = present; lock.unlock()
    }

    private func retain(_ device: MTDeviceRef) {
        // Devices come out of an autoreleasing CFArray; +1 keeps them valid
        // for the lifetime of `startedDevices`.
        retainedDevices.append(Unmanaged.passRetained(device.toOpaque()))
    }

    private func releaseStarted() {
        startedDevices.removeAll()
        for device in retainedDevices { device.release() }
        retainedDevices.removeAll()
    }

    private var retainedDevices: [MTDeviceRef] = []
}
