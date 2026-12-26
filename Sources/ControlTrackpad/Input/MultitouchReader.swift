import Foundation
import CoreGraphics
import os

// MARK: - MultitouchSupport.framework (private) bindings
//
// Structure of `MTTouch` and the callback signatures were verified against
// community-maintained headers (mhuusko5/M5MultitouchSupport) for the Apple
// Silicon era of MultitouchSupport.framework, and the callback ABI was
// validated live on hardware. This is a private framework: the app is
// distributed outside the App Store for this reason.

typealias MTDeviceRef = UnsafeMutableRawPointer

struct MTTouch {
    var frame: Int32 = 0
    var timestamp: Double = 0
    var position: CGPoint = .zero
    var velocity: CGVector = .zero
    var pressure: Float = 0
    var majorAxis: Float = 0
    var minorAxis: Float = 0
    var angle: Float = 0
    var state: Int32 = 0
    var fingerID: Int32 = 0
    var handID: Int32 = 0
}

/// State bitfield per M5MultitouchSupport (`MTTouchState`):
///   NotTracking 1<<0 · Tracking 1<<1 · Last 1<<2 · Identifying 1<<4 ·
///   Start 1<<8 · Hover 1<<9
enum MTTouchBits {
    static let notTracking: Int32 = 0x001
    static let tracking: Int32    = 0x002
    static let last: Int32        = 0x004
    static let identifying: Int32 = 0x010
    static let start: Int32       = 0x100
    static let hover: Int32       = 0x200
}

/// MultitouchSupport contact-frame callback. Verified live against the real
/// framework (per-finger `fingerID`s, counts and timestamps match hardware)
/// with this exact `@convention(c)` layout.
typealias MTContactCallback = @convention(c) (
    _ device: MTDeviceRef,
    _ touches: UnsafeRawPointer,
    _ count: Int32,
    _ timestamp: Double,
    _ frame: Int32,
    _ refcon: UnsafeMutableRawPointer?
) -> Int32

// MARK: - Public touch model

/// One finger, normalized to the trackpad's logical area.
/// Coordinates are 0...1 with y UP: 1.0 is the physical top edge of the
/// trackpad (the side closest to the keyboard), matching every zone in the
/// app. `majorAxis` is the contact width in points, used for hover filters.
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
        let deviceStop: @convention(c) (MTDeviceRef) -> Void
        let registerFn: @convention(c) (
            MTDeviceRef,
            UInt32, UInt32,
            MTContactCallback?,
            UnsafeMutableRawPointer?
        ) -> Bool
        let unregisterFn: @convention(c) (MTDeviceRef, UInt32, UInt32) -> Void
        let getMaxArea: @convention(c) (MTDeviceRef, UnsafeMutablePointer<CGFloat>, UnsafeMutablePointer<CGFloat>) -> Void
        /// Absent-safe: some framework builds omit these; callers fall back.
        let isTrackpad: ((MTDeviceRef) -> Bool)?
        let copyDescription: ((MTDeviceRef, String) -> String?)?
    }

    static let shared: Fns? = load()

    private static func load() -> Fns? {
        guard let handle = dlopen(
            "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",
            RTLD_LAZY
        ) else { return nil }

        func sym<T>(_ name: String, _ type: T.Type) -> T? {
            guard let ptr = dlsym(handle, name) else { return nil }
            return unsafeBitCast(ptr, to: T.self)
        }

        // The six workhorses are mandatory; the two introspection helpers
        // are optional with typed fallbacks so a missing symbol never takes
        // the whole reader down.
        guard let createList = sym("MTDeviceCreateList",
            (@convention(c) () -> Unmanaged<CFArray>?).self),
            let deviceStart = sym("MTDeviceStart",
            (@convention(c) (MTDeviceRef, Int32) -> Int32).self),
            let deviceStop = sym("MTDeviceStop",
            (@convention(c) (MTDeviceRef) -> Void).self),
            let registerFn = sym("MTRegisterContactFrameCallback",
            (@convention(c) (MTDeviceRef, UInt32, UInt32, MTContactCallback?,
                UnsafeMutableRawPointer?) -> Bool).self),
            let unregisterFn = sym("MTUnregisterContactFrameCallback",
            (@convention(c) (MTDeviceRef, UInt32, UInt32) -> Void).self),
            let getMaxArea = sym("MTDeviceGetMaxArea",
            (@convention(c) (MTDeviceRef, UnsafeMutablePointer<CGFloat>,
                UnsafeMutablePointer<CGFloat>) -> Void).self)
        else { return nil }

        typealias RawIsTrackpad = @convention(c) (MTDeviceRef) -> Bool
        let isTrackpad: ((MTDeviceRef) -> Bool)? =
            sym("MTDeviceIsTrackpad", RawIsTrackpad.self).map { raw in { raw($0) } }

        // Raw C symbol: MTDeviceCopyDeviceDescription(device, key) -> CFString
        typealias RawCopyDesc = @convention(c) (
            MTDeviceRef, CFString
        ) -> Unmanaged<CFString>?
        let copyDescription: ((MTDeviceRef, String) -> String?)?
        if let raw = sym("MTDeviceCopyDeviceDescription", RawCopyDesc.self) {
            copyDescription = { dev, key in
                guard let cf = raw(dev, key as CFString) else { return nil }
                return cf.takeRetainedValue() as String
            }
        } else {
            copyDescription = nil
        }

        return Fns(createList: createList, deviceStart: deviceStart,
                   deviceStop: deviceStop, registerFn: registerFn,
                   unregisterFn: unregisterFn, getMaxArea: getMaxArea,
                   isTrackpad: isTrackpad, copyDescription: copyDescription)
    }
}

// MARK: - C trampoline

/// The C callback cannot capture context, so it forwards to the singleton.
/// Fires on a high-priority MultitouchSupport dispatch queue — readers must
/// not block.
private let mtTouchCallback: MTContactCallback = { _, touchesPtr, count, timestamp, _, _ in
    guard count > 0 else { return 0 }
    let base = touchesPtr.bindMemory(to: MTTouch.self, capacity: Int(count))
    var samples: [TouchSample] = []
    samples.reserveCapacity(Int(count))
    for i in 0..<Int(count) {
        let t = base[i]
        if t.fingerID < 0 { continue }
        samples.append(TouchSample(
            x: Double(t.position.x),
            y: Double(t.position.y),
            fingerID: t.fingerID,
            state: t.state,
            majorAxis: Double(t.majorAxis),
            timestamp: timestamp
        ))
    }
    MTReader.shared.publish(samples, timestamp: timestamp)
    return 0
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
    private var trackpadMaxX: CGFloat = 120   // fallback: typical MBP mm extents
    private var trackpadMaxY: CGFloat = 75
    private var sawDevice: Bool

    private var heartbeat: DispatchSourceTimer?

    var isActive: Bool { !startedDevices.isEmpty }
    /// True once any device has ever been seen — lets the probe take its
    /// fast path and stops poking the driver needlessly.
    var devicePresent: Bool { sawDevice }
    /// Physical trackpad extents in points, used to normalize raw coords.
    var trackpadSize: CGSize {
        CGSize(width: Double(trackpadMaxX), height: Double(trackpadMaxY))
    }

    private init() {
        fns = MultitouchLibrary.shared
        let devices = Self.scanDevices(fns)
        sawDevice = !devices.isEmpty
        FailSafe.register { [weak self] in self?.stop() }
    }

    /// Begin streaming. Returns false if the framework is unavailable or no
    /// device is visible yet (permissions) — the caller should keep the
    /// probe timer running in that case.
    @discardableResult
    func start() -> Bool {
        guard let fns else { return false }
        if isActive { return true }

        var devices = Self.scanDevices(fns)
        if devices.isEmpty {
            // Input Monitoring may have just been granted; re-scan once.
            devices = Self.scanDevices(fns, force: true)
        }
        guard !devices.isEmpty else { return false }
        sawDevice = true

        configureSize(from: devices[0], fns: fns)
        for dev in devices {
            _ = fns.registerFn(dev, 0, 0xFFFFFFFF, mtTouchCallback, nil)
            _ = fns.deviceStart(dev, 0)
        }
        startedDevices = devices

        // Tap loss / device reset after sleep is common; re-assert the
        // registration periodically. Cheap and idempotent.
        let hb = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        hb.schedule(deadline: .now() + 30, repeating: 30)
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
            fns.unregisterFn(dev, 0, 0xFFFFFFFF)
            fns.deviceStop(dev)
        }
        startedDevices = []
    }

    /// Re-arm after sleep or tap resets without touching permission state.
    private func refreshRegistrations() {
        guard let fns, !startedDevices.isEmpty else { return }
        for dev in startedDevices {
            _ = fns.registerFn(dev, 0, 0xFFFFFFFF, mtTouchCallback, nil)
            _ = fns.deviceStart(dev, 0)
        }
    }

    /// Force a fresh driver scan (used by the probe timer after permission
    /// changes). If devices appear and none were started, adopts them.
    func retryScan() {
        guard let fns else { return }
        let devices = Self.scanDevices(fns, force: true)
        guard !devices.isEmpty else { return }
        sawDevice = true
        configureSize(from: devices[0], fns: fns)
        if startedDevices.isEmpty {
            _ = start()
        } else {
            refreshRegistrations()
        }
    }

    /// Human-readable identifier for the permission UI ("MacBook Pro" style
    /// strings from the driver). "" when unknown.
    func deviceDescription() -> String {
        guard let fns else { return "" }
        let devices = startedDevices.isEmpty ? Self.scanDevices(fns) : startedDevices
        guard let first = devices.first else { return "" }
        if let desc = fns.copyDescription?(first, "device-user-name"), !desc.isEmpty {
            return desc
        }
        return ""
    }

    // MARK: Publishing

    fileprivate func publish(_ raw: [TouchSample], timestamp: TimeInterval) {
        // Raw path first (pointer mode): un-normalized, framework queue.
        if let rawSink {
            rawSink(raw, timestamp)
        }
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

    private func configureSize(from device: MTDeviceRef, fns: MultitouchLibrary.Fns) {
        var x: CGFloat = 0, y: CGFloat = 0
        fns.getMaxArea(device, &x, &y)
        // The driver reports millimetres; typical built-ins are 100-140 wide.
        // Anything wildly different (a large external trackpad) still works
        // because we normalize by whatever the device reports.
        if x > 10, y > 10 {
            trackpadMaxX = x
            trackpadMaxY = y
        }
    }

    /// Normalize + filter raw hardware data into the app's coordinate space.
    /// y is flipped to UP; NotTracking/Hover samples are dropped.
    private func normalize(_ s: TouchSample) -> TouchSample? {
        let bits = s.state
        if bits & MTTouchBits.notTracking != 0 || bits & MTTouchBits.hover != 0 {
            return nil
        }
        let size = trackpadSize
        guard size.width > 1, size.height > 1 else { return nil }
        let x = s.x / size.width
        let y = s.y / size.height
        // Allow a small overshoot beyond the edges, then clamp.
        guard x >= -0.05, x <= 1.05, y >= -0.05, y <= 1.05 else { return nil }
        var out = s
        out.x = min(max(x, 0), 1)
        out.y = min(max(1 - y, 0), 1)   // flip to y-UP
        return out
    }

    // MARK: Device scanning (permission-sensitive)

    /// One `MTDeviceCreateList` call. `force` skips the cheap cached path so
    /// the probe can keep poking the driver after permission changes.
    static func probeDeviceCount() -> Int {
        scanDevices(MultitouchLibrary.shared, force: true).count
    }

    private static func scanDevices(_ fns: MultitouchLibrary.Fns?,
                                    force: Bool = false) -> [MTDeviceRef] {
        guard let fns else { return [] }
        guard let cf = fns.createList()?.takeRetainedValue() else { return [] }
        let count = CFArrayGetCount(cf)
        var out: [MTDeviceRef] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(cf, i) else { continue }
            let device = UnsafeMutableRawPointer(mutating: raw)
            // Filter non-trackpad digitizers when the API exists.
            if let isTP = fns.isTrackpad, !isTP(device) { continue }
            out.append(device)
        }
        return out
    }
}
