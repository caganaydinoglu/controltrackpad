import AppKit
import SwiftUI

struct AboutTab: View {
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    /// App icon from the bundle; falls back to an SF Symbol when running
    /// unbundled (e.g. `swift run`), where no .icns is available.
    @ViewBuilder
    private var appIcon: some View {
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") != nil,
           let icon = NSApp.applicationIconImage {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 72, height: 72)
        } else {
            Image(systemName: "hand.draw")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                appIcon
                    .padding(.top, 8)

                VStack(spacing: 4) {
                    Text("ControlTrackpad")
                        .font(.title2.bold())
                    Text(L10n.t("Version \(version)", "Sürüm \(version)"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Text(L10n.t("Trackpad gestures and an on-trackpad action bar, triggered by a hold key.", "Bir tuşu basılı tutarak tetiklenen trackpad hareketleri ve trackpad üstü eylem çubuğu."))
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)

                Link(destination: URL(string: "https://github.com/caganaydinoglu")!) {
                    Text(L10n.t("Created by Çağan Aydınoğlu", "Geliştiren: Çağan Aydınoğlu"))
                        .font(.callout.weight(.medium))
                }

                SettingsSection(
                    title: L10n.t("About", "Hakkında"),
                    footer: L10n.t(
                        "This app uses Apple's private MultitouchSupport framework to read finger positions. It is not distributed through the Mac App Store and works best on recent macOS versions.",
                        "Bu uygulama parmak konumlarını okumak için Apple'ın özel MultitouchSupport çerçevesini kullanır. Mac App Store üzerinden dağıtılmaz ve en iyi sonucu güncel macOS sürümlerinde verir.")
                ) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                        GridRow {
                            Text(L10n.t("Source", "Kaynak"))
                                .foregroundStyle(.secondary)
                            Link(destination: URL(string: "https://github.com/caganaydinoglu/controltrackpad")!) {
                                Text("github.com/caganaydinoglu/controltrackpad")
                            }
                        }
                        GridRow {
                            Text(L10n.t("Author", "Geliştirici"))
                                .foregroundStyle(.secondary)
                            Text("Çağan Aydınoğlu")
                        }
                        GridRow {
                            Text(L10n.t("License", "Lisans"))
                                .foregroundStyle(.secondary)
                            Text("MIT")
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
    }
}
