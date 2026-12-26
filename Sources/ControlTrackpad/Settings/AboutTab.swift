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
                    Text("Version \(version)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Text("Trackpad gestures and an on-trackpad action bar, triggered by a hold key.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)

                Link(destination: URL(string: "https://github.com/caganaydinoglu")!) {
                    Text("Created by Çağan Aydınoğlu")
                        .font(.callout.weight(.medium))
                }

                SettingsSection(
                    title: "About",
                    footer: "This app uses Apple's private MultitouchSupport framework to read finger positions. It is not distributed through the Mac App Store and works best on recent macOS versions."
                ) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                        GridRow {
                            Text("Source")
                                .foregroundStyle(.secondary)
                            Link(destination: URL(string: "https://github.com/caganaydinoglu/controltrackpad")!) {
                                Text("github.com/caganaydinoglu/controltrackpad")
                            }
                        }
                        GridRow {
                            Text("Author")
                                .foregroundStyle(.secondary)
                            Text("Çağan Aydınoğlu")
                        }
                        GridRow {
                            Text("License")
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
