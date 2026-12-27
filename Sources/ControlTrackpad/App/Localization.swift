import Foundation

/// App language preference. `.system` follows the macOS preferred language
/// (Turkish when the system is Turkish, English otherwise).
enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system
    case english
    case turkish

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L10n.t("System", "Sistem")
        case .english: return "English"
        case .turkish: return "Türkçe"
        }
    }
}

/// Tiny two-string localizer. Every user-facing string is written as
/// `L10n.t("English", "Türkçe")`; the active language comes from
/// `AppSettings.shared.language`.
enum L10n {
    static var isTurkish: Bool {
        switch AppSettings.shared.language {
        case .english:
            return false
        case .turkish:
            return true
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return preferred.lowercased().hasPrefix("tr")
        }
    }

    static func t(_ english: String, _ turkish: String) -> String {
        isTurkish ? turkish : english
    }
}
