import Foundation
import ServiceManagement
import SwiftUI

/// Thin wrapper around `SMAppService.mainApp` login-item registration.
///
/// `SMAppService` requires the app to be a proper bundle with a bundle
/// identifier; plain SPM dev builds are not, so every entry point degrades
/// gracefully instead of trapping.
enum LaunchAtLogin {
    /// Whether the app is registered as a login item.
    static var isEnabled: Bool {
        guard isAvailable else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    /// Reason the toggle cannot be used (nil when it can).
    static var isUnavailableReason: String? {
        guard isAvailable else {
            return L10n.t("Unavailable in development builds; login items require a signed app bundle.", "Geliştirme derlemelerinde kullanılamaz; giriş öğeleri imzalı bir uygulama paketi gerektirir.")
        }
        return nil
    }

    static var statusText: String {
        guard isAvailable else { return L10n.t("Unavailable", "Kullanılamıyor") }
        switch SMAppService.mainApp.status {
        case .enabled: return L10n.t("On", "Açık")
        case .requiresApproval: return L10n.t("Needs approval in Login Items", "Giriş Öğeleri’nde onay gerekiyor")
        case .notRegistered: return L10n.t("Off", "Kapalı")
        case .notFound: return L10n.t("Not found", "Bulunamadı")
        @unknown default: return L10n.t("Unknown", "Bilinmiyor")
        }
    }

    /// Binding for a Toggle; writes flip the registration.
    static var binding: Binding<Bool> {
        Binding(
            get: { isEnabled },
            set: { setEnabled($0) }
        )
    }

    static func setEnabled(_ enabled: Bool) {
        guard isAvailable else { return }
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            NSLog("ControlTrackpad: login item update failed: \(error.localizedDescription)")
        }
    }

    private static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil
    }
}
