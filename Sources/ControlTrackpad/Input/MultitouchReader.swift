import Foundation
import CoreGraphics
import IOKit

// MARK: - MultitouchSupport.framework (private) bindings
//
// ABI transcribed from the actively maintained OpenMultitouchSupport
// (Kyome22/OpenMultitouchSupport, Framework/OpenMultitouchSupportXCF/
// OpenMTInternal.h) which targets current macOS releases: the modern
// `MTTouch` struct, the 5-argument frame callback and the 2-argument
// `MTRegisterContactFrameCallback`. This is a private framework: the app is
// distributed outside the App Store for this reason.
//
// Positions arrive normalized to 0...1 with y = 0 at the physical bottom edge
// (y-up), so no scaling or flipping is needed here.

typealias MTDeviceRef = UnsafeMutableRawPointer

/// `MTTouchState` from OpenMTInternal.h.
enum MTTouchState: Int32, CaseIterable {
    case notTracking = 0
    case startInRange = 1
    case hoverInRange = 2
    case makeTouch = 3
    case touching = 4
    case breakTouch = 5
    case lingerInRange = 6
    case outOfRange = 7

    /// Only a finger physically resting on the surface counts as contact.
    var isActiveContact: Bool { self == .makeTouch || self == .touching }
}

struct MTPoint {
    var x: Float = 0
    var y: Float = 0
}

struct MTVector {
    var position: MTPoint = MTPoint()
    var velocity: MTPoint = MTPoint()
}

/// Field-for-field port of OpenMTInternal.h's `MTTouch` (96 bytes on arm64).
/// Do not reorder or retype fields: the C callback hands us a packed array.
struct MTTouch {
    var frame: Int32 = 0
    var timestamp: Double = 0
    var identifier: Int32 = 0
    var state: Int32 = 0
    var fingerId: Int32 = 0
    var handId: Int32 = 0
    var normalizedPosition: MTVector = MTVector()
    var total: Float = 0
    var pressure: Float = 0
    var angle: Float = 0
    var majorAxis: Float = 0
    var minorAxis: Float = 0
    var absolutePosition: MTVector = MTVector()
    var field14: Int32 = 0
    var field15: Int32 = 0
    var density: Float = 0
}

/// MultitouchSupport contact-frame callback:
/// `void (*)(MTDeviceRef, MTTouch touches[], int numTouches, double timestamp, int frame)`.
/// Fires on a high-priority MultitouchSupport dispatch queue — must not block.
typealias MTContactCallback = @convention(c) (
    _ device: MTDeviceRef?,
    _ touches: UnsafeRawPointer?,
    _ count: Int32,
    _ timestamp: Double,
    _ frame: Int32
) -> Void

// MARK: - Public touch model

/// One finger, normalized to the trackpad surface.
/// Coordinates are 0...1 with y UP: 1.0 is the physical top edge of the
/// trackpad (the side closest to the keyboard), matching every zone in the
/// app. `majorAxis` is the contact width, used for hover filters.
struct TouchSample {
    var x: Double
    var y: Double
    var fingerID: Int32
    var state: Int32
    var majorAxis: Double
    var timestamp: TimeInterval
}

// MARK: - Framework loading

enum MultitouchLibrary {
    struct Fns {
        let createList: @convention(c) () -> Unmanaged<CFArray>?
        let deviceStart: @convention(c) (MTDeviceRef, Int32) -> Int32
        let deviceStop: @convention(c) (MTDeviceRef) -> Int32
        let registerFn: @convention(c) (MTDeviceRef, MTContactCallback) -> Void
        let unregisterFn: @convention(c) (MTDeviceRef, MTContactCallback) -> Void
        /// Absent-safe introspection helpers; callers fall back when nil.
        let isBuiltIn: ((MTDeviceRef) -> Bool)?
        let getService: ((MTDeviceRef) -> UInt32)?
    }

    static let shared: Fns? = load()

    private static func load() -> Fns? {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_LAZY) else { return nil }

        func sym<T>(_ name: String, _ type: T.Type) -> T? {
            guard let ptr = dlsym(handle, name) else { return nil }
            return unsafeBitCast(ptr, to: T.self)
        }

        // Core symbols required to stream touches. Introspection helpers are
        // optional so a missing symbol never takes the whole reader down.
        guard let createList = sym("MTDeviceCreateList",
            (@convention(c) () -> Unmanaged<CFArray>?).self),
            let deviceStart = sym("MTDeviceStart",
            (@convention(c) (MTDeviceRef, Int32) -> Int32).self),
            let deviceStop = sym("MTDeviceStop",
            (@convention(c) (MTDeviceRef) -> Int32).self),
            let registerFn = sym("MTRegisterContactFrameCallback",
            (@convention(c) (MTDeviceRef, MTContactCallback) -> Void).self),
            let unregisterFn = sym("MTUnregisterContactFrameCallback",
            (@convention(c) (MTDeviceRef, MTContactCallback) -> Void).self)
        else { return nil }

        let isBuiltIn: ((MTDeviceRef) -> Bool)? = sym("MTDeviceIsBuiltIn",
            (@convention(c) (MTDeviceRef) -> Bool).self).map { raw in { raw($0) } }
        let getService: ((MTDeviceRef) -> UInt32)? = sym("MTDeviceGetService",
            (@convention(c) (MTDeviceRef) -> UInt32).self).map { raw in { raw($0) } }

        return Fns(createList: createList, deviceStart: deviceStart,
                   deviceStop: deviceStop, registerFn: registerFn,
                   unregisterFn: unregisterFn, isBuiltIn: isBuiltIn,
                   getService: getService)
    }
}

// MARK: - C trampoline

/// The C callback cannot capture context, so it forwards to the singleton.
private let mtTouchCallback: MTContactCallback = { _, touchesPtr, count, timestamp, _ in
    guard let touchesPtr, count > 0 else {
        MTReader.shared.publish([], timestamp: timestamp)
        return
    }
    let base = touchesPtr.bindMemory(to: MTTouch.self, capacity: Int(count))
    var samples: [TouchSample] = []
    samples.reserveCapacity(Int(count))
    for i in 0..<Int(count) {
        let t = base[i]
        guard let state = MTTouchState(rawValue: t.state), state.isActiveContact else { continue }
        samples.append(TouchSample(
            x: Double(t.normalizedPosition.position.x),
            y: Double(t.normalizedPosition.position.y),
            fingerID: t.identifier,
            state: t.state,
            majorAxis: Double(t.majorAxis),
            timestamp: timestamp
        ))
    }
    MTReader.shared.publish(samples, timestamp: timestamp)
}

// MARK: - Reader

/// Owns the MultitouchSupport connection and publishes normalized touch
/// batches. Thread-safe: `onTouches` is delivered on the main queue; the
/// raw sink fires on the framework queue for latency-critical consumers.
///
/// Device discovery interacts with Input Monitoring permission:
/// `MTDeviceCreateList` returns an empty array (without prompting) until the
/// permission is granted. Repeated calls re-poke the driver and eventually
/// trigger the system prompt — exactly like Hammerspoon's approach. Probing
/// therefore happens off the main thread on a timer (`TrackpadProbe`), never
/// during UI callbacks.
final class MTReader {
    static let shared = MTReader()

    /// Normalized batches (one per hardware frame), delivered on the main queue.
    var onTouches: (([TouchSample]) -> Void)?

    /// Optional zero-hop sink: whole frame on the framework queue. Use only
    /// for pointer-style low-latency consumers; must not block.
    var rawSink: (([TouchSample], TimeInterval) -> Void)?

    private let fns: MultitouchLibrary.Fns?
    private var startedDevices: [MTDeviceRef] = []
    /// Keeps the CFArray returned by `MTDeviceCreateList` alive: the device
    /// pointers inside it are only valid while the array is retained.
    private var deviceListOwner: CFArray?
    private var sawDevice: Bool

    private var heartbeat: DispatchSourceTimer?

    var isActive: Bool { !startedDevices.isEmpty }
    /// True once any device has ever been seen — lets the probe take its
    /// fast path and stops poking the driver needlessly.
    var devicePresent: Bool { sawDevice }
    /// Physical trackpad extents in millimetres (informational only; positions
    /// from the framework are already normalized).
    var trackpadSize: CGSize { CGSize(width: 120, height: 75) }

    private init() {
        fns = MultitouchLibrary.shared
        let scan = Self.scanDevices(fns)
        deviceListOwner = scan.owner
        sawDevice = !scan.devices.isEmpty
        FailSafe.register { [weak self] in
            self?.stop()
        }
    }

    /// Begin streaming. Returns false if the framework is unavailable or no
    /// device is visible yet (permissions) — the caller should keep the
    /// probe timer running in that case.
    @discardableResult
    func start() -> Bool {
        guard let fns else { return false }
        if isActive { return true }

        var scan = Self.scanDevices(fns)
        if scan.devices.isEmpty {
            // Input Monitoring may have just been granted; re-scan once.
            scan = Self.scanDevices(fns, force: true)
        }
        let devices = scan.devices
        guard !devices.isEmpty else { return false }
        sawDevice = true
        // Replace the owner array only once the old devices are stopped; the
        // new pointers stay valid for as long as we stream from them.
        deviceListOwner = scan.owner

        for dev in devices {
            fns.registerFn(dev, mtTouchCallback)
            _ = fns.deviceStart(dev, 0)
        }
        startedDevices = devices

        // Tap loss / device reset after sleep is common; re-assert the
        // registration periodically. Cheap and idempotent.
        let hb = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        hb.schedule(deadline: .now() + 30, repeating: 30, leeway: .seconds(5))
        hb.setEventHandler { [weak self] in self?.refreshRegistrations() }
        hb.resume()
        heartbeat = hb
        return true
    }

    func stop() {
        heartbeat?.cancel()
        heartbeat = nil
        guard let fns else { return }
        for dev in startedDevices {
            fns.unregisterFn(dev, mtTouchCallback)
            _ = fns.deviceStop(dev)
        }
        startedDevices = []
        deviceListOwner = nil
    }

    /// Re-arm after sleep or tap resets without touching permission state.
    private func refreshRegistrations() {
        guard let fns, !startedDevices.isEmpty else { return }
        for dev in startedDevices {
            fns.registerFn(dev, mtTouchCallback)
            _ = fns.deviceStart(dev, 0)
        }
    }

    /// Cheap availability check that never leaves the device streaming.
    /// Updates `devicePresent` from a fresh driver scan; used at launch, on
    /// wake and when Input Monitoring permission changes.
    @discardableResult
    func refreshAvailability() -> Bool {
        guard let fns else { return false }
        let scan = Self.scanDevices(fns, force: true)
        let found = !scan.devices.isEmpty
        if found { sawDevice = true }
        return found
    }

    /// Force a fresh driver scan (used by the probe timer after permission
    /// changes). If devices appear and none were started, adopts them.
    func retryScan() {
        guard let fns else { return }
        let scan = Self.scanDevices(fns, force: true)
        guard !scan.devices.isEmpty else { return }
        sawDevice = true
        if startedDevices.isEmpty {
            _ = start()
        } else {
            // Already streaming; the retained owner array keeps the existing
            // device pointers valid, so just re-assert the registrations.
            refreshRegistrations()
        }
    }

    /// Human-readable product name from the IORegistry ("Apple Internal
    /// Keyboard / Trackpad", "Magic Trackpad", …). "" when unknown.
    func deviceDescription() -> String {
        guard let fns, let getService = fns.getService else { return "" }
        if !startedDevices.isEmpty {
            return withExtendedLifetime(deviceListOwner) {
                guard let first = startedDevices.first else { return "" }
                return Self.productName(of: first, getService: getService)
            }
        }
        let scan = Self.scanDevices(fns)
        return withExtendedLifetime(scan.owner) {
            guard let first = scan.devices.first else { return "" }
            return Self.productName(of: first, getService: getService)
        }
    }

    private static func productName(of device: MTDeviceRef,
                                    getService: @escaping (MTDeviceRef) -> UInt32) -> String {
        let service = getService(device)
        guard service != 0 else { return "" }
        let key = "Product" as CFString
        guard let value = IORegistryEntryCreateCFProperty(
            service, key, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? String else { return "" }
        return value
    }

    // MARK: Publishing

    fileprivate func publish(_ raw: [TouchSample], timestamp: TimeInterval) {
        // Raw path first (pointer mode): framework queue, no main hop.
        rawSink?(raw, timestamp)
        guard onTouches != nil else { return }

        var frame: [TouchSample] = []
        frame.reserveCapacity(raw.count)
        for s in raw {
            if let n = normalize(s) { frame.append(n) }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let onTouches = self.onTouches else { return }
            onTouches(frame)
        }
    }

    /// Clamp into the app's 0...1, y-up coordinate space and drop outliers.
    /// The framework already reports y = 0 at the physical bottom edge.
    private func normalize(_ s: TouchSample) -> TouchSample? {
        guard s.x.isFinite, s.y.isFinite else { return nil }
        guard s.x >= -0.25, s.x <= 1.25, s.y >= -0.25, s.y <= 1.25 else { return nil }
        var out = s
        out.x = min(max(s.x, 0), 1)
        out.y = min(max(s.y, 0), 1)
        return out
    }

    // MARK: Device scanning (permission-sensitive)

    /// One `MTDeviceCreateList` call. `force` skips the cheap cached path so
    /// the probe can keep poking the driver after permission changes.
    static func probeDeviceCount() -> Int {
        let scan = scanDevices(MultitouchLibrary.shared, force: true)
        return withExtendedLifetime(scan.owner) { scan.devices.count }
    }

    /// Returns the device pointers together with the owning CFArray. The
    /// caller MUST keep `owner` alive while using any returned pointer.
    private static func scanDevices(_ fns: MultitouchLibrary.Fns?,
                                    force: Bool = false) -> (devices: [MTDeviceRef], owner: CFArray?) {
        guard let fns else { return ([], nil) }
        guard let cf = fns.createList()?.takeRetainedValue() else { return ([], nil) }
        let count = CFArrayGetCount(cf)
        var all: [MTDeviceRef] = []
        all.reserveCapacity(count)
        for i in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(cf, i) else { continue }
            let device = UnsafeMutableRawPointer(mutating: raw)
            all.append(device)
        }
        // Prefer built-in trackpad(s); fall back to every device when the
        // optional predicate is missing or matches nothing.
        if let isBuiltIn = fns.isBuiltIn {
            let builtIn = all.filter { isBuiltIn($0) }
            if !builtIn.isEmpty { return (builtIn, cf) }
        }
        return (all, cf)
    }
}
