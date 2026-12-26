//
//  GuideOverlay.swift
//
//  Transparent full-screen overlay with two faces:
//
//  1. A live gesture indicator: while a control gesture is in flight it
//     highlights the active zone on a trackpad diagram and shows the current
//     value (icon + progress bar + slot highlight).
//  2. A "Show me how" guide: the same diagram with every zone labeled,
//     toggled from the menu so the user can learn the layout.
//
//  The overlay lives in a borderless, non-activating, click-through NSPanel
//  that covers the whole screen, so it never intercepts input and never
//  steals focus from the frontmost app.
//

import AppKit
import SwiftUI
import Combine

// MARK: - Zones

/// The four edge zones of the virtual trackpad the overlay draws.
/// The gesture engine owns the authoritative hit-testing; this enum only
/// exists so the overlay can map a `ControlMode` back to the region it
/// should highlight.
enum OverlayZone {
    case left     // brightness
    case right    // volume
    case top      // quick-access bar
    case bottom   // media seek
}

extension ControlMode {
    /// The zone this mode occupies in the diagram, or nil for modes that
    /// are not tied to an edge zone.
    var overlayZone: OverlayZone? {
        switch self {
        case .brightnessUp, .brightnessDown: return .left
        case .volumeUp, .volumeDown:         return .right
        case .topBar:                        return .top
        case .seekBackward, .seekForward:    return .bottom
        case .inactive, .armed, .pointer, .drawing: return nil
        }
    }

    /// Short label shown in the live readout (Turkish, matching the menu).
    var overlayLabel: String {
        switch self {
        case .inactive:            return ""
        case .armed:               return "Hazır"
        case .volumeUp:            return "Ses Aç"
        case .volumeDown:          return "Ses Kıs"
        case .brightnessUp:        return "Parlaklık Artır"
        case .brightnessDown:      return "Parlaklık Azalt"
        case .pointer:             return "İmleç"
        case .topBar:              return "Hızlı Erişim"
        case .seekBackward:        return "Geri Sar"
        case .seekForward:         return "İleri Sar"
        case .drawing:             return "Hareket Çiz"
        }
    }

    /// SF Symbol shown in the live readout.
    var overlaySymbol: String {
        switch self {
        case .inactive:            return "circle"
        case .armed:               return "hand.draw"
        case .volumeUp:            return "speaker.wave.2"
        case .volumeDown:          return "speaker.wave.1"
        case .brightnessUp:        return "sun.max"
        case .brightnessDown:      return "sun.min"
        case .pointer:             return "cursorarrow.rays"
        case .topBar:              return "square.grid.3x3"
        case .seekBackward:        return "backward.fill"
        case .seekForward:         return "forward.fill"
        case .drawing:             return "paintbrush.pointed"
        }
    }
}

// MARK: - View model

/// Observable state driving the overlay view. Mutated only on the main
/// thread (GuideOverlay hops there for every public call).
final class OverlayModel: ObservableObject {
    /// Current gesture mode (drives which zone is highlighted).
    @Published var mode: ControlMode = .inactive
    /// 0...1 progress of the in-flight gesture.
    @Published var progress: CGFloat = 0
    /// Index of the highlighted top-bar slot, if any.
    @Published var slot: Int?
    /// Recent stroke points in normalized trackpad space (y-up).
    @Published var trail: [StrokePoint] = []
    /// Whether the static "how it works" guide is displayed.
    @Published var guideVisible: Bool = false

    /// True when a live gesture deserves a visible overlay.
    var showsLiveIndicator: Bool {
        switch mode {
        case .inactive: return false
        default:        return true
        }
    }
}

// MARK: - Zone geometry

/// Geometry shared by the overlay drawing and the gesture engine: the
/// virtual trackpad is the unit square (x: 0...1 left→right,
/// y: 0...1 bottom→top, same orientation as StrokePoint) mapped into a
/// rect on screen.
enum TrackpadGeometry {
    /// Typical physical trackpad aspect ratio (width / height).
    static let aspect: CGFloat = 1.6

    /// Diagram width for a screen of the given width.
    static func diagramWidth(forScreenWidth screenWidth: CGFloat) -> CGFloat {
        min(340, screenWidth * 0.32)
    }

    /// The diagram rect for the given screen, in the screen's coordinate
    /// space (bottom-left origin, AppKit style). Centered horizontally;
    /// when `guide` is true it sits at the screen center, otherwise low on
    /// screen above the Dock.
    static func padRect(on screen: NSScreen, guide: Bool) -> NSRect {
        let frame = screen.frame
        let width = diagramWidth(forScreenWidth: frame.width)
        let height = width / aspect
        let x = frame.midX - width / 2
        // The live indicator floats just above the Dock (~18% of height);
        // the guide sits dead center so captions have room.
        let y = guide ? frame.midY - height / 2
                      : frame.minY + frame.height * 0.18
        return NSRect(x: x, y: y, width: width, height: height)
    }

    /// Maps a normalized point (0...1, y-up) into `rect` (AppKit space).
    static func point(_ p: StrokePoint, in rect: NSRect) -> NSPoint {
        NSPoint(x: rect.minX + CGFloat(p.x) * rect.width,
                y: rect.minY + CGFloat(p.y) * rect.height)
    }

    /// Zone rects in the unit square (y-up), from the user's thresholds.
    static func zoneRects(settings: AppSettings) -> (left: CGRect, right: CGRect, top: CGRect, bottom: CGRect) {
        let e = CGFloat(settings.edgeThreshold)
        let bandHeight = 1.0 - CGFloat(settings.topThreshold) // top strip thickness
        let b = CGFloat(settings.bottomThreshold)
        return (
            left:   CGRect(x: 0,     y: 0,                width: e, height: 1),
            right:  CGRect(x: 1 - e, y: 0,                width: e, height: 1),
            top:    CGRect(x: 0,     y: 1 - bandHeight,   width: 1, height: bandHeight),
            bottom: CGRect(x: 0,     y: 0,                width: 1, height: b)
        )
    }
}

// MARK: - SwiftUI content

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    @ObservedObject var settings = AppSettings.shared

    /// Which zone the current mode occupies in the diagram, or nil.
    private var highlight: OverlayZone? { model.mode.overlayZone }

    var body: some View {
        GeometryReader { geo in
            let width = TrackpadGeometry.diagramWidth(forScreenWidth: geo.size.width)
            let height = width / TrackpadGeometry.aspect
            let guide = model.guideVisible
            // TrackpadGeometry places the diagram using AppKit's bottom-left
            // origin; GeometryReader space has y growing downward, so flip.
            let appKitBottomY = guide ? geo.size.height / 2 - height / 2
                                      : geo.size.height * 0.18
            let rect = CGRect(
                x: geo.size.width / 2 - width / 2,
                y: geo.size.height - appKitBottomY - height,
                width: width,
                height: height
            )
            ZStack {
                if guide {
                    Color.black.opacity(0.35) // dim behind the guide
                    guideContent(rect: rect)
                } else if model.showsLiveIndicator {
                    liveContent(rect: rect)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
    }

    // MARK: Live gesture indicator

    @ViewBuilder
    private func liveContent(rect: CGRect) -> some View {
        let zones = TrackpadGeometry.zoneRects(settings: settings)
        ZStack {
            padOutline(rect: rect)
            // Highlight the active zone.
            if let h = highlight {
                zoneShape(h, in: rect, zones: zones)
                    .fill(Color.white.opacity(0.22))
            }
            // Finger trail.
            if model.trail.count > 1 {
                trailPath(in: rect)
            }
            // Slot chips along the top band.
            if highlight == .top {
                slotChips(in: rect)
            }
            // Value readout under the diagram.
            readout
                .position(x: rect.midX, y: rect.maxY + 34)
        }
    }

    private var readout: some View {
        let showValue = model.progress > 0
        return HStack(spacing: 8) {
            Image(systemName: model.mode.overlaySymbol)
                .font(.system(size: 14, weight: .medium))
            Text(model.mode.overlayLabel)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
            if showValue {
                HUDMeter(fraction: model.progress)
                    .frame(width: 72, height: 5)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(white: 0.08).opacity(0.86))
        )
        .fixedSize()
    }

    // MARK: Guide ("show me how")

    @ViewBuilder
    private func guideContent(rect: CGRect) -> some View {
        let zones = TrackpadGeometry.zoneRects(settings: settings)
        let edge = CGFloat(settings.edgeThreshold)
        ZStack {
            padOutline(rect: rect)
            zoneShape(.left, in: rect, zones: zones)
                .fill(Color.orange.opacity(0.25))
            zoneShape(.right, in: rect, zones: zones)
                .fill(Color.blue.opacity(0.25))
            zoneShape(.top, in: rect, zones: zones)
                .fill(Color.green.opacity(0.25))
            zoneShape(.bottom, in: rect, zones: zones)
                .fill(Color.purple.opacity(0.25))

            // Zone captions.
            Image(systemName: "sun.max")
                .position(x: rect.minX + rect.width * edge / 2, y: rect.midY)
            Image(systemName: "speaker.wave.2")
                .position(x: rect.maxX - rect.width * edge / 2, y: rect.midY)
            Image(systemName: "cursorarrow.rays")
                .font(.system(size: 22))
                .position(x: rect.midX, y: rect.midY)
                .opacity(0.6)
            slotChips(in: rect)
            Image(systemName: "backward.fill")
                .font(.system(size: 12))
                .position(x: rect.minX + 24, y: rect.maxY - rect.height * CGFloat(settings.bottomThreshold) / 2)
            Image(systemName: "forward.fill")
                .font(.system(size: 12))
                .position(x: rect.maxX - 24, y: rect.maxY - rect.height * CGFloat(settings.bottomThreshold) / 2)

            VStack(spacing: 14) {
                Text("ControlTrackpad")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text(guideLegend)
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
                Text("İki parmağını trackpad'e koyup Control'e basılı tut.\nSol kenar: parlaklık, sağ kenar: ses. Bırakınca biter.")
                    .font(.system(size: 11))
                    .opacity(0.75)
            }
            .position(x: rect.midX, y: max(70, rect.minY - 110))

            Text("Kapatmak için Escape'e bas veya menüden \"Rehberi Göster\"i seç.")
                .font(.system(size: 11))
                .opacity(0.7)
                .position(x: rect.midX, y: rect.maxY + 60)
        }
        .foregroundStyle(.white)
    }

    private var guideLegend: String {
        """
        Sol kenar: Parlaklık  •  Sağ kenar: Ses
        Üst şerit: Hızlı erişim  •  Alt şerit: İleri/Geri sar
        """
    }

    // MARK: Shared drawing pieces

    private func padOutline(rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: rect.width * 0.08, style: .continuous)
            .strokeBorder(Color.white.opacity(0.5), lineWidth: 1.5)
            .background(
                RoundedRectangle(cornerRadius: rect.width * 0.08, style: .continuous)
                    .fill(Color.black.opacity(0.35))
            )
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }

    /// The highlight shape for a zone, in panel coordinates. Unit-square
    /// zone rects are y-up (trackpad space) while GeometryReader space is
    /// y-down, so the unit rect is flipped before being mapped into `rect`.
    private func zoneShape(_ zone: OverlayZone, in rect: CGRect,
                           zones: (left: CGRect, right: CGRect, top: CGRect, bottom: CGRect)) -> some View {
        let unit: CGRect
        switch zone {
        case .left:   unit = zones.left
        case .right:  unit = zones.right
        case .top:    unit = zones.top
        case .bottom: unit = zones.bottom
        }
        let flipped = CGRect(x: unit.minX, y: 1 - unit.maxY, width: unit.width, height: unit.height)
        return Rectangle()
            .frame(width: flipped.width * rect.width, height: flipped.height * rect.height)
            .position(
                x: rect.minX + flipped.midX * rect.width,
                y: rect.minY + flipped.midY * rect.height
            )
    }

    private func trailPath(in rect: CGRect) -> some View {
        Path { path in
            // SwiftUI GeometryReader space is y-down; StrokePoint is y-up,
            // so flip y when mapping into the rect.
            for (index, p) in model.trail.enumerated() {
                let pt = CGPoint(
                    x: rect.minX + CGFloat(p.x) * rect.width,
                    y: rect.maxY - CGFloat(p.y) * rect.height
                )
                if index == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
        }
        .stroke(Color.white.opacity(0.85),
                style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
    }

    private func slotChips(in rect: CGRect) -> some View {
        let slots = settings.topSlots
        let bandHeight = 1.0 - CGFloat(settings.topThreshold)
        return HStack(spacing: 10) {
            ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                Image(systemName: slot.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(model.slot == index
                                  ? Color.white.opacity(0.9)
                                  : Color.white.opacity(0.18))
                    )
                    .foregroundStyle(model.slot == index ? Color.black : Color.white)
            }
        }
        // Center of the top strip in y-down panel coordinates.
        .position(x: rect.midX, y: rect.minY + rect.height * bandHeight / 2)
    }
}

// MARK: - Controller

/// Owns the overlay panel. All public methods are thread-safe: they hop to
/// the main queue internally.
final class GuideOverlay {

    static let shared = GuideOverlay()

    let model = OverlayModel()

    private var panel: NSPanel?
    private var cancellables: Set<AnyCancellable> = []

    // The panel and its model are only ever touched from the main queue;
    // every entry point below dispatches there first.
    private init() {
        // Mirror settings changes (thresholds, slot config, the overlay
        // enable switch) into the live view.
        AppSettings.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.model.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    // MARK: Public API (any thread)

    /// Shows the overlay. Only takes effect while the "guide overlay"
    /// setting is enabled.
    func show() {
        dispatchMain { [weak self] in
            guard let self, AppSettings.shared.showGuideOverlay else { return }
            self.ensurePanel()?.orderFrontRegardless()
        }
    }

    func hide() {
        dispatchMain { [weak self] in
            guard let self else { return }
            self.model.guideVisible = false
            self.panel?.orderOut(nil)
        }
    }

    /// Toggles the static "Show me how" guide.
    func toggleGuide() {
        dispatchMain { [weak self] in
            guard let self else { return }
            self.model.guideVisible.toggle()
            if self.model.guideVisible {
                guard AppSettings.shared.showGuideOverlay else {
                    self.model.guideVisible = false
                    return
                }
                self.ensurePanel()?.orderFrontRegardless()
            } else if !self.model.showsLiveIndicator {
                self.panel?.orderOut(nil)
            }
        }
    }

    /// Live gesture feedback from the bridge. Cheap enough to call on every
    /// motion event; the SwiftUI view only redraws when values change.
    ///
    /// - Parameters:
    ///   - mode: current gesture mode.
    ///   - progress: 0...1 for sliders (volume/brightness).
    ///   - slot: highlighted top-bar slot index, if any.
    ///   - trail: recent stroke points in normalized trackpad space.
    func update(mode: ControlMode, progress: CGFloat, slot: Int?, trail: [StrokePoint]) {
        dispatchMain { [weak self] in
            guard let self else { return }
            self.model.mode = mode
            self.model.progress = progress
            self.model.slot = slot
            self.model.trail = Array(trail.suffix(40))

            let wantVisible = AppSettings.shared.showGuideOverlay
                && (self.model.showsLiveIndicator || self.model.guideVisible)
            if wantVisible {
                self.ensurePanel()?.orderFrontRegardless()
            } else {
                self.panel?.orderOut(nil)
            }
        }
    }

    /// Maps the current screen to the virtual trackpad rect, in screen
    /// coordinates with the same orientation as StrokePoint (bottom-left
    /// origin, y-up). Gesture code can use this to render trails or compute
    /// thresholds against real pixels.
    ///
    /// - Returns: nil when no screen is available.
    static func padRectOnScreen() -> NSRect? {
        guard let screen = NSScreen.main else { return nil }
        return TrackpadGeometry.padRect(on: screen, guide: false)
    }

    // MARK: Panel (main queue only)

    private func ensurePanel() -> NSPanel? {
        if let panel {
            fitToScreen(panel)
            return panel
        }
        guard let screen = NSScreen.main else { return nil }

        // Borderless + non-activating: showing the overlay never changes the
        // key window, so the user keeps typing in their app.
        let panel = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true // fully click-through
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        // Just under the menu bar, above normal windows.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusBarWindow)) - 1)
        panel.isMovable = false

        let host = NSHostingView(rootView: OverlayView(model: model))
        host.frame = NSRect(origin: .zero, size: screen.frame.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        self.panel = panel
        return panel
    }

    /// Keeps the panel aligned when displays change or the resolution moves.
    private func fitToScreen(_ panel: NSPanel) {
        guard let screen = NSScreen.main else { return }
        if panel.frame != screen.frame {
            panel.setFrame(screen.frame, display: true)
        }
    }

    private func dispatchMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }
}
