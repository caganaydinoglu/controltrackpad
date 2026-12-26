import SwiftUI

struct AboutTab: View {
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "hand.draw")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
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

                SettingsSection(
                    title: "About",
                    footer: "This app uses Apple's private MultitouchSupport framework to read finger positions. It is not distributed through the Mac App Store and works best on recent macOS versions."
                ) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                        GridRow {
                            Text("Source")
                                .foregroundStyle(.secondary)
                            Link(destination: URL(string: "https://github.com/controltrackpad/controltrackpad")!) {
                                Text("github.com/controltrackpad/controltrackpad")
                            }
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
