import SwiftUI
import AppKit

/// Status and setup for Accessibility, Input Monitoring and the private
/// multitouch framework. Reads PermissionManager on the main actor.
struct PermissionsTab: View {
    @StateObject private var model = PermissionStatusModel()
    @State private var relaunching = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSection(
                    title: "Required permissions",
                    footer: "Both permissions are needed: the event tap observes the trigger key and Control Mode pauses normal trackpad input."
                ) {
                    VStack(spacing: 12) {
                        PermissionRow(
                            title: "Accessibility",
                            symbol: "accessibility",
                            granted: model.accessibilityGranted,
                            required: true,
                            onGrant: { PermissionManager.shared.requestAccessibility() },
                            onOpen: { PermissionManager.shared.openAccessibilitySettings() }
                        )
                        PermissionRow(
                            title: "Input Monitoring",
                            symbol: "waveform",
                            granted: model.inputMonitoringGranted,
                            required: true,
                            onGrant: nil,
                            onOpen: { PermissionManager.shared.openInputMonitoringSettings() }
                        )
                    }
                }

                SettingsSection(
                    title: "Multitouch support",
                    footer: "ControlTrackpad uses Apple's private MultitouchSupport framework to read finger positions. It ships with macOS; no permission is needed."
                ) {
                    HStack(spacing: 8) {
                        Image(systemName: model.multiTouchAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(model.multiTouchAvailable ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                        Text(model.multiTouchAvailable
                            ? "Multitouch device detected"
                            : "No multitouch device available")
                        Spacer()
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        model.refresh()
                    } label: {
                        Label("Re-check", systemImage: "arrow.clockwise")
                    }

                    Spacer()

                    Button("Restart ControlTrackpad") {
                        relaunching = true
                    }
                }
            }
        }
        .onAppear {
            model.start()
            model.refresh()
        }
        .onDisappear { model.stop() }
        .confirmationDialog(
            "Restart the app? New Input Monitoring grants only apply after a restart.",
            isPresented: $relaunching,
            titleVisibility: .visible
        ) {
            Button("Restart") { relaunchApp() }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Relaunches without `launchctl` so the app isn't killed when it exits.
    /// The bundle path is passed as a positional argument instead of being
    /// interpolated into the script, so unusual characters in the path cannot
    /// alter the shell command.
    private func relaunchApp() {
        let bundlePath = Bundle.main.bundlePath
        let script = """
        sleep 1
        exec /usr/bin/open "$0"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script, bundlePath]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            NSWorkspace.shared.open(
                URL(fileURLWithPath: bundlePath, isDirectory: true)
            )
        }
    }
}

// MARK: - Row

private struct PermissionRow: View {
    let title: String
    let symbol: String
    let granted: Bool
    let required: Bool
    let onGrant: (() -> Void)?
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(granted ? Color(nsColor: .systemGreen) : Color(nsColor: .systemRed))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(granted ? "Granted" : (required ? "Required — grant in System Settings" : "Optional"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let onGrant, !granted {
                Button("Request", action: onGrant)
            }
            if !granted {
                Button("Open Settings", action: onOpen)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
        )
    }
}

// MARK: - Model

/// Mirrors the PermissionManager singleton into SwiftUI. While the tab is
/// visible it polls on a timer so granting in System Settings updates the UI.
@MainActor
final class PermissionStatusModel: ObservableObject {
    @Published var accessibilityGranted = false
    @Published var inputMonitoringGranted = false
    @Published var multiTouchAvailable = false

    private var timer: Timer?

    func refresh() {
        PermissionManager.shared.refresh()
        // refresh() may complete its checks asynchronously; pick the values up
        // on the next main-queue pass.
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.accessibilityGranted = PermissionManager.shared.accessibilityGranted
            self.inputMonitoringGranted = PermissionManager.shared.inputMonitoringGranted
            self.multiTouchAvailable = PermissionManager.shared.multiTouchAvailable
        }
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        timer.tolerance = 0.5
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}
