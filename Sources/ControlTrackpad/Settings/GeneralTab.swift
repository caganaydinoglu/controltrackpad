import ServiceManagement
import SwiftUI

/// Overall behavior: trigger key, enabled features, launch at login.
struct GeneralTab: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSection(
                    title: L10n.t("Trigger", "Tetikleyici"),
                    footer: L10n.t(
                        "Hold this key to enter Control Mode. Release it (or lift your fingers) to leave Control Mode.",
                        "Kontrol Modu'na girmek için bu tuşu basılı tutun. Kontrol Modu'ndan çıkmak için tuşu bırakın (ya da parmaklarınızı kaldırın).")
                ) {
                    LabeledContent(L10n.t("Trigger key", "Tetikleyici tuş")) {
                        Picker(L10n.t("Trigger key", "Tetikleyici tuş"), selection: $settings.triggerKey) {
                            ForEach(TriggerKey.allCases) { key in
                                Text(key.displayName).tag(key)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }

                SettingsSection(title: L10n.t("Features", "Özellikler")) {
                    Toggle(L10n.t("Volume slider (right edge)", "Ses kaydırıcısı (sağ kenar)"), isOn: $settings.volumeEnabled)
                    Toggle(L10n.t("Brightness slider (left edge)", "Parlaklık kaydırıcısı (sol kenar)"), isOn: $settings.brightnessEnabled)
                    Toggle(L10n.t("Top action bar", "Üst eylem çubuğu"), isOn: $settings.topBarEnabled)
                    Toggle(L10n.t("Media seek (bottom edge)", "Medya arama (alt kenar)"), isOn: $settings.seekEnabled)
                    Toggle(L10n.t("Gesture shortcuts", "Hareket kısayolları"), isOn: $settings.gesturesEnabled)
                }

                SettingsSection(title: L10n.t("Interface", "Arayüz")) {
                    LabeledContent(L10n.t("Language", "Dil")) {
                        Picker(L10n.t("Language", "Dil"), selection: $settings.language) {
                            ForEach(AppLanguage.allCases) { language in
                                Text(language.displayName).tag(language)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    Toggle(L10n.t("Show zone guide overlay in Control Mode", "Kontrol Modu'nda bölge rehberi katmanını göster"), isOn: $settings.showGuideOverlay)
                    Toggle(L10n.t("Show HUD feedback", "HUD geri bildirimini göster"), isOn: $settings.showHUD)
                    Toggle(L10n.t("Trackpad haptic feedback", "Trackpad dokunsal geri bildirimi"), isOn: $settings.hapticsEnabled)
                }

                SettingsSection(
                    title: L10n.t("Startup", "Başlangıç"),
                    footer: launchFooter
                ) {
                    LabeledContent(L10n.t("Launch at login", "Girişte aç")) {
                        HStack(spacing: 8) {
                            Toggle(L10n.t("Launch at login", "Girişte aç"), isOn: LaunchAtLogin.binding)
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
        LaunchAtLogin.isUnavailableReason
            ?? L10n.t("Starts ControlTrackpad automatically when you sign in.",
                      "Oturum açtığınızda ControlTrackpad'i otomatik başlatır.")
    }
}
