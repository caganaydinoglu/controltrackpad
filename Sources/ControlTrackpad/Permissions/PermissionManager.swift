import AppKit
import ApplicationServices

/// Accessibility / Input Monitoring permission state and System Settings deep links.
///
/// The event tap needs Accessibility to *listen* and Input Monitoring to
/// *swallow* trackpad events while Control is held.
final class PermissionManager {
    static let shared = PermissionManager()

    private(set) var accessibilityGranted = false
    private(set) var inputMonitoringGranted = false
    private(set) var multiTouchAvailable = false

    var onChange: (() -> Void)?

    private init() {
        refresh()
    }

    func refresh() {
        let ax = AXIsProcessTrusted()
        let im = Self.checkInputMonitoring()
        let mt = MTReader.shared.devicePresent || TrackpadProbe.shared.status == .available
        DispatchQueue.main.async {
            let changed = self.accessibilityGranted != ax
                || self.inputMonitoringGranted != im
                || self.multiTouchAvailable != mt
            self.accessibilityGranted = ax
            self.inputMonitoringGranted = im
            self.multiTouchAvailable = mt
            if changed { self.onChange?() }
        }
    }

    /// Poll permissions for a short window; used after the user visits System Settings.
    func pollForChanges(timeout: TimeInterval = 30, interval: TimeInterval = 1) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(timeout)
            let wasAX = self.accessibilityGranted
            let wasIM = self.inputMonitoringGranted
            while Date() < deadline {
                self.refresh()
                if self.accessibilityGranted != wasAX || self.inputMonitoringGranted != wasIM { return }
                Thread.sleep(forTimeInterval: interval)
            }
        }
    }

    // MARK: - Requests / deep links

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func openInputMonitoringSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    // MARK: - Private

    /// Input Monitoring has no public API. IOHIDCheckAccess reports the .listen
    /// right, which is exactly what the event tap needs.
    private static func checkInputMonitoring() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    private func open(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}
