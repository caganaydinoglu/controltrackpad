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
                    title: L10n.t("Required permissions", "Gerekli izinler"),
                    footer: L10n.t(
                        "Both permissions are needed: the event tap observes the trigger key and Control Mode pauses normal trackpad input.",
                        "İki izin de gereklidir: event tap tetikleyici tuşu izler ve Kontrol Modu normal trackpad girişini duraklatır.")
                ) {
                    VStack(spacing: 12) {
                        PermissionRow(
                            title: L10n.t("Accessibility", "Erişilebilirlik"),
                            symbol: "accessibility",
                            granted: model.accessibilityGranted,
                            required: true,
                            onGrant: { PermissionManager.shared.requestAccessibility() },
                            onOpen: { PermissionManager.shared.openAccessibilitySettings() }
                        )
                        PermissionRow(
                            title: L10n.t("Input Monitoring", "Giriş İzleme"),
                            symbol: "waveform",
                            granted: model.inputMonitoringGranted,
                            required: true,
                            onGrant: nil,
                            onOpen: { PermissionManager.shared.openInputMonitoringSettings() }
                        )
                    }
                }

                SettingsSection(
                    title: L10n.t("Multitouch support", "Çok dokunmatik destek"),
                    footer: L10n.t(
                        "ControlTrackpad uses Apple's private MultitouchSupport framework to read finger positions. It ships with macOS; no permission is needed.",
                        "ControlTrackpad parmak konumlarını okumak için Apple'ın özel MultitouchSupport çerçevesini kullanır. macOS ile birlikte gelir; ek izin gerekmez.")
                ) {
                    HStack(spacing: 8) {
                        Image(systemName: model.multiTouchAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(model.multiTouchAvailable ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                        Text(model.multiTouchAvailable
                            ? L10n.t("Multitouch device detected", "Çok dokunmatik cihaz bulundu")
                            : L10n.t("No multitouch device available", "Kullanılabilir çok dokunmatik cihaz yok"))
                        Spacer()
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        model.refresh()
                    } label: {
                        Label(L10n.t("Re-check", "Yeniden denetle"), systemImage: "arrow.clockwise")
                    }

                    Spacer()

                    Button(L10n.t("Restart ControlTrackpad", "ControlTrackpad'i yeniden başlat")) {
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
            L10n.t("Restart the app? New Input Monitoring grants only apply after a restart.",
                   "Uygulama yeniden başlatılsın mı? Yeni Giriş İzleme izinleri ancak yeniden başlatmadan sonra etkin olur."),
            isPresented: $relaunching,
            titleVisibility: .visible
        ) {
            Button(L10n.t("Restart", "Yeniden Başlat")) { relaunchApp() }
            Button(L10n.t("Cancel", "İptal"), role: .cancel) {}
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
                Text(granted
                     ? L10n.t("Granted", "Verildi")
                     : (required
                        ? L10n.t("Required — grant in System Settings", "Gerekli — Sistem Ayarları'ndan verin")
                        : L10n.t("Optional", "İsteğe bağlı")))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let onGrant, !granted {
                Button(L10n.t("Request", "İste"), action: onGrant)
            }
            if !granted {
                Button(L10n.t("Open Settings", "Ayarları Aç"), action: onOpen)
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
