import Foundation

/// Answers "is the multitouch device pipeline usable?" and drives the
/// permission-prompt nudge.
///
/// ControlTrackpad reads raw trackpad data through MultitouchSupport, which
/// is gated by the system's Input Monitoring permission (`kTCCServiceListenEvent`).
/// When that permission is missing (or the prompt was never shown), the
/// private `MTDeviceCreateList` API silently returns an empty list — there is
/// no public API that reports the permission state for this specific service,
/// so absence of devices is ambiguous between "no hardware" and "blocked".
///
/// macOS shows the Input Monitoring prompt only after an app repeatedly and
/// patiently queries the device list. `startProbing()` performs exactly that
/// nudge: it re-queries at a slow interval for a bounded window. The first
/// successful query starts `MTReader`, reports `.available` and stops probing.
///
/// All device access goes through `MTReader.probeDeviceCount()`, which shares
/// MTReader's single `dlopen` handle — this file never loads
/// MultitouchSupport.framework itself.
final class TrackpadProbe {
    static let shared = TrackpadProbe()

    enum Status: Equatable {
        /// Probing has not produced an answer yet.
        case unknown
        /// The device list is still empty after the first nudges. Most
        /// likely Input Monitoring permission is missing and the system
        /// prompt is pending or was dismissed — the UI should keep the
        /// permission banner up. (Assumption: an absent device cannot be
        /// told apart from a blocked query through the private API.)
        case blockedNoPermission
        /// The device list answered; `MTReader` has been started.
        case available
        /// Probing ran the full window and the list stayed empty even after
        /// the nudge — treated as no multitouch hardware.
        case noDevice
    }

    private(set) var status: Status = .unknown {
        didSet {
            guard status != oldValue else { return }
            let callback = lock.withLock { onStatusChange }
            guard let callback else { return }
            let newStatus = status
            DispatchQueue.main.async { callback(newStatus) }
        }
    }

    /// Invoked on the main queue whenever `status` changes.
    var onStatusChange: ((Status) -> Void)? {
        get { lock.withLock { _onStatusChange } }
        set { lock.withLock { _onStatusChange = newValue } }
    }

    private var _onStatusChange: ((Status) -> Void)?

    /// How often the device list is re-queried while nudging. Kept slow on
    /// purpose: the permission prompt appears for patient, low-frequency
    /// polling but not for one-shot or rapid-fire queries.
    static let probeInterval: TimeInterval = 1.5
    /// How long to keep nudging before concluding there is no device.
    static let probeTimeout: TimeInterval = 90

    private let queue = DispatchQueue(label: "dev.controltrackpad.trackpad-probe")
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?

    private init() {}

    // MARK: - Control

    /// Begins (or restarts) the device-list nudge loop. Idempotent: calling
    /// it while already probing is a no-op.
    func startProbing() {
        queue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    /// Cancels the nudge loop. A previously reported `.available` status is
    /// kept; otherwise the status stays wherever probing left it.
    func stopProbing() {
        queue.async { [weak self] in
            self?.timer?.cancel()
            self?.timer = nil
        }
    }

    // MARK: - Probing

    private func startOnQueue() {
        guard timer == nil else { return }

        // Fast path: MTReader already resolved a device (its init performs a
        // single cheap query, and `.available` means a previous probe won).
        // Never leave the device streaming here: the reader starts on demand
        // only while Control is held.
        if MTReader.shared.devicePresent {
            status = .available
            return
        }

        let deadline = Date().addingTimeInterval(Self.probeTimeout)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + Self.probeInterval,
            repeating: Self.probeInterval,
            leeway: .milliseconds(100)
        )
        timer.setEventHandler { [weak self] in
            self?.probe(deadline: deadline)
        }
        self.timer = timer
        timer.resume()
        ctProbeLog("probing started (interval \(Self.probeInterval)s, timeout \(Self.probeTimeout)s)")
    }

    private func probe(deadline: Date) {
        // The nudge itself — same dlopen handle MTReader uses.
        let count = MTReader.probeDeviceCount()

        if count > 0 {
            ctProbeLog("device list answered with \(count) device(s)")
            timer?.cancel()
            timer = nil
            MTReader.shared.refreshAvailability()
            status = .available
            return
        }

        if Date() >= deadline {
            ctProbeLog("device list stayed empty after the full window — noDevice")
            timer?.cancel()
            timer = nil
            status = .noDevice
            return
        }

        // Still empty: report the blocked/no-permission assumption while the
        // nudge continues. This is intentionally not terminal — the status
        // can still move to `.available` when the user grants access.
        if status != .blockedNoPermission {
            status = .blockedNoPermission
        }
    }
}

/// Probe-side mirror of the reader's debug logger; kept private to this file
/// so the two modules stay independently compilable.
private let ctProbeDebugEnabled: Bool = {
    ProcessInfo.processInfo.environment["CONTROLTRACKPAD_DEBUG"] != nil
}()

private func ctProbeLog(_ message: String) {
    guard ctProbeDebugEnabled else { return }
    FileHandle.standardError.write(Data("[ControlTrackpad] probe: \(message)\n".utf8))
}
