import SwiftUI

/// Edge and top-zone tuning with a live trackpad preview.
struct ZonesTab: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSection(
                    title: L10n.t("Sensitivity", "Hassasiyet"),
                    footer: L10n.t(
                        "Thresholds are a share of the trackpad surface. Smaller edge bands are easier to trigger by accident; larger bands need a firmer reach to the edge.",
                        "Eşikler trackpad yüzeyinin oranıdır. Küçük kenar bantları yanlışlıkla tetiklenmeye daha yatkındır; büyük bantlar kenara daha sağlam uzanmayı gerektirir.")
                ) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                        GridRow {
                            Text(L10n.t("Edge band width", "Kenar bandı genişliği"))
                            Slider(value: $settings.edgeThreshold, in: 0.05...0.30)
                            Text(settings.edgeThreshold, format: .percent.precision(.fractionLength(0)))
                                .font(.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                        GridRow {
                            Text(L10n.t("Top zone height", "Üst bölge yüksekliği"))
                            Slider(value: $settings.topThreshold, in: 0.70...0.92)
                            Text(settings.topThreshold, format: .percent.precision(.fractionLength(0)))
                                .font(.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                        GridRow {
                            Text(L10n.t("Bottom zone height", "Alt bölge yüksekliği"))
                            Slider(value: $settings.bottomThreshold, in: 0.08...0.30)
                            Text(settings.bottomThreshold, format: .percent.precision(.fractionLength(0)))
                                .font(.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }

                SettingsSection(
                    title: L10n.t("Zone preview", "Bölge önizlemesi"),
                    footer: L10n.t("Approximate layout of the Control Mode zones on your trackpad.",
                                   "Kontrol Modu bölgelerinin trackpad'inizdeki yaklaşık yerleşimi.")
                ) {
                    TrackpadZonePreview(
                        edgeThreshold: settings.edgeThreshold,
                        topThreshold: settings.topThreshold,
                        bottomThreshold: settings.bottomThreshold
                    )
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

/// Schematic top-down drawing of the trackpad with its Control Mode zones.
/// Geometry uses the same normalized coordinates as the engine (y = 0 at the
/// bottom edge, matching the multitouch driver).
struct TrackpadZonePreview: View {
    var edgeThreshold: Double
    var topThreshold: Double
    var bottomThreshold: Double

    var body: some View {
        GeometryReader { proxy in
            // Keep a trackpad-like 1.6:1 aspect ratio inside the given width.
            let width = min(proxy.size.width, 320)
            let height = width / 1.6
            let xMid = (proxy.size.width - width) / 2

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1.5))
                    .frame(width: width, height: height)
                    .offset(x: xMid)

                // Top action bar: normalized y above topThreshold.
                zone(color: .blue, label: L10n.t("Bar", "Çubuk"))
                    .frame(width: width, height: height * (1 - topThreshold))
                    .offset(x: xMid, y: 0)

                // Left edge brightness slider: bottom band of the left edge.
                zone(color: .yellow, label: L10n.t("Bri", "Parl"))
                    .frame(width: width * edgeThreshold, height: height * (1 - topThreshold))
                    .offset(x: xMid, y: height * (1 - topThreshold))

                // Right edge volume slider.
                zone(color: .green, label: L10n.t("Vol", "Ses"))
                    .frame(width: width * edgeThreshold, height: height * (1 - topThreshold))
                    .offset(x: xMid + width * (1 - edgeThreshold), y: height * (1 - topThreshold))

                // Bottom seek strip.
                zone(color: .purple, label: L10n.t("Seek", "Ara"))
                    .frame(width: width, height: height * bottomThreshold)
                    .offset(x: xMid, y: height * (1 - bottomThreshold))

                // Center gesture area.
                Text(L10n.t("Gesture area", "Hareket alanı"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: width * (1 - 2 * edgeThreshold), height: height * (1 - topThreshold - bottomThreshold))
                    .offset(
                        x: xMid + width * edgeThreshold,
                        y: height * (1 - topThreshold) + height * bottomThreshold
                    )
            }
            .frame(width: proxy.size.width, height: max(height, proxy.size.height))
        }
        .frame(height: 160)
    }

    private func zone(color: Color, label: String) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(color.opacity(0.25))
            .overlay(
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(color)
            )
    }
}
