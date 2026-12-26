import AppKit
import CoreGraphics

/// Last-resort restoration of the pointer and system state.
///
/// The app manipulates user input (suppressed cursor, pointer warps), so every
/// exit path must leave the machine in a clean state. Components register a
/// reset closure with `register(_:)`; `install(onReset:)` wires the system
/// notifications and signals that call every registered reset.
enum FailSafe {
    private static var didInstall = false
    private static var handlers: [() -> Void] = []
    private static let signalSources = [SIGINT, SIGTERM, SIGHUP].map { MutableWrappedSignalSource(sig: $0) }

    /// Registers a reset closure. Called on the main thread during a reset.
    static func register(_ handler: @escaping () -> Void) {
        handlers.append(handler)
    }

    /// Installs exit/terminate observers and signal handlers. Call once on the main thread.
    static func install(onReset: @escaping () -> Void) {
        guard !didInstall else { return }
        didInstall = true

        let reset: () -> Void = {
            onReset()
            // Snapshot so a handler that unregisters or mutates state is safe.
            let current = handlers
            for handler in current { handler() }
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { _ in reset() }
        workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { _ in reset() }

        // NSApplication notifications are posted on NotificationCenter.default,
        // not on NSWorkspace.shared.notificationCenter.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in reset() }

        // SIGINT/SIGTERM/SIGHUP: reset synchronously, then exit with the default behavior.
        for source in signalSources {
            source.install {
                reset()
                exit(0)
            }
        }
    }
}

/// Wraps a dispatch source that retains its handler until replaced.
private final class MutableWrappedSignalSource {
    private var source: DispatchSourceSignal?
    let sig: Int32

    init(sig: Int32) {
        self.sig = sig
    }

    func install(handler: @escaping () -> Void) {
        Darwin.signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler(handler: handler)
        source.resume()
        self.source = source
    }
}
