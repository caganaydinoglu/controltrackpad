import SwiftUI

/// Editor for the five slots of the top action bar. Slot order matches the
/// left-to-right position on the trackpad.
struct TopBarTab: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var confirmReset = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSection(
                    title: L10n.t("Action slots", "Eylem yuvaları"),
                    footer: L10n.t(
                        "Actions shown on the top bar. Hover a slot in Control Mode to preview it and dwell briefly to run its action.",
                        "Üst çubukta gösterilen eylemler. Kontrol Modu'nda bir yuvanın üzerinde bekleyerek önizleyin, kısa süre bekleyince eylemi çalışsın.")
                ) {
                    VStack(spacing: 12) {
                        ForEach($settings.topSlots) { $slot in
                            slotRow($slot)
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button(L10n.t("Reset to defaults", "Varsayılanlara sıfırla"), role: .destructive) {
                        confirmReset = true
                    }
                }
            }
        }
        .confirmationDialog(
            L10n.t("Reset the five slots to their default actions?", "Beş yuva varsayılan eylemlerine sıfırlansın mı?"),
            isPresented: $confirmReset,
            titleVisibility: .visible
        ) {
            Button(L10n.t("Reset", "Sıfırla"), role: .destructive) {
                settings.topSlots = AppSettings.defaultSlots
            }
            Button(L10n.t("Cancel", "İptal"), role: .cancel) {}
        }
    }

    @ViewBuilder
    private func slotRow(_ slot: Binding<TopSlot>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbolName(for: slot.wrappedValue.action))
                .font(.title3)
                .foregroundStyle(slot.wrappedValue.action.kind == .none ? Color.secondary : Color.primary)
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 6) {
                TextField(L10n.t("Slot name", "Yuva adı"), text: slot.label)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .frame(maxWidth: 160, alignment: .leading)
                ActionEditor(action: slot.action)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
        )
    }

    private func symbolName(for action: ActionConfig) -> String {
        switch action.kind {
        case .none: return "circle.dashed"
        case .preset:
            return PresetAction(rawValue: action.value)?.symbolName ?? "questionmark.circle"
        case .openApp:
            if action.value.isEmpty { return "app.dashed" }
            return "app"
        case .shortcut: return "keyboard"
        case .shell: return "terminal"
        }
    }
}
