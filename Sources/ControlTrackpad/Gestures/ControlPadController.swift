import AppKit
import CoreGraphics
import Foundation

/// Receives normalized trackpad frames and Control-key transitions and turns
/// them into zone gestures and shape gestures, dispatching through
/// `ActionRouter`.
///
/// Zone geometry (normalized, y-up like `TouchSample` and `ZonesTab`):
/// - top edge    (y >= topThreshold)   -> shortcut bar (dwell to fire)
/// - bottom edge (y <= bottomThreshold)-> media seek (drag left/right)
/// - left edge   (x <= edgeThreshold)  -> brightness (vertical drag, up = brighter)
/// - right edge  (x >= 1-edgeThreshold)-> volume (vertical drag, up = louder)
/// - center                            -> $1 Unistroke shapes (live trail on the overlay)
///
/// A finger decides its zone once, when the first finger touches down, so
/// drags do not straddle zones. The session ends when Control is released or
/// when every finger has left the pad, whichever comes first.
final class ControlPadController {
    static let shared = ControlPadController()

    /// True while Control is held and a finger is on the built-in trackpad;
    /// MainController keeps this in sync so the event tap can gate cursor
    /// suppression.
    static var trackpadFingerActive = false

    private let reader = MTReader.shared

    private enum Zone {
        case top, bottom, left, right, shape
    }

    // MARK: Tunables

    /// Dwell time inside a top slot before its action fires.
    private let dwellTime: TimeInterval = 0.30
    /// Minimum normalized horizontal travel per media seek dispatch.
    private let seekStep: CGFloat = 0.08
    /// Minimum normalized movement between recorded stroke points.
    private let trailStep: CGFloat = 0.008
    /// Minimum points in a stroke before it is classified.
    private let minimumStrokePoints = 8
    private let maxTrailPoints = 400
    /// Minimum time between HUD redraws during a continuous drag.
    private let hudInterval: TimeInterval = 0.03
    /// Serial queue for media seek keys: keeps rapid seek presses in order
    /// and off the main thread (postMediaKey sleeps between down and up).
    private static let seekQueue = DispatchQueue(
        label: "dev.controltrackpad.media-seek", qos: .userInteractive
    )

    // MARK: Session state

    private(set) var controlIsDown = false
    private var zone: Zone?
    private var zoneChosen = false
    private var fingers: [Int32: TouchSample] = [:]
    private var primaryFinger: Int32?

    private var lastX: CGFloat = 0
    private var lastY: CGFloat = 0
    private var seekRemainder: CGFloat = 0
    private var seekForward = true
    private var lastSeekHUD = Date.distantPast
    private var lastSliderHUD = Date.distantPast

    private var trail: [StrokePoint] = []

    private var topSlot = -1
    private var topDwellStart = Date.distantPast
    private var topFired = false

    private init() {
        reader.onTouches = { [weak self] samples in
            self?.onTouches(samples)
        }
        FailSafe.register { [weak self] in self?.hardReset() }
    }

    // MARK: Trigger

    func controlDown() {
        guard AppSettings.shared.featureEnabled, !controlIsDown else { return }
        controlIsDown = true
        zone = nil
        zoneChosen = false
        primaryFinger = nil
        trail = []
        topSlot = -1
        topFired = false
        seekRemainder = 0
        // Battery: the trackpad reader only runs while Control is held, so
        // idle MultitouchSupport callbacks cost nothing.
        startReaderIfNeeded()
        updateOverlay(.armed, progress: 0, slot: nil, trail: [])
    }

    func controlUp() {
        guard controlIsDown else { return }
        controlIsDown = false
        endSession()
        reader.stop()
    }

    /// Resets everything without firing any action (FailSafe, toggles, sleep).
    func hardReset() {
        reader.stop()
        fingers.removeAll()
        zone = nil
        zoneChosen = false
        primaryFinger = nil
        trail = []
        topSlot = -1
        topFired = false
        seekRemainder = 0
        controlIsDown = false
        ControlPadController.trackpadFingerActive = false
        Haptics.reset()
        HUD.shared.hide()
        updateOverlay(.inactive, progress: 0, slot: nil, trail: [])
    }

    // MARK: Reader lifecycle

    private func startReaderIfNeeded() {
        if !reader.start() {
            // Permission may be missing; nudge the Input Monitoring prompt
            // only while a gesture actually needs raw trackpad data.
            let status = TrackpadProbe.shared.status
            if status == .unknown || status == .blockedNoPermission {
                TrackpadProbe.shared.startProbing()
            }
        }
    }

    // MARK: Raw frame handling (normalized samples, main queue)

    private func onTouches(_ samples: [TouchSample]) {
        var next: [Int32: TouchSample] = [:]
        for s in samples where !isExcluded(s) {
            next[s.fingerID] = s
        }
        let hadFingers = !fingers.isEmpty
        fingers = next
        let hasFingers = !fingers.isEmpty

        // Suppress the cursor only while Control is held and fingers are down.
        ControlPadController.trackpadFingerActive = controlIsDown && hasFingers

        guard controlIsDown else { return }

        if !hasFingers {
            if hadFingers || zoneChosen { endSession() }
            return
        }

        if !zoneChosen {
            zoneChosen = true
            chooseZone()
        }

        guard let zone, let d = currentDriver() else { return }

        switch zone {
        case .top:    trackTop(d)
        case .bottom: trackBottom(d)
        case .left:   trackSlider(d, isVolume: false)
        case .right:  trackSlider(d, isVolume: true)
        case .shape:  trackShape(d)
        }
    }

    /// Samples delivered by MTReader are already normalized and filtered; this
    /// guards against any non-contact state (hover, ranged, breaking, unknown).
    private func isExcluded(_ s: TouchSample) -> Bool {
        guard let state = MTTouchState(rawValue: s.state) else { return true }
        return !state.isActiveContact
    }

    private func currentDriver() -> TouchSample? {
        if let id = primaryFinger, let s = fingers[id] { return s }
        guard let d = fingers.values.min(by: { $0.fingerID < $1.fingerID }) else { return nil }
        primaryFinger = d.fingerID
        return d
    }

    // MARK: Zone choice

    private func chooseZone() {
        guard let d = currentDriver() else { return }
        let settings = AppSettings.shared
        let x = CGFloat(d.x)
        let y = CGFloat(d.y)
        lastX = x
        lastY = y
        seekRemainder = 0
        trail = []
        topSlot = -1
        topFired = false

        if y >= CGFloat(settings.topThreshold), settings.topBarEnabled {
            zone = .top
            topDwellStart = Date()
            updateOverlay(.topBar(slot: nil), progress: 0, slot: nil, trail: [])
            HUD.shared.show(action: L10n.t("Shortcut Bar", "Kısayol Çubuğu"), symbol: "square.grid.2x2")
        } else if y <= CGFloat(settings.bottomThreshold), settings.seekEnabled {
            zone = .bottom
            seekForward = true
            updateOverlay(.seekForward, progress: 0, slot: nil, trail: [])
            HUD.shared.show(action: L10n.t("Media Seek", "Medya Arama"), symbol: "forward.frame")
        } else if x <= CGFloat(settings.edgeThreshold), settings.brightnessEnabled {
            zone = .left
            BrightnessController.shared.refresh()
            let value = BrightnessController.shared.brightness
            updateOverlay(.brightnessUp, progress: CGFloat(value), slot: nil, trail: [])
            HUD.shared.show(action: L10n.t("Brightness", "Parlaklık"), value: Double(value), symbol: "sun.max.fill")
        } else if x >= 1 - CGFloat(settings.edgeThreshold), settings.volumeEnabled {
            zone = .right
            updateOverlay(.volumeUp, progress: CGFloat(AudioController.shared.volume), slot: nil, trail: [])
            HUD.shared.show(action: L10n.t("Volume", "Ses"), value: AudioController.shared.volume, symbol: "speaker.wave.2.fill")
        } else if settings.gesturesEnabled {
            zone = .shape
            if x >= 0, x <= 1, y >= 0, y <= 1 {
                trail = [StrokePoint(x: Float(x), y: Float(y))]
            }
            updateOverlay(.drawing, progress: 0, slot: nil, trail: trail)
            HUD.shared.show(action: L10n.t("Draw a Gesture", "Şekil Çiz"), symbol: "scribble")
        } else {
            zone = nil
        }
    }

    // MARK: Edge sliders

    private func trackSlider(_ d: TouchSample, isVolume: Bool) {
        let y = CGFloat(d.y)
        let dy = y - lastY
        lastY = y
        guard abs(dy) >= 0.0015 else { return }

        if isVolume {
            let before = AudioController.shared.volume
            let value = AudioController.shared.changeVolume(by: Double(dy))
            // One soft detent per 1/16 step crossed (same scale as the HUD).
            let stepDelta = abs(LevelScale.segment(for: value) - LevelScale.segment(for: before))
            Haptics.steps(stepDelta)
            let mode: ControlMode = dy > 0 ? .volumeUp : .volumeDown
            let symbol: String
            if value <= 0.001 {
                symbol = "speaker.slash.fill"
            } else if value < 0.34 {
                symbol = "speaker.wave.1.fill"
            } else if value < 0.67 {
                symbol = "speaker.wave.2.fill"
            } else {
                symbol = "speaker.wave.3.fill"
            }
            let now = Date()
            if now.timeIntervalSince(lastSliderHUD) >= hudInterval {
                lastSliderHUD = now
                HUD.shared.show(action: L10n.t("Volume", "Ses"), value: value, symbol: symbol)
            }
            updateOverlay(mode, progress: CGFloat(value), slot: nil, trail: [])
        } else {
            let before = BrightnessController.shared.brightness
            let value = BrightnessController.shared.changeBrightness(by: Float(dy))
            let stepDelta = abs(LevelScale.segment(for: Double(value)) - LevelScale.segment(for: Double(before)))
            Haptics.steps(stepDelta)
            let mode: ControlMode = dy > 0 ? .brightnessUp : .brightnessDown
            let now = Date()
            if now.timeIntervalSince(lastSliderHUD) >= hudInterval {
                lastSliderHUD = now
                HUD.shared.show(action: L10n.t("Brightness", "Parlaklık"), value: Double(value), symbol: "sun.max.fill")
            }
            updateOverlay(mode, progress: CGFloat(value), slot: nil, trail: [])
        }
    }

    // MARK: Bottom (media seek)

    private func trackBottom(_ d: TouchSample) {
        let x = CGFloat(d.x)
        let dx = x - lastX
        lastX = x
        seekRemainder += dx

        while abs(seekRemainder) >= seekStep {
            let forward = seekRemainder > 0
            seekRemainder -= forward ? seekStep : -seekStep
            seekForward = forward
            postSeek(forward: forward)
        }

        let mode: ControlMode = seekForward ? .seekForward : .seekBackward
        let progress = min(abs(seekRemainder) / seekStep, 1)
        updateOverlay(mode, progress: progress, slot: nil, trail: [])
    }

    /// NX_KEYTYPE_FAST (19) / NX_KEYTYPE_REWIND (20): hardware seek keys.
    private func postSeek(forward: Bool) {
        let nxKey = forward ? 19 : 20
        Haptics.steps(1)
        HUD.shared.show(action: forward ? L10n.t("Seek Forward", "İleri Sar") : L10n.t("Seek Backward", "Geri Sar"),
                        symbol: forward ? "forward.frame.fill" : "backward.frame.fill")
        Self.seekQueue.async {
            PresetActions.postMediaKey(nxKey)
        }
    }

    // MARK: Top (shortcut bar)

    private func trackTop(_ d: TouchSample) {
        let slots = Array(AppSettings.shared.topSlots.prefix(5))
        guard !slots.isEmpty else { return }
        let x = min(max(CGFloat(d.x), 0), 1)
        let slot = min(Int(x * CGFloat(slots.count)), slots.count - 1)
        let now = Date()

        if slot != topSlot {
            topSlot = slot
            topDwellStart = now
            topFired = false
            Haptics.selection()
            let item = slots[slot]
            HUD.shared.show(action: slotLabel(item), symbol: item.symbol)
            updateOverlay(.topBar(slot: slot), progress: 0, slot: slot, trail: [])
        } else if !topFired, now.timeIntervalSince(topDwellStart) >= dwellTime {
            topFired = true
            let item = slots[slot]
            if item.action.kind == .none {
                HUD.shared.show(action: L10n.t("Empty Slot", "Boş slot"), symbol: item.symbol)
            } else {
                Haptics.action()
                let label = ActionRouter.dispatch(item.action) ?? slotLabel(item)
                HUD.shared.show(action: label, symbol: item.symbol)
            }
        }
    }

    private func slotLabel(_ slot: TopSlot) -> String {
        if !slot.label.trimmingCharacters(in: .whitespaces).isEmpty { return slot.label }
        switch slot.action.kind {
        case .none: return L10n.t("Empty Slot", "Boş slot")
        case .preset: return PresetAction(rawValue: slot.action.value)?.displayName ?? L10n.t("Action", "Eylem")
        case .openApp: return slot.action.value.isEmpty ? L10n.t("App", "Uygulama") : slot.action.value
        case .shortcut: return slot.action.value.isEmpty ? L10n.t("Shortcut", "Kısayol") : slot.action.value
        case .shell: return L10n.t("Shell", "Komut")
        }
    }

    // MARK: Shape zone

    private func trackShape(_ d: TouchSample) {
        let x = Float(min(max(CGFloat(d.x), 0), 1))
        let y = Float(min(max(CGFloat(d.y), 0), 1))
        let p = StrokePoint(x: x, y: y)

        if let last = trail.last {
            let dx = CGFloat(p.x - last.x)
            let dy = CGFloat(p.y - last.y)
            guard hypot(dx, dy) >= trailStep else { return }
        }
        trail.append(p)
        if trail.count > maxTrailPoints {
            trail.removeFirst(trail.count - maxTrailPoints)
        }
        let progress = min(CGFloat(trail.count) / 40, 1)
        updateOverlay(.drawing, progress: progress, slot: nil, trail: trail)
    }

    private func finishShape() {
        guard trail.count >= minimumStrokePoints else { return }
        guard let result = GestureClassifier.classify(points: trail),
              result.action.kind != .none else {
            HUD.shared.show(action: L10n.t("Not recognized", "Tanınmadı"), symbol: "scribble")
            return
        }
        Haptics.selection()
        let display = GestureClassifier.presetShapes.first(where: { $0.name == result.label })?.displayName ?? result.label
        HUD.shared.show(action: display + " ✓", symbol: "scribble")
        _ = ActionRouter.dispatch(result.action)
    }

    // MARK: Session end

    private func endSession() {
        if zone == .shape {
            finishShape()
        }
        zone = nil
        zoneChosen = false
        primaryFinger = nil
        fingers.removeAll()
        trail = []
        topSlot = -1
        topFired = false
        seekRemainder = 0
        ControlPadController.trackpadFingerActive = false
        updateOverlay(.inactive, progress: 0, slot: nil, trail: [])
    }

    // MARK: Overlay

    private func updateOverlay(_ mode: ControlMode,
                               progress: CGFloat,
                               slot: Int?,
                               trail: [StrokePoint]) {
        GuideOverlay.shared.update(mode: mode, progress: progress, slot: slot, trail: trail)
    }
}
