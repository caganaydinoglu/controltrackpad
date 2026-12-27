import SwiftUI

/// Preset and custom gesture shapes, each mapped to an action.
struct GesturesTab: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var showRecorder = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSection(
                    title: L10n.t("Preset gestures", "Hazır hareketler"),
                    footer: L10n.t(
                        "One-finger shapes drawn in the center area while holding the trigger key. Turn a preset off to stop it from matching, or set a custom action for it.",
                        "Tetikleyici tuş basılıyken orta alanda tek parmakla çizilen şekiller. Bir hazır hareketi kapatarak eşleşmesini durdurabilir ya da ona özel bir eylem atayabilirsiniz.")
                ) {
                    VStack(spacing: 12) {
                        ForEach(GestureClassifier.presetShapes, id: \.name) { shape in
                            PresetGestureRow(shape: shape)
                        }
                    }
                }

                SettingsSection(
                    title: L10n.t("Custom gestures", "Özel hareketler"),
                    footer: L10n.t(
                        "Shapes you record yourself. Use Verify to check that the recognizer matches your own recording.",
                        "Kendi kaydettiğiniz şekiller. Tanıyıcının kaydınızı eşleştirdiğini kontrol etmek için Doğrula'yı kullanın.")
                ) {
                    VStack(spacing: 12) {
                        if settings.customShapes.isEmpty {
                            Text(L10n.t("No custom gestures yet.", "Henüz özel hareket yok."))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        ForEach($settings.customShapes) { $shape in
                            CustomGestureRow(shape: $shape)
                        }
                        Button {
                            showRecorder = true
                        } label: {
                            Label(L10n.t("Record new gesture…", "Yeni hareket kaydet…"), systemImage: "hand.draw")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showRecorder) {
            ShapeRecorderView()
        }
    }
}

// MARK: - Presets

private struct PresetGestureRow: View {
    @EnvironmentObject private var settings: AppSettings
    let shape: PresetShape

    /// Absent entry = enabled with the default action; `.none` = disabled.
    private var overrideBinding: Binding<ActionConfig> {
        Binding(
            get: { settings.presetShapeOverrides[shape.name] ?? shape.defaultAction },
            set: { settings.presetShapeOverrides[shape.name] = $0 }
        )
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { (settings.presetShapeOverrides[shape.name]?.kind ?? .preset) != .none },
            set: { enabled in
                if enabled {
                    settings.presetShapeOverrides[shape.name] = shape.defaultAction
                } else {
                    settings.presetShapeOverrides[shape.name] = ActionConfig(kind: .none, value: "")
                }
            }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            Toggle(isOn: enabledBinding) {
                Label(shape.displayName, systemImage: shape.symbolName)
                    .labelStyle(.titleAndIcon)
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Spacer(minLength: 12)

            if enabledBinding.wrappedValue {
                ActionEditor(action: overrideBinding)
                    .fixedSize()
            }
        }
    }
}

// MARK: - Custom shapes

private struct CustomGestureRow: View {
    @EnvironmentObject private var settings: AppSettings
    @Binding var shape: CustomShape
    @State private var verification: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "scribble.variable")
                .frame(width: 22)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(shape.name)
                if let verification {
                    Text(verification)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button(L10n.t("Verify", "Doğrula")) { verify() }
            Button(role: .destructive) {
                settings.customShapes.removeAll { $0.id == shape.id }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
        )
    }

    private func verify() {
        let templates = settings.customShapes
            .map { GestureTemplate(name: $0.name, points: $0.points) }
            + GestureClassifier.presetTemplates()
        let result = UnistrokeRecognizer.recognize(points: shape.points, templates: templates)
        if let result {
            let matchName = settings.customShapes.first(where: { $0.name == result.templateName })?.name
                ?? GestureClassifier.presetShapes.first(where: { $0.name == result.templateName })?.displayName
                ?? result.templateName
            verification = L10n.t(
                "Matched \(matchName) — score \(String(format: "%.0f%%", result.score * 100))",
                "\(matchName) ile eşleşti — benzerlik %\(String(format: "%.0f", result.score * 100))")
        } else {
            verification = L10n.t("No match found", "Eşleşme bulunamadı")
        }
    }
}

// MARK: - Recorder

/// Draws a shape with the mouse and stores it as a normalized stroke
/// (0...1, y up — same convention as the trackpad driver).
struct ShapeRecorderView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var points: [StrokePoint] = []
    @State private var name = ""
    @State private var dragging = false
    @State private var action = ActionConfig(kind: .preset, value: PresetAction.playPause.rawValue)

    private let canvasSize = CGSize(width: 240, height: 160)

    private var canSave: Bool {
        guard points.count >= 8 else { return false }
        let xs = points.map(\.x), ys = points.map(\.y)
        return (xs.max()! - xs.min()!) > 0.08 && (ys.max()! - ys.min()!) > 0.08
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.t("Record a gesture", "Bir hareket kaydet"))
                .font(.headline)

            Text(L10n.t("Draw one continuous shape inside the box.", "Kutu içine tek seferde kesintisiz bir şekil çizin."))
                .font(.callout)
                .foregroundStyle(.secondary)

            Canvas { context, size in
                guard points.count > 1 else { return }
                var path = Path()
                path.move(to: canvasPoint(for: points[0], in: size))
                for point in points.dropFirst() {
                    path.addLine(to: canvasPoint(for: point, in: size))
                }
                context.stroke(path, with: .color(.accentColor), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            .frame(width: canvasSize.width, height: canvasSize.height)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1.5)
                    )
            )
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let x = Float(min(max(value.location.x / canvasSize.width, 0), 1))
                        // Flip Y: the canvas is top-down, strokes store y-up.
                        let y = Float(min(max(1 - value.location.y / canvasSize.height, 0), 1))
                        let point = StrokePoint(x: x, y: y)
                        if !dragging {
                            dragging = true
                            points = [point]
                        } else if let last = points.last, hypot(point.x - last.x, point.y - last.y) > 0.01 {
                            points.append(point)
                        }
                    }
                    .onEnded { _ in dragging = false }
            )

            TextField(L10n.t("Gesture name", "Hareket adı"), text: $name)
                .textFieldStyle(.roundedBorder)

            ActionEditor(action: $action)

            HStack {
                Button(L10n.t("Clear", "Temizle")) { points = [] }
                    .disabled(points.isEmpty)
                Spacer()
                Button(L10n.t("Cancel", "İptal"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("Save", "Kaydet")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 300)
    }

    private func canvasPoint(for point: StrokePoint, in size: CGSize) -> CGPoint {
        CGPoint(x: CGFloat(point.x) * size.width, y: (1 - CGFloat(point.y)) * size.height)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        settings.customShapes.append(CustomShape(name: trimmed, points: points, action: action))
        dismiss()
    }
}
