import AppKit
import SwiftUI

/// Reusable editor for an `ActionConfig`: kind picker plus a contextual
/// value editor (preset picker, app browser, shortcut capture, shell field).
struct ActionEditor: View {
    @Binding var action: ActionConfig

    var body: some View {
        HStack(spacing: 8) {
            Picker(L10n.t("Action", "Eylem"), selection: kindBinding) {
                ForEach(ActionConfig.Kind.allCases, id: \.self) { kind in
                    Text(Self.displayName(for: kind)).tag(kind)
                }
            }
            .labelsHidden()
            .fixedSize()

            switch action.kind {
            case .none:
                Text(L10n.t("No action", "Eylem yok"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .preset:
                Picker(L10n.t("Preset", "Hazır eylem"), selection: presetBinding) {
                    Text(L10n.t("Choose…", "Seç…")).tag(Optional<PresetAction>.none)
                    ForEach(PresetAction.allCases, id: \.self) { preset in
                        Label(preset.displayName, systemImage: preset.symbolName).tag(Optional(preset))
                    }
                }
                .labelsHidden()
                .fixedSize()
            case .openApp:
                HStack(spacing: 6) {
                    TextField(L10n.t("Application path", "Uygulama yolu"), text: valueBinding)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                    Button(L10n.t("Browse…", "Gözat…")) { browseForApp() }
                }
            case .shortcut:
                KeyCaptureField(shortcut: valueBinding)
            case .shell:
                TextField(L10n.t("Shell command", "Kabuk komutu"), text: valueBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
            }
        }
    }

    private var kindBinding: Binding<ActionConfig.Kind> {
        Binding(
            get: { action.kind },
            set: { newKind in
                guard newKind != action.kind else { return }
                action = ActionConfig(kind: newKind, value: "")
            }
        )
    }

    private var valueBinding: Binding<String> {
        Binding(
            get: { action.value },
            set: { action = ActionConfig(kind: action.kind, value: $0) }
        )
    }

    private var presetBinding: Binding<Optional<PresetAction>> {
        Binding(
            get: { PresetAction(rawValue: action.value) },
            set: { action = ActionConfig(kind: .preset, value: $0?.rawValue ?? "") }
        )
    }

    /// User-facing label for an action kind.
    private static func displayName(for kind: ActionConfig.Kind) -> String {
        switch kind {
        case .none: return L10n.t("None", "Yok")
        case .preset: return L10n.t("Preset", "Hazır eylem")
        case .openApp: return L10n.t("Open app", "Uygulama aç")
        case .shortcut: return L10n.t("Shortcut", "Kısayol")
        case .shell: return L10n.t("Shell command", "Kabuk komutu")
        }
    }

    private func browseForApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = L10n.t("Choose an application to launch", "Açılacak uygulamayı seçin")
        if panel.runModal() == .OK, let url = panel.url {
            action = ActionConfig(kind: .openApp, value: url.path)
        }
    }
}

/// Click-to-record shortcut field. Stores modifiers plus one key as
/// "ctrl+shift+4" (lowercase `cmd`/`ctrl`/`opt`/`shift` tokens joined by `+`)
/// and displays them as symbols, e.g. "⌃⇧4".
struct KeyCaptureField: NSViewRepresentable {
    @Binding var shortcut: String

    func makeNSView(context: Context) -> NSView {
        let field = CaptureField()
        field.onShortcut = { shortcut = $0 }
        return field
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let field = nsView as? CaptureField else { return }
        field.setShortcut(shortcut, userInteraction: false)
        // Re-read localized prompt strings when the language changes.
        field.localize()
    }

    final class CaptureField: NSView {
        var onShortcut: ((String) -> Void)?

        private let label = NSTextField(labelWithString: "")
        private let prompt = NSTextField(labelWithString: "")
        private var recording = false { didSet { refreshAppearance() } }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.cornerRadius = 5
            layer?.borderWidth = 1
            label.font = .systemFont(ofSize: 12)
            prompt.font = .systemFont(ofSize: 12)
            prompt.textColor = .tertiaryLabelColor
            prompt.translatesAutoresizingMaskIntoConstraints = false
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(prompt)
            addSubview(label)
            NSLayoutConstraint.activate([
                prompt.centerXAnchor.constraint(equalTo: centerXAnchor),
                prompt.centerYAnchor.constraint(equalTo: centerYAnchor),
                label.centerXAnchor.constraint(equalTo: centerXAnchor),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            setShortcut("", userInteraction: false)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var intrinsicContentSize: NSSize { NSSize(width: 120, height: 22) }

        func setShortcut(_ shortcut: String, userInteraction: Bool) {
            let display = Self.displayString(for: shortcut)
            label.stringValue = display
            label.isHidden = display.isEmpty
            prompt.isHidden = !display.isEmpty
            toolTip = display.isEmpty ? nil : display
        }

        override func mouseDown(with event: NSEvent) {
            recording = true
            window?.makeFirstResponder(self)
        }

        override func resignFirstResponder() -> Bool {
            recording = false
            return true
        }

        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            guard recording else {
                super.keyDown(with: event)
                return
            }
            if event.keyCode == 53 { // Esc cancels recording
                recording = false
                window?.makeFirstResponder(nil)
                return
        }
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
            guard let first = chars.unicodeScalars.first, first.value >= 32, first.value != 127 else { return }

            var key = String(first)
            if let special = Self.specialKeyName(keyCode: event.keyCode) {
                key = special
            }

            var tokens: [String] = []
            let flags = event.modifierFlags
            if flags.contains(.control) { tokens.append("ctrl") }
            if flags.contains(.option) { tokens.append("opt") }
            if flags.contains(.shift) { tokens.append("shift") }
            if flags.contains(.command) { tokens.append("cmd") }
            guard !tokens.isEmpty else {
                // Require at least one modifier so we never clash with plain typing.
                NSSound.beep()
                return
            }
            tokens.append(String(key))
            onShortcut?(tokens.joined(separator: "+"))
            recording = false
            window?.makeFirstResponder(nil)
        }

        private func refreshAppearance() {
            layer?.borderColor = recording
                ? NSColor.controlAccentColor.cgColor
                : NSColor.separatorColor.cgColor
            layer?.backgroundColor = recording
                ? NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
                : NSColor.controlBackgroundColor.cgColor
            prompt.stringValue = recording
                ? L10n.t("Press keys…", "Tuşlara basın…")
                : L10n.t("Click to record", "Kaydetmek için tıklayın")
        }

        /// Re-applies localized prompt text after a language change.
        func localize() {
            refreshAppearance()
        }

        private static func specialKeyName(keyCode: UInt16) -> String? {
            switch keyCode {
            case 36: return "return"
            case 48: return "tab"
            case 49: return "space"
            case 51: return "delete"
            case 123: return "left"
            case 124: return "right"
            case 125: return "down"
            case 126: return "up"
            case 122: return "f1"
            case 120: return "f2"
            case 99: return "f3"
            case 118: return "f4"
            case 96: return "f5"
            case 97: return "f6"
            case 98: return "f7"
            case 100: return "f8"
            case 101: return "f9"
            case 109: return "f10"
            case 103: return "f11"
            case 111: return "f12"
            default: return nil
            }
        }

        /// "ctrl+shift+4" -> "⌃⇧4" for display.
        static func displayString(for shortcut: String) -> String {
            guard !shortcut.isEmpty else { return "" }
            var symbols = ""
            var key = ""
            for token in shortcut.split(separator: "+").map(String.init) {
                switch token {
                case "cmd": symbols += "⌘"
                case "ctrl": symbols += "⌃"
                case "opt": symbols += "⌥"
                case "shift": symbols += "⇧"
                default:
                    switch token {
                    case "return": key += "↩"
                    case "tab": key += "⇥"
                    case "space": key += "Space"
                    case "delete": key += "⌫"
                    case "left": key += "←"
                    case "right": key += "→"
                    case "down": key += "↓"
                    case "up": key += "↑"
                    default: key += token.uppercased()
                    }
                }
            }
            return symbols + key
        }
    }
}
