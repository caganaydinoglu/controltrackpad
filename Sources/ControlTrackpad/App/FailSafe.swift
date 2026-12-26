import AppKit
import CoreGraphics

/// Last-resort restoration of the pointer and system state.
///
/// The app manipulates user input (suppressed cursor, pointer warps), so every
/// exit path must leave the machine in a clean state.
enum FailSafe {
    private static var didInstall = false
    private static let signalSources = [SIGINT, SIGTERM, SIGHUP].map { MutableWrappedSignalSource(sig: $0) }

    /// Installs exit/terminate observers and signal handlers. Call once on the main thread.
    static func install(onReset: @escaping () -> Void) {
        guard !didInstall else { return }
        didInstall = true

        let notificationCenter = NSWorkspace.shared.notificationCenter
        notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { _ in onReset() }
        notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { _ in onReset() }
        notificationCenter.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in onReset() }

        // SIGINT/SIGTERM/SIGHUP: reset synchronously, then exit with the default behavior.
        for source in signalSources {
            source.install {
                onReset()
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
