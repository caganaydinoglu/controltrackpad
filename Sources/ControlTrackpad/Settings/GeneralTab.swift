import ServiceManagement
import SwiftUI

/// Overall behavior: trigger key, enabled features, launch at login.
struct GeneralTab: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSection(
                    title: "Trigger",
                    footer: "Hold this key to enter Control Mode. The built-in failsafe (hold Control for 2 seconds) always disables Control Mode."
                ) {
                    LabeledContent("Trigger key") {
                        Picker("Trigger key", selection: $settings.triggerKey) {
                            ForEach(TriggerKey.allCases) { key in
                                Text(key.displayName).tag(key)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }

                SettingsSection(title: "Features") {
                    Toggle("Volume slider (left edge)", isOn: $settings.volumeEnabled)
                    Toggle("Brightness slider (right edge)", isOn: $settings.brightnessEnabled)
                    Toggle("Top action bar", isOn: $settings.topBarEnabled)
                    Toggle("Media seek (bottom edge)", isOn: $settings.seekEnabled)
                    Toggle("Gesture shortcuts", isOn: $settings.gesturesEnabled)
                }

                SettingsSection(title: "Interface") {
                    Toggle("Show zone guide overlay in Control Mode", isOn: $settings.showGuideOverlay)
                    Toggle("Show HUD feedback", isOn: $settings.showHUD)
                }

                SettingsSection(
                    title: "Startup",
                    footer: launchFooter
                ) {
                    LabeledContent("Launch at login") {
                        HStack(spacing: 8) {
                            Toggle("Launch at login", isOn: LaunchAtLogin.binding)
                                .labelsHidden()
                            Text(LaunchAtLogin.statusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var launchFooter: String {
        LaunchAtLogin.isUnavailableReason ?? "Starts ControlTrackpad automatically when you sign in."
    }
}
