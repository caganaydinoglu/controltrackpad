//
//  ControlPadController.swift
//
//  The dispatcher at the heart of ControlTrackpad: turns the raw multitouch
//  stream into actions while the trigger key is held.
//
//  Zone routing (decided from the first touch of a stroke):
//      right edge            → volume            (horizontal drag)
//      left edge             → brightness        (vertical drag; pointer if unsupported)
//      top band              → top bar slot      (dwell to select, like a phone edge)
//      bottom band           → media seek        (horizontal drag = arrow keys)
//      center                → pointer fallback while moving; a drawn stroke
//                              recognized on release runs its gesture action
//
//  Hysteresis: once a stroke is routed to a zone, it stays there until every
//  finger leaves. Crossing *into a different edge zone* switches immediately;
//  moving back to the middle simply holds the current zone (this is what
//  makes drag-out-then-settle gestures feel stable instead of flickering).
//

import AppKit
import Foundation
import os.log

private let log = Logger(subsystem: "com.controltrackpad.app", category: "controller")

/// The pad region a touch sample routes to. `nil` (absence of a zone)
/// means "center": pointer fallback during a stroke, $1 trail capture
/// for the gesture feature.
enum Zone: Hashable {
    case volume
    case brightness
    case topBar
    case seek
}

/// Window-less trackpad mode: routes a continuous finger stream into volume,
/// brightness, top-bar, seek and gesture actions with no UI required.
///
/// Lifecycle: `ControlPadController.shared.install()` once at launch; the
/// trigger key then arms/disarms the pad via `controlDown()` / `controlUp()`.
final class ControlPadController {

    static let shared = ControlPadController()

    // MARK: Tuning

    /// Fraction of the pad's width/height used for edge zones.
    private static let edgeFraction: CGFloat = 0.16
    /// Fraction of the pad's height for the top bar band.
    private static let topFraction: CGFloat = 0.20
    /// Fraction of the pad's height for the bottom seek band.
    private static let bottomFraction: CGFloat = 0.16
    /// Ignore per-frame deltas below this (normalized) to kill jitter.
    private static let deadzone: CGFloat = 0.004
    /// Trackpad diagonal normalized by this to get the pointer speed
    /// multiplier (2.2× system pointer).
    private static let pointerSpeedSquared: CGFloat = 2.2
    /// A single dx of this size equals one full volume/brightness sweep.
    private static let dragSensitivity: Double = 1.6
    /// One full drag step of this size posts one arrow-key seek event.
    private static let seekStep: CGFloat = 0.05
    /// A released center stroke is a gesture when its bounding box is larger
    /// than this fraction of the pad and it has enough samples.
    private static let minTrailCount = 8
    private static let minTrailExtent: CGFloat = 0.10
    /// Extra frames a top-bar slot must be held after the finger leaves
    /// before it fires (guards against accidental brushes).
    private static let topBarConfirmFrames = 3
    /// Seconds a finger must dwell on a top-bar slot before it fires.
    private static let topBarDwellSeconds = 0.5

    // MARK: Collaborators

    private let settings = AppSettings.shared
    private let reader = MTReader.shared
    /// Owns the event tap. `install()` wires trigger events into this
    /// controller; other components (e.g. settings screens) may configure
    /// `tap.setTrigger(keyCode:)`.
    let tap = EventTapController()

    // MARK: Session state

    private(set) var controlIsDown = false
    private var zone: Zone?
    private var fingers: [Int: TouchSample] = [:]
    private var tracking = false

    /// Last position (normalized pad space) of the finger driving a
    /// continuous gesture, used for incremental deltas.
    private var lastX: CGFloat = 0
    private var lastY: CGFloat = 0

    /// Sub-step remainder carried between frames for seek dispatching.
    private var seekRemainder: CGFloat = 0
    /// Dwell bookkeeping for the top bar.
    private var topDwellStart = Date.distantPast
    private var topDwellSlot = -1
    private var topSlotFramesHeld = 0
    private var topSlotArmed = true
    private var holdUntilTimeout = false
    /// Center-stroke trail for $1 recognition, in normalized pad space.
    private var trail: [StrokePoint] = []
    /// Whether the pointer fallback has taken over this stroke.
    private var pointerActive = false
    /// Published mode, diffed before every write to avoid needless changes.
    private var _mode: ControlMode = .inactive
    /// Frame coalescing: newest raw batch + a single pending hop to main.
    private var latestTouches: [TouchSample]?
    private var framePending = false

    /// Live mode, for the HUD, guide overlay and settings preview.
    private(set) var mode: ControlMode = .inactive {
        didSet {
            guard mode != oldValue else { return }
            log.debug("mode → \(String(describing: self.mode), privacy: .public)")
        }
    }

    // MARK: - Init / install

    private init() {}

    /// Wires the event tap to this controller and starts monitoring.
    /// Call once at launch (main thread).
    func install() {
        tap.onTriggerDown = { [weak self] in self?.controlDown() }
        tap.onTriggerUp = { [weak self] in self?.controlUp() }
        if !tap.start() {
            log.error("Event tap failed to start — check Accessibility permission")
        }
    }

    // MARK: - Trigger lifecycle

    /// Trigger key went down: arm the pad and open the feedback UI.
    func controlDown() {
        guard !controlIsDown else { return }
        controlIsDown = true
        resetSession()
        _mode = .armed
        publish(.armed)

        reader.start()

        if settings.showGuideOverlay {
            GuideOverlay.shared.show()
        }
        if settings.showHUD {
            HUD.shared.show(
                action: "Control Pad Ready",
                symbol: "speaker.wave.3"
            )
        }
        // Cache the current hardware values so first drags move from truth.
        _ = AudioController.shared.refresh()
        _ = BrightnessController.shared.refresh()
        log.info("Control pad armed")
    }

    /// Trigger key went up: disarm, close feedback UI, drop all state.
    func controlUp() {
        guard controlIsDown else { return }
        controlIsDown = false
        reader.stop()
        GuideOverlay.shared.hide()
        HUD.shared.hide()
        resetSession()
        publish(.inactive)
        log.info("Control pad disarmed")
    }

    // MARK: - Touch stream (hot path)

    /// Receives every raw batch from MTReader (arbitrary queue) and hops to
    /// the main queue with coalescing: while main is busy, only the newest
    /// batch is kept and stale frames are dropped.
    private func attachReader() {
        reader.onTouches = { [weak self] samples in
            guard let self, self.controlIsDown else { return }
            self.frame(samples)
        }
    }

    private func frame(_ samples: [TouchSample]) {
        objc_sync_enter(self)
        latestTouches = samples
        let shouldSchedule = !framePending
        if shouldSchedule { framePending = true }
        objc_sync_exit(self)

        guard shouldSchedule else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            objc_sync_enter(self)
            let batch = self.latestTouches
            self.latestTouches = nil
            self.framePending = false
            objc_sync_exit(self)
            if let batch { self.handleUpdate(batch) }
        }
    }

    private func handleUpdate(_ samples: [TouchSample]) {
        guard controlIsDown else { return }

        let currentSet = Set(samples.map(\.fingerprint))
        let previousSet = Set(fingers.keys)

        // ---- Finger added ------------------------------------------------
        if !currentSet.isSubset(of: previousSet) {
            if tracking {
                // Mid-gesture addition: pointer fallback when there are two
                // or more fingers and they started near the pad edges or in
                // the middle; otherwise ignore and keep the current gesture.
                let additions = currentSet.subtracting(previousSet)
                let addedNearEdge = additions.contains { fp in
                    guard let s = samples.first(where: { $0.fingerprint == fp }) else { return false }
                    return s.x < Self.edgeFraction || s.x > 1 - Self.edgeFraction
                }
                if samples.count >= 2 && (addedNearEdge || zone == nil) {
                    activatePointerFallback()
                }
                return
            }
        }

        // ---- Finger removed ----------------------------------------------
        if !previousSet.isSubset(of: currentSet) {
            let removed = previousSet.subtracting(currentSet)
            if let fp = removed.first, fingers[fp] != nil {
                fingers[fp] = nil
            }
            if fingers.isEmpty {
                endStroke()
                return
            }
            // Top bar fires when the finger leaves its slot region.
            if zone == .topBar {
                triggerTopSlot()
            }
            return
        }

        // ---- No change in finger set: track movement -----------------------
        guard tracking, !samples.isEmpty else { return }

        // A feature turned off mid-stroke releases the zone.
        revalidateZone()

        // Sort so samples[0] is the primary finger (lowest fingerprint is a
        // stable tie-breaker across frames).
        let sorted = samples.sorted { $0.fingerprint < $1.fingerprint }
        let primary = sorted[0]
        let px = primary.x
        let py = 1 - primary.y // reader Y is flipped: 1 = physical top

        switch zone {
        case .volume:
            trackContinuous(primary)
            let dx = px - lastX
            lastX = px
            if abs(dx) >= Self.deadzone {
                applyVolume(delta: Double(dx) * Self.dragSensitivity)
            }
        case .brightness:
            trackContinuous(primary)
            let dy = py - lastY
            lastY = py
            if abs(dy) >= Self.deadzone {
                applyBrightness(delta: Double(dy) * Self.dragSensitivity)
            }
        case .topBar:
            trackDwell(px: px)
        case .seek:
            trackContinuous(primary)
            let dx = px - lastX
            lastX = px
            let steps = consumeSeekSteps(to: dx)
            if steps != 0 {
                applySeek(steps: steps)
            }
        case nil:
            if pointerActive {
                updatePointer(samples: sorted, previous: previousSet)
            } else {
                trackCenterStroke(px: px, py: py)
            }
        }

        // If the finger crossed into a *different* edge zone, switch now.
        // Center never steals an active zone (hysteresis); it simply holds.
        let decision = SessionState.decideZone(
            px: px,
            py: py,
            edge: Self.edgeFraction,
            top: Self.topFraction,
            bottom: Self.bottomFraction,
            current: zone,
            brightnessSupported: BrightnessController.shared.isSupported != false,
            volumeEnabled: settings.volumeEnabled,
            brightnessEnabled: settings.brightnessEnabled,
            topBarEnabled: settings.topBarEnabled,
            seekEnabled: settings.seekEnabled
        )
        if case .switched(let newZone) = decision.action, newZone != zone {
            enterZone(newZone, px: px, py: py)
        }

        updateGuide()
    }

    // MARK: - Stroke lifecycle

    private func beginStroke(with sample: TouchSample, samples: [TouchSample]) {
        tracking = true
        pointerActive = false
        trail = [StrokePoint(x: sample.x, y: 1 - sample.y)]
        topDwellStart = Date()
        topDwellSlot = -1
        topSlotFramesHeld = 0
        topSlotArmed = true
        holdUntilTimeout = false
        seekRemainder = 0

        let px = sample.x
        let py = 1 - sample.y
        let decision = SessionState.decideZone(
            px: px,
            py: py,
            edge: Self.edgeFraction,
            top: Self.topFraction,
            bottom: Self.bottomFraction,
            current: nil,
            brightnessSupported: BrightnessController.shared.isSupported != false,
            volumeEnabled: settings.volumeEnabled,
            brightnessEnabled: settings.brightnessEnabled,
            topBarEnabled: settings.topBarEnabled,
            seekEnabled: settings.seekEnabled
        )
        enterZone(decision.zone, px: px, py: py)
    }

    /// Enters (or re-enters) a zone, resetting per-zone tracking state.
    /// `nil` means pointer fallback / free center stroke.
    private func enterZone(_ newZone: Zone?, px: CGFloat, py: CGFloat) {
        zone = newZone
        lastX = px
        lastY = py
        seekRemainder = 0
        topDwellStart = Date()
        topDwellSlot = -1
        topSlotFramesHeld = 0
        topSlotArmed = true

        switch newZone {
        case .volume:
            publish(AudioController.shared.volume >= 0
                ? (AudioController.shared.isMuted ? .volumeDown : .volumeUp)
                : .volumeUp)
        case .brightness:
            publish(.brightnessUp)
        case .topBar:
            publish(.topBar(slot: nil))
        case .seek:
            publish(.seekForward)
        case nil:
            if pointerActive {
                publish(.pointer)
            } else {
                publish(.armed)
            }
        }
    }

    /// All fingers left: finish the stroke.
    private func endStroke() {
        defer {
            tracking = false
            zone = nil
            fingers.removeAll()
            pointerActive = false
            seekRemainder = 0
            if controlIsDown { publish(.armed) }
        }

        guard tracking else { return }

        switch zone {
        case .topBar:
            triggerTopSlot()
        case nil where !pointerActive:
            recognizeCenterStrokeIfNeeded()
        default:
            break
        }
        trail = []
    }

    /// Resets every piece of session state (trigger up / new session).
    private func resetSession() {
        tracking = false
        zone = nil
        fingers.removeAll()
        pointerActive = false
        seekRemainder = 0
        trail = []
        latestTouches = nil
        framePending = false
        topDwellStart = Date.distantPast
        topDwellSlot = -1
        topSlotFramesHeld = 0
        topSlotArmed = true
        holdUntilTimeout = false
    }

    // MARK: - Zone routing (pure decision lives in SessionState)

    /// A feature disabled mid-stroke releases its zone so the finger falls
    /// back to the pointer/center behavior on the next frame.
    private func revalidateZone() {
        guard let z = zone else { return }
        let ok: Bool
        switch z {
        case .volume: ok = settings.volumeEnabled
        case .brightness: ok = settings.brightnessEnabled
        case .topBar: ok = settings.topBarEnabled
        case .seek: ok = settings.seekEnabled
        }
        if !ok {
            zone = nil
            publish(pointerActive ? .pointer : .armed)
        }
    }

    private func trackContinuous(_ sample: TouchSample) {
        // Keep per-finger history for future multi-finger refinements.
        fingers[sample.fingerprint] = sample
    }

    // MARK: - Volume & brightness (continuous drag)

    private func applyVolume(delta: Double) {
        let newValue = AudioController.shared.changeVolume(by: delta)
        publish(newValue >= AudioController.shared.volume ? .volumeUp : .volumeDown)
        if settings.showHUD {
            HUD.shared.show(
                action: "Volume",
                value: "\(Int((newValue * 100).rounded()))%",
                symbol: newValue <= 0.001 ? "speaker.slash" : "speaker.wave.2"
            )
        }
    }

    private func applyBrightness(delta: Double) {
        let previous = Double(BrightnessController.shared.brightness)
        guard BrightnessController.shared.setBrightness(
            Float(min(1, max(0, previous + delta)))
        ) != nil else { return }
        publish(delta >= 0 ? .brightnessUp : .brightnessDown)
        if settings.showHUD {
            HUD.shared.show(
                action: "Brightness",
                value: "\(Int((min(1, max(0, previous + delta)) * 100).rounded()))%",
                symbol: "sun.max"
            )
        }
    }

    // MARK: - Seek (bottom band → arrow keys)

    /// Pure step accounting for the seek gesture: accumulates the primary
    /// finger's x movement and consumes whole `seekStep` units as arrow-key
    /// presses. Positive dx means forward (right arrow).
    struct SeekAccumulator {
        private var remainder: CGFloat = 0

        /// Given the finger's dx since the last frame, returns the number of
        /// seek steps to dispatch now (>0 forward, <0 backward). Carries the
        /// unused remainder to the next frame.
        mutating func consume(_ dx: CGFloat, step: CGFloat) -> Int {
            remainder += dx
            var steps = 0
            while abs(remainder) >= step {
                remainder += remainder > 0 ? -step : step
                steps += 1
            }
            return remainder >= 0 ? steps : -steps
        }
    }

    private var seekAccumulator = SeekAccumulator()

    /// Convenience over `SeekAccumulator` kept as a pure static for tests.
    static func consumeSeekSteps(
        remainder: inout CGFloat,
        dx: CGFloat,
        step: CGFloat
    ) -> Int {
        remainder += dx
        var magnitude = 0
        while abs(remainder) >= step {
            remainder += remainder > 0 ? -step : step
            magnitude += 1
        }
        return remainder >= 0 ? magnitude : -magnitude
    }

    private func consumeSeekSteps(to dx: CGFloat) -> Int {
        Self.consumeSeekSteps(remainder: &seekRemainder, dx: dx, step: Self.seekStep)
    }

    private func applySeek(steps: Int) {
        // 123 = left arrow, 124 = right arrow (kVK_) — media apps scrub on
        // these, which makes the gesture player-agnostic.
        let keyCode: CGKeyCode = steps > 0 ? 124 : 123
        for _ in 0..<abs(steps) {
            ShortcutRunner.post(keyCode: keyCode, flags: [])
        }
        publish(steps > 0 ? .seekForward : .seekBackward)
        if settings.showHUD {
            HUD.shared.show(
                action: steps > 0 ? "Seek Forward" : "Seek Back",
                symbol: steps > 0 ? "forward.fill" : "backward.fill"
            )
        }
    }

    // MARK: - Top bar (dwell selection)

    private func trackDwell(px: CGFloat) {
        let slot = min(4, max(0, Int(px * 5)))
        if slot != topDwellSlot {
            topDwellSlot = slot
            topDwellStart = Date()
            topSlotFramesHeld = 0
            topSlotArmed = true
        }
        topSlotFramesHeld += 1
        publish(.topBar(slot: slot))

        // Arm only after the minimum dwell has actually elapsed while the
        // finger rested on the slot.
        let dwellElapsed = Date().timeIntervalSince(topDwellStart) >= Self.topBarDwellSeconds
        if topSlotArmed, dwellElapsed {
            topSlotArmed = false
            // Finger has rested on this slot long enough: fire.
            // (Leave is detected via finger-set change; here the finger
            // is still down, so we fire while it dwells.)
            triggerTopSlot()
        }
    }

    private func triggerTopSlot() {
        guard let slot = currentSlot(), slot >= 0, slot < settings.topSlots.count else { return }
        let config = settings.topSlots[slot].action
        let label = ActionRouter.dispatch(config)
        if let label {
            publish(.topBar(slot: slot))
            if settings.showHUD {
                HUD.shared.show(action: label, symbol: "menubar.dock.rectangle")
            }
            log.info("Top slot \(slot) → \(label, privacy: .public)")
        }
    }

    /// Slot for the primary finger's last x, or nil if not in the top band.
    private func currentSlot() -> Int? {
        guard zone == .topBar, let primary = fingers.values.min(by: { $0.fingerprint < $1.fingerprint }) else {
            return nil
        }
        return min(4, max(0, Int(primary.x * 5)))
    }

    // MARK: - Pointer fallback (center drag)

    private func activatePointerFallback() {
        pointerActive = true
        zone = nil
        trail = []
        publish(.pointer)
    }

    private func updatePointer(samples sorted: [TouchSample], previous: Set<Int>) {
        // Centroid delta over the common fingers, so lifts don't jump.
        let common = sorted.filter { previous.contains($0.fingerprint) }
        guard common.count >= 1, let first = sorted.first, fingers[first.fingerprint] != nil else {
            for s in sorted { fingers[s.fingerprint] = s }
            return
        }
        let oldCentroid = centroid(Array(fingers.values))
        let newCentroid = centroid(sorted)
        for s in sorted { fingers[s.fingerprint] = s }

        var dx = newCentroid.x - oldCentroid.x
        var dy = newCentroid.y - oldCentroid.y
        if abs(dx) < Self.deadzone { dx = 0 }
        if abs(dy) < Self.deadzone { dy = 0 }
        guard dx != 0 || dy != 0 else { return }

        // The reader's Y axis is flipped; screen coordinates run top→bottom,
        // so pad-up (dy > 0 in our space) is screen-up (negative screen y).
        let screenSize = screenDimensions()
        let cur = CGEvent(source: nil)?.location ?? .zero
        let newPoint = CGPoint(
            x: cur.x + dx * screenSize.width * Self.pointerSpeedSquared,
            y: cur.y - dy * screenSize.height * Self.pointerSpeedSquared
        )
        CGWarpMouseCursorPosition(newPoint)
        CGAssociateMouseAndMouseCursorPosition(1)
        publish(.pointer)
    }

    private func centroid(_ samples: [TouchSample]) -> CGPoint {
        guard !samples.isEmpty else { return .zero }
        var x: CGFloat = 0
        var y: CGFloat = 0
        for s in samples {
            x += s.x
            y += 1 - s.y
        }
        return CGPoint(x: x / CGFloat(samples.count), y: y / CGFloat(samples.count))
    }

    private func screenDimensions() -> CGSize {
        let main = NSScreen.main?.frame.size ?? CGSize(width: 1440, height: 900)
        return main
    }

    // MARK: - Center stroke ($1 recognition)

    private func trackCenterStroke(px: CGFloat, py: CGFloat) {
        guard settings.gesturesEnabled else { return }
        let last = trail.last
        let moved = last.map {
            hypot(px - $0.x, py - $0.y) > Self.deadzone
        } ?? true
        if moved {
            trail.append(StrokePoint(x: px, y: py))
        }
    }

    private func recognizeCenterStrokeIfNeeded() {
        guard settings.gesturesEnabled, trail.count >= Self.minTrailCount else { return }

        // Reject trivial strokes (tiny jitter) by bounding-box extent.
        let xs = trail.map(\.x)
        let ys = trail.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max(),
              maxX - minX > Self.minTrailExtent,
              maxY - minY > Self.minTrailExtent else { return }

        guard let result = GestureClassifier.classify(points: trail) else {
            if settings.showHUD {
                HUD.shared.show(action: "No match", symbol: "questionmark")
            }
            return
        }
        if let label = ActionRouter.dispatch(result.action), settings.showHUD {
            HUD.shared.show(
                action: "\(result.label) → \(label)",
                value: nil,
                symbol: "sparkle"
            )
        }
        log.info("Gesture \(result.label, privacy: .public) score=\(result.score, format: .fixed(precision: 2))")
    }

    // MARK: - Feedback plumbing

    private func publish(_ newMode: ControlMode) {
        guard newMode != _mode else { return }
        _mode = newMode
        mode = newMode
    }

    private func updateGuide() {
        guard settings.showGuideOverlay else { return }
        let progress: Double
        switch zone {
        case .volume:
            progress = AudioController.shared.volume
        case .brightness:
            progress = Double(BrightnessController.shared.brightness)
        default:
            progress = 0
        }
        let slot: Int?
        if case .topBar(let s) = mode { slot = s } else { slot = nil }
        GuideOverlay.shared.update(
            mode: mode,
            progress: progress,
            slot: slot,
            trail: zone == nil && !pointerActive ? trail : []
        )
    }
}

// MARK: - Pure session decisions (tested in isolation)

/// The zone-routing decision, free of any side effects so it can be unit
/// tested without a trackpad. A full `TouchSample` set's identity is its
/// fingerprint set: a disjoint change means the old stroke ended and a new
/// one begins — the trigger for re-routing.
struct SessionState {

    /// How a per-frame decision relates to the current zone.
    enum Action: Equatable {
        /// Keep the current routing (`zone` echoes `current`).
        case keep
        /// Move from `current` to a different zone.
        case switched(Zone?)
    }

    struct Decision: Equatable {
        /// Effective routing after this decision (nil = pointer/center).
        let zone: Zone?
        /// The control mode to publish.
        let mode: ControlMode
        /// What happened relative to `current`.
        let action: Action
    }

    /// Decides routing for one touch sample.
    ///
    /// Routing rules:
    /// - First touch of a stroke (`current == nil`): zone is chosen from
    ///   position — right edge → volume, left edge → brightness (pointer
    ///   when unsupported/disabled), top band → top bar, bottom band → seek,
    ///   middle → pointer fallback (or armed center stroke).
    /// - Mid-stroke crossing into a *different edge zone* switches instantly.
    /// - Crossing back to the middle NEVER steals an active zone; the zone
    ///   holds until the stroke ends (hysteresis — prevents mode flicker).
    /// - Disabled features never own a zone: the decision falls through to
    ///   pointer.
    static func decideZone(
        px: CGFloat,
        py: CGFloat,
        edge: CGFloat,
        top: CGFloat,
        bottom: CGFloat,
        current: Zone?,
        brightnessSupported: Bool,
        volumeEnabled: Bool,
        brightnessEnabled: Bool,
        topBarEnabled: Bool,
        seekEnabled: Bool
    ) -> Decision {
        var raw: Zone?
        if px >= 1 - edge {
            raw = .volume
        } else if px <= edge {
            raw = .brightness
        } else if py >= 1 - top {
            raw = .topBar
        } else if py <= bottom {
            raw = .seek
        }

        // Disabled or unsupported features do not own a zone.
        switch raw {
        case .volume where !volumeEnabled: raw = nil
        case .brightness where !(brightnessEnabled && brightnessSupported): raw = nil
        case .topBar where !topBarEnabled: raw = nil
        case .seek where !seekEnabled: raw = nil
        default: break
        }

        var effective: Zone?
        var action: Action = .keep

        if current == nil {
            effective = raw
            action = .switched(raw)
        } else if let raw, raw != current {
            // Crossed into a different edge zone: switch immediately.
            effective = raw
            action = .switched(raw)
        } else {
            // Same zone, or moved into the middle: hold the current zone.
            effective = current
            action = .keep
        }

        let mode = mode(for: effective, pointerAllowed: effective == nil)
        return Decision(zone: effective, mode: mode, action: action)
    }

    /// Maps a routing to the live control mode. Unrouted strokes use the
    /// pointer fallback (spec: center = pointer when the gesture is not a
    /// completed draw), so mode is `.pointer` whenever no zone owns it.
    static func mode(for zone: Zone?, pointerAllowed: Bool) -> ControlMode {
        switch zone {
        case .volume: return .volumeUp
        case .brightness: return .brightnessUp
        case .topBar: return .topBar(slot: nil)
        case .seek: return .seekForward
        case nil: return pointerAllowed ? .pointer : .armed
        }
    }
}
