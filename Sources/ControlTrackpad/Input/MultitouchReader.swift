//
//  MultitouchReader.swift
//
//  Raw per-finger trackpad data via the private MultitouchSupport.framework.
//
//  The framework is dlopen'd at runtime and every symbol is loaded lazily so
//  the app keeps working (minus touch features) on machines where the
//  framework is missing or shaped differently.
//
//  Struct layout is pinned to the well-documented reverse-engineered ABI
//  (mhuusko5/M5MultitouchSupport, Kyome22/OpenMultitouchSupport).
//
//  Coordinates: MTTouch positions are in millimetres with origin at the
//  trackpad's top-left. We normalize to 0...1 with y flipped UP, so
//  (0,0) = bottom-left and 1 = top, matching AppKit screen space.
//

import Foundation
import IOKit
import os.log

private let log = Logger(subsystem: "com.controltrackpad.app", category: "multitouch")

// MARK: - ABI

/// Mirrors `MTTouch` (a.k.a. `M5MTTouch`). Field order/size must match the
/// native struct; the frame-parsing callbacks pass arrays of this layout.
struct MTTouch {
    var frame: Int32 = 0
    var timestamp: Double = 0
    var position: CGPoint = .zero          // millimetres, top-left origin
    var velocity: CGPoint = .zero
    var readonlyVector: CGPoint = .zero
    var normalizedVector: CGPoint = .zero
    var normalizedVelocity: CGPoint = .zero
    var totalSize: Float = 0
    var majorAxis: Float = 0
    var minorAxis: Float = 0
    var angle: Float = 0
    var zero1: Float = 0
    var zero2: Float = 0
    var fingerID: Int32 = 0
    var handID: Int32 = 0
    var zFrame: Int32 = 0
    var state: Int32 = 0                    // 1 = up, 2 = down, 3 = moved
}

/// Opaque device handle (it is a CFType managed manually).
typealias MTDeviceRef = OpaquePointer

// C function signatures.
private typealias DeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
private typealias StartFn = @convention(c) (MTDeviceRef) -> Void
private typealias StopFn = @convention(c) (MTDeviceRef) -> Void
private typealias IsRunningFn = @convention(c) (MTDeviceRef) -> Int32
private typealias RegisterFn = @convention(c) (MTDeviceRef, UnsafeMutableRawPointer?) -> Void
private typealias UnregisterFn = @convention(c) (MTDeviceRef) -> Void
private typealias FrameCbSetFn = @convention(c) (MTDeviceRef, ProcessFrameFn?, ProcessFrameFn?) -> Void
private typealias ContactCbSetFn = @convention(c) (
    MTDeviceRef, ContactEnterFn?, ContactLeaveFn?, ContactHoldFn?, ContactMarkedFn?, ContactMarkedEndFn?
) -> Void
private typealias MaxSizeFn = @convention(c) (MTDeviceRef, UnsafeMutablePointer<Double>, UnsafeMutablePointer<Double>) -> Void
private typealias GetDefaultFn = @convention(c) () -> MTDeviceRef?
private typealias DeviceIsTrackpadFn = @convention(c) (MTDeviceRef) -> Bool

typealias ProcessFrameFn = @convention(c) (MTDeviceRef, UnsafeMutableRawPointer?, Int32, UnsafePointer<MTTouch>?, Int32, UnsafeMutableRawPointer?) -> Void
typealias ContactEnterFn = @convention(c) (MTDeviceRef, UnsafeMutableRawPointer?, UnsafePointer<MTTouch>?, UnsafeMutableRawPointer?) -> Void
typealias ContactLeaveFn = ContactEnterFn
typealias ContactHoldFn = ContactEnterFn
typealias ContactMarkedFn = ContactEnterFn
typealias ContactMarkedEndFn = ContactEnterFn

// MARK: - Sample

/// One finger, normalized to 0...1 with y increasing toward the TOP edge.
struct TouchSample: Equatable {
    var x: Double
    var y: Double
    var fingerID: Int
    /// Seconds since the event frame.
    var age: Double
    var majorAxis: Double
}

// MARK: - Library

/// Loads MultitouchSupport.framework and resolves its symbols once.
final class MultitouchLibrary {
    static let shared = MultitouchLibrary()

    private let queue = DispatchQueue(label: "dev.controltrackpad.mtlib")
    private var handle: UnsafeMutableRawPointer?
    /// True once the running process was found in the multitouch registry
    /// (granted Input Monitoring). Checked on a background thread only.
    private var grantedFlag = false

    /// MultitouchSupport exists and its core symbols resolved.
    var isAvailable: Bool { load() != nil }

    /// Whether this process may receive touch data. This is the same check
    /// open-source tools (Hammerspoon, MultitouchViz) use to decide whether
    /// to nudge Input Monitoring. Never call on the main thread while the
    /// tap is being created; use `probeDeviceCount()` from a queue.
    var isGranted: Bool {
        queue.sync { grantedFlag }
    }

    /// Enumerates AppleMultitouchDevice entries in the IORegistry. Returns 0
    /// when Input Monitoring has not been granted to this process.
    func probeDeviceCount() -> Int {
        var iterator = io_iterator_t()
        guard let matching = IOServiceMatching("AppleMultitouchDevice") else { return 0 }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        var count = 0
        var service = IOIteratorNext(iterator)
        while service != 0 {
            IOObjectRelease(service)
            count += 1
            service = IOIteratorNext(iterator)
        }
        return count
    }

    func markGranted() {
        queue.async { self.grantedFlag = true }
    }

    func deviceList() -> [MTDeviceRef] {
        guard let fns = load() else { return [] }
        let raw = fns.createList()
        guard let array = raw?.takeUnretainedValue() as? [AnyObject] else { return [] }
        // The array holds MTDeviceRef CFTypes; reinterpret each element pointer.
        return array.count == 0 ? [] : (0..<array.count).compactMap { i in
            let ptr = Unmanaged.passUnretained(array[i]).toOpaque()
            guard ptr != nil else { return nil }
            return OpaquePointer(ptr)
        }
    }

    func defaultDevice() -> MTDeviceRef? {
        guard let fns = load() else { return nil }
        return fns.getDefault()
    }

    struct Fns {
        let createList: DeviceCreateListFn
        let start: StartFn
        let stop: StopFn
        let isRunning: IsRunningFn
        let register: RegisterFn
        let unregister: UnregisterFn
        let setFrame: FrameCbSetFn
        let setContact: ContactCbSetFn
        let maxSize: MaxSizeFn
        let getDefault: GetDefaultFn
        let isTrackpad: DeviceIsTrackpadFn
    }

    func fns() -> Fns? { load() }

    private func load() -> Fns? {
        queue.sync {
            if let h = handle { return Self.resolve(h) }
            let paths = [
                "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",
                "MultitouchSupport",
            ]
            for path in paths {
                if let h = dlopen(path, RTLD_LAZY), let fns = Self.resolve(h) {
                    handle = h
                    log.info("MultitouchSupport loaded from \(path, privacy: .public)")
                    return fns
                }
            }
            log.warning("MultitouchSupport unavailable — touch features disabled")
            return nil
        }
    }

    private static func resolve(_ handle: UnsafeMutableRawPointer) -> Fns? {
        func fn<T>(_ name: String, _ type: T.Type) -> T? {
            guard let sym = dlsym(handle, name) else { return nil }
            return unsafeBitCast(sym, to: T.self)
        }
        guard
            let createList = fn("MTDeviceCreateList", DeviceCreateListFn.self),
            let start = fn("MTDeviceStart", StartFn.self),
            let stop = fn("MTDeviceStop", StopFn.self),
            let isRunning = fn("MTDeviceIsRunning", IsRunningFn.self),
            let register = fn("MTRegisterContactFrame", RegisterFn.self),
            let unregister = fn("MTUnregisterContactFrame", UnregisterFn.self),
            let setFrame = fn("MTDeviceRegisterFrameProcessor", FrameCbSetFn.self),
            let setContact = fn("MTDeviceRegisterContactFrame", ContactCbSetFn.self),
            let maxSize = fn("MTDeviceGetMaxArea", MaxSizeFn.self),
            let getDefault = fn("MTDeviceGetDefaultDevice", GetDefaultFn.self),
            let isTrackpad = fn("MTDeviceIsTrackpad", DeviceIsTrackpadFn.self)
        else { return nil }
        return Fns(createList: createList, start: start, stop: stop, isRunning: isRunning,
                   register: register, unregister: unregister, setFrame: setFrame,
                   setContact: setContact, maxSize: maxSize, getDefault: getDefault,
                   isTrackpad: isTrackpad)
    }
}

// MARK: - Reader

/// Starts contact callbacks on every multitouch device and publishes
/// normalized finger samples on the main queue.
final class MTReader {
    static let shared = MTReader()

    /// Called on the main queue with the current contacts (empty when all
    /// fingers left the surface).
    var onTouches: (([TouchSample]) -> Void)?

    private(set) var isActive = false

    private let lock = NSLock()
    private var devices: [MTDeviceRef] = []
    private var frameTimestamp = TimeInterval(0)

    func start() {
        guard !isActive else { return }
        guard let fns = MultitouchLibrary.shared.fns() else {
            log.warning("MTReader: MultitouchSupport unavailable")
            return
        }
        let list = MultitouchLibrary.shared.deviceList()
        guard !list.isEmpty else {
            log.notice("MTReader: no multitouch devices visible (grant Input Monitoring)")
            return
        }
        for device in list {
            fns.setFrame(device, Self.frameProcessor, nil)
            fns.setContact(device, Self.contactEnter, Self.contactLeave, Self.contactHold, nil, nil)
            fns.register(device)
            fns.start(device)
        }
        lock.lock()
        devices = list
        isActive = true
        lock.unlock()
        log.info("MTReader active on \(list.count, privacy: .public) device(s)")
    }

    func stop() {
        guard isActive else { return }
        if let fns = MultitouchLibrary.shared.fns() {
            for device in devices {
                fns.stop(device)
                fns.unregister(device)
            }
        }
        lock.lock()
        devices.removeAll()
        isActive = false
        lock.unlock()
        log.info("MTReader stopped")
    }

    // The C callbacks run on a private multitouch thread. Only trivial,
    // lock-guarded work happens there; the SwiftUI/zone logic runs on main.

    private static let frameProcessor: ProcessFrameFn = { _, _, _, touches, count, _ in
        MTReader.shared.handleFrame(touches: touches, count: Int(count))
    }

    private static let contactEnter: ContactEnterFn = { _, _, touch, _ in
        MTReader.shared.handleContact(touch: touch, down: true)
    }

    private static let contactLeave: ContactLeaveFn = { _, _, touch, _ in
        MTReader.shared.handleContact(touch: touch, down: false)
    }

    private static let contactHold: ContactHoldFn = { _, _, _, _ in }

    private func handleFrame(touches: UnsafePointer<MTTouch>?, count: Int) {
        guard count > 0, let touches else { return }
        let dims = trackpadDimensions()
        let norm = Self.normalize(touches: touches, count: count, width: dims.0, height: dims.1)
        lock.lock()
        frameTimestamp = touches[0].timestamp
        lock.unlock()
        dispatch(norm)
    }

    /// Maintains the current-contact set so lifting one finger correctly
    /// shrinks the stream (contact callbacks report single contacts).
    private var contacts: [Int: MTTouch] = [:]
    private let dimsQueue = DispatchQueue(label: "dev.controltrackpad.dims")
    private var cachedDims: (Double, Double)?

    private func handleContact(touch: UnsafePointer<MTTouch>?, down: Bool) {
        guard let touch else { return }
        let t = touch.pointee
        lock.lock()
        if t.state == 1 || !down {
            contacts.removeValue(forKey: Int(t.fingerID))
        } else {
            contacts[Int(t.fingerID)] = t
        }
        let dims = trackpadDimensions()
        let dimsReady = cachedDims != nil
        let snapshot = Array(contacts.values)
        lock.unlock()

        var samples: [TouchSample] = snapshot.map {
            TouchSample(
                x: dimsReady ? $0.position.x / dims.0 : 0.5,
                y: dimsReady ? 1.0 - $0.position.y / dims.1 : 0.5,
                fingerID: Int($0.fingerID),
                age: 0,
                majorAxis: Double($0.majorAxis)
            )
        }
        if !dimsReady {
            // Fallback normalization against a nominal 120x75 mm trackpad.
            samples = snapshot.map {
                TouchSample(x: min(max($0.position.x / 120.0, 0), 1),
                            y: 1.0 - min(max($0.position.y / 75.0, 0), 1),
                            fingerID: Int($0.fingerID), age: 0,
                            majorAxis: Double($0.majorAxis))
            }
        }
        dispatch(samples)
    }

    private func dispatch(_ samples: [TouchSample]) {
        let cb = lock.withLock { onTouches }
        DispatchQueue.main.async { cb?(samples) }
    }

    private func trackpadDimensions() -> (Double, Double) {
        if let c = cachedDims { return c }
        let dims: (Double, Double)
        if let fns = MultitouchLibrary.shared.fns(), let device = devices.first {
            var w = 0.0, h = 0.0
            fns.maxSize(device, &w, &h)
            dims = (w > 1 && h > 1) ? (w, h) : (120.0, 75.0)
        } else {
            dims = (120.0, 75.0)
        }
        cachedDims = dims
        return dims
    }

    static func normalize(touches: UnsafePointer<MTTouch>, count: Int, width: Double, height: Double) -> [TouchSample] {
        guard width > 1, height > 1 else { return [] }
        var out: [TouchSample] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let t = touches[i]
            guard t.state == 2 || t.state == 3 else { continue }
            let x = min(max(Double(t.position.x) / width, 0), 1)
            let y = 1.0 - min(max(Double(t.position.y) / height, 0), 1)
            out.append(TouchSample(x: x, y: y, fingerID: Int(t.fingerID),
                                   age: 0, majorAxis: Double(t.majorAxis)))
        }
        return out
    }

    /// Convenience used by diagnostics.
    func maxFingerCount() -> Int {
        if let fns = MultitouchLibrary.shared.fns(), let device = devices.first {
            var w = 0.0, h = 0.0
            fns.maxSize(device, &w, &h)
            return Int(w.rounded())
        }
        return 0
    }
}

extension NSLock {
    fileprivate func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
