import SwiftUI

/// Tabs shown in the settings window.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case zones = "Zones"
    case topBar = "Top Bar"
    case gestures = "Gestures"
    case permissions = "Permissions"
    case about = "About"

    var id: String { rawValue }

    /// Localized tab title shown in the settings window.
    var title: String {
        switch self {
        case .general: return L10n.t("General", "Genel")
        case .zones: return L10n.t("Zones", "Bölgeler")
        case .topBar: return L10n.t("Top Bar", "Üst Çubuk")
        case .gestures: return L10n.t("Gestures", "Hareketler")
        case .permissions: return L10n.t("Permissions", "İzinler")
        case .about: return L10n.t("About", "Hakkında")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .zones: return "rectangle.inset.filled"
        case .topBar: return "menubar.rectangle"
        case .gestures: return "hand.draw"
        case .permissions: return "lock.shield"
        case .about: return "info.circle"
        }
    }
}

/// Root tab view of the settings window.
struct SettingsRootView: View {
    @EnvironmentObject private var selection: SettingsSelection
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        TabView(selection: $selection.tab) {
            GeneralTab()
                .tabItem { Label(SettingsTab.general.title, image: SettingsTab.general.symbol) }
                .tag(SettingsTab.general)

            ZonesTab()
                .tabItem { Label(SettingsTab.zones.title, image: SettingsTab.zones.symbol) }
                .tag(SettingsTab.zones)

            TopBarTab()
                .tabItem { Label(SettingsTab.topBar.title, image: SettingsTab.topBar.symbol) }
                .tag(SettingsTab.topBar)

            GesturesTab()
                .tabItem { Label(SettingsTab.gestures.title, image: SettingsTab.gestures.symbol) }
                .tag(SettingsTab.gestures)

            PermissionsTab()
                .tabItem { Label(SettingsTab.permissions.title, image: SettingsTab.permissions.symbol) }
                .tag(SettingsTab.permissions)

            AboutTab()
                .tabItem { Label(SettingsTab.about.title, image: SettingsTab.about.symbol) }
                .tag(SettingsTab.about)
        }
        .padding(20)
        .frame(width: 720, height: 520)
        .environmentObject(settings)
    }
}

/// Reusable card section with a title, optional footer, and consistent spacing.
struct SettingsSection<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            content
            if let footer {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color(nsColor: .separatorColor))
        )
    }
}
