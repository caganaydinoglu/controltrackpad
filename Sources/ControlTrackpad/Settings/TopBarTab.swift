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
                    title: "Action slots",
                    footer: "Actions shown on the top bar. Touch a slot area in Control Mode to run its action."
                ) {
                    VStack(spacing: 12) {
                        ForEach($settings.topSlots) { $slot in
                            slotRow($slot)
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("Reset to defaults", role: .destructive) {
                        confirmReset = true
                    }
                }
            }
        }
        .confirmationDialog(
            "Reset the five slots to their default actions?",
            isPresented: $confirmReset,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) {
                settings.topSlots = AppSettings.defaultSlots
            }
            Button("Cancel", role: .cancel) {}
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
                TextField("Slot name", text: slot.label)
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
