import Foundation
import Combine

// MARK: - Actions

/// A user-bindable action. Used by top-bar slots and gesture shapes.
struct ActionConfig: Codable, Equatable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case none       = "none"
        case preset     = "preset"   // value = PresetAction rawValue
        case openApp    = "openApp"  // value = app name, bundle id, or URL scheme
        case shortcut   = "shortcut" // value = "cmd+shift+4" style key combo
        case shell      = "shell"    // value = shell command line
    }

    var kind: Kind
    var value: String

    static let empty = ActionConfig(kind: .none, value: "")

    var isEmpty: Bool { kind == .none }
}

/// Built-in actions shipped with the app.
enum PresetAction: String, Codable, CaseIterable {
    case missionControl   = "missionControl"
    case showDesktop      = "showDesktop"
    case screenshotArea   = "screenshotArea"
    case screenshotFull   = "screenshotFull"
    case playPause        = "playPause"
    case mute             = "mute"
    case notes            = "notes"
    case emptyTrash       = "emptyTrash"

    var displayName: String {
        switch self {
        case .missionControl: return L10n.t("Mission Control", "Görev Denetimi")
        case .showDesktop: return L10n.t("Show Desktop", "Masaüstünü Göster")
        case .screenshotArea: return L10n.t("Area Screenshot", "Alan Ekran Görüntüsü")
        case .screenshotFull: return L10n.t("Full Screenshot", "Tam Ekran Görüntüsü")
        case .playPause: return L10n.t("Play / Pause", "Oynat / Duraklat")
        case .mute: return L10n.t("Mute", "Sessize Al")
        case .notes: return L10n.t("Open Notes", "Notlar'ı Aç")
        case .emptyTrash: return L10n.t("Empty Trash", "Çöp Sepetini Boşalt")
        }
    }

    var symbolName: String {
        switch self {
        case .missionControl: return "rectangle.3.group"
        case .showDesktop: return "menubar.dock.rectangle"
        case .screenshotArea: return "rectangle.dashed"
        case .screenshotFull: return "camera.viewfinder"
        case .playPause: return "play.pause"
        case .mute: return "speaker.slash"
        case .notes: return "note.text"
        case .emptyTrash: return "trash"
        }
    }
}

// MARK: - Top bar slots

struct TopSlot: Codable, Equatable, Identifiable, Hashable {
    var id: Int          // stable slot index 0..4
    var label: String
    var symbol: String
    var action: ActionConfig
}

// MARK: - Custom shapes

/// A user-drawn shape bound to an action.
struct CustomShape: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var points: [StrokePoint]
    var action: ActionConfig

    init(id: UUID = UUID(), name: String, points: [StrokePoint], action: ActionConfig) {
        self.id = id
        self.name = name
        self.points = points
        self.action = action
    }
}

// MARK: - Settings store

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard
    private let storeKey = "controltrackpad.settings.v1"

    // Trigger
    @Published var triggerKey: TriggerKey { didSet { persist() } }
    // Zones
    @Published var edgeThreshold: Double { didSet { persist() } }      // 0.05...0.30 (volume/brightness band width)
    @Published var topThreshold: Double { didSet { persist() } }       // 0.70...0.92 normalized height for top zone
    @Published var bottomThreshold: Double { didSet { persist() } }    // 0.08...0.30
    // Feature toggles
    /// Master switch: when off, ControlTrackpad does not observe or intercept anything.
    @Published var featureEnabled = true { didSet { persist() } }
    @Published var volumeEnabled = true { didSet { persist() } }
    @Published var brightnessEnabled = true { didSet { persist() } }
    @Published var topBarEnabled = true { didSet { persist() } }
    @Published var seekEnabled = true { didSet { persist() } }
    @Published var gesturesEnabled = true { didSet { persist() } }
    // UI
    @Published var showGuideOverlay = true { didSet { persist() } }
    @Published var showHUD = true { didSet { persist() } }
    @Published var hapticsEnabled = true { didSet { persist() } }
    @Published var language: AppLanguage = .system { didSet { persist() } }
    // Content
    @Published var topSlots: [TopSlot] { didSet { persist() } }
    @Published var customShapes: [CustomShape] { didSet { persist() } }
    /// Preset gesture templates the user turned off or rebound (key = template name).
    @Published var presetShapeOverrides: [String: ActionConfig] { didSet { persist() } }

    private var loading = false

    private init() {
        triggerKey = .leftControl
        edgeThreshold = 0.15
        topThreshold = 0.82
        bottomThreshold = 0.18
        topSlots = AppSettings.defaultSlots
        customShapes = []
        presetShapeOverrides = [:]

        if let data = defaults.data(forKey: storeKey),
           let saved = try? JSONDecoder().decode(Stored.self, from: data) {
            loading = true
            triggerKey = saved.triggerKey
            edgeThreshold = saved.edgeThreshold
            topThreshold = saved.topThreshold
            bottomThreshold = saved.bottomThreshold
            featureEnabled = saved.featureEnabled ?? true
            volumeEnabled = saved.volumeEnabled ?? true
            brightnessEnabled = saved.brightnessEnabled ?? true
            topBarEnabled = saved.topBarEnabled ?? true
            seekEnabled = saved.seekEnabled ?? true
            gesturesEnabled = saved.gesturesEnabled ?? true
            showGuideOverlay = saved.showGuideOverlay ?? true
            showHUD = saved.showHUD ?? true
            hapticsEnabled = saved.hapticsEnabled ?? true
            language = saved.language ?? .system
            topSlots = saved.topSlots ?? AppSettings.defaultSlots
            customShapes = saved.customShapes ?? []
            presetShapeOverrides = saved.presetShapeOverrides ?? [:]
            loading = false
        }
    }

    private func persist() {
        guard !loading else { return }
        let stored = Stored(
            triggerKey: triggerKey,
            edgeThreshold: edgeThreshold,
            topThreshold: topThreshold,
            topSlots: topSlots,
            bottomThreshold: bottomThreshold,
            featureEnabled: featureEnabled,
            volumeEnabled: volumeEnabled,
            brightnessEnabled: brightnessEnabled,
            topBarEnabled: topBarEnabled,
            seekEnabled: seekEnabled,
            gesturesEnabled: gesturesEnabled,
            showGuideOverlay: showGuideOverlay,
            showHUD: showHUD,
            hapticsEnabled: hapticsEnabled,
            language: language,
            customShapes: customShapes,
            presetShapeOverrides: presetShapeOverrides
        )
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: storeKey)
        }
    }

    private struct Stored: Codable {
        var triggerKey: TriggerKey
        var edgeThreshold: Double
        var topThreshold: Double
        var topSlots: [TopSlot]?
        var bottomThreshold: Double
        var featureEnabled: Bool?
        var volumeEnabled: Bool?
        var brightnessEnabled: Bool?
        var topBarEnabled: Bool?
        var seekEnabled: Bool?
        var gesturesEnabled: Bool?
        var showGuideOverlay: Bool?
        var showHUD: Bool?
        var hapticsEnabled: Bool?
        var language: AppLanguage?
        var customShapes: [CustomShape]?
        var presetShapeOverrides: [String: ActionConfig]?
    }

    static let defaultSlots: [TopSlot] = [
        TopSlot(id: 0, label: "Notes", symbol: PresetAction.notes.symbolName,
                action: ActionConfig(kind: .preset, value: PresetAction.notes.rawValue)),
        TopSlot(id: 1, label: "Screenshot", symbol: PresetAction.screenshotArea.symbolName,
                action: ActionConfig(kind: .preset, value: PresetAction.screenshotArea.rawValue)),
        TopSlot(id: 2, label: "Desktop", symbol: PresetAction.showDesktop.symbolName,
                action: ActionConfig(kind: .preset, value: PresetAction.showDesktop.rawValue)),
        TopSlot(id: 3, label: "Play/Pause", symbol: PresetAction.playPause.symbolName,
                action: ActionConfig(kind: .preset, value: PresetAction.playPause.rawValue)),
        TopSlot(id: 4, label: "Mute", symbol: PresetAction.mute.symbolName,
                action: ActionConfig(kind: .preset, value: PresetAction.mute.rawValue)),
    ]
}

enum TriggerKey: String, Codable, CaseIterable, Identifiable {
    case anyControl
    case leftControl
    case rightControl

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .anyControl: return L10n.t("Any Control (⌃)", "Herhangi bir Control (⌃)")
        case .leftControl: return L10n.t("Left Control only", "Yalnızca sol Control")
        case .rightControl: return L10n.t("Right Control only", "Yalnızca sağ Control")
        }
    }
}
