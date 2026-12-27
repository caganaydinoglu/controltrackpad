//
//  GuideOverlay.swift
//
//  A transparent, click-through full-screen overlay that teaches the control
//  zones: while you gesture, a translucent trackpad diagram shows which zone
//  is active, how far the gesture has progressed, which slot is targeted, and
//  the stroke trail. When idle, the same window can stay on screen as a
//  static "map" (open from the menu bar) until dismissed with Escape.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Zone mapping

/// Visual bands of the trackpad diagram.
enum OverlayZone: CaseIterable {
    case left
    case right
    case top
    case bottom
}

extension ControlMode {
    /// The diagram band this mode highlights, if any.
    var overlayZone: OverlayZone? {
        switch self {
        case .brightnessUp, .brightnessDown:
            return .left
        case .volumeUp, .volumeDown:
            return .right
        case .topBar:
            return .top
        case .seekBackward, .seekForward:
            return .bottom
        case .inactive, .armed, .pointer, .drawing:
            return nil
        }
    }

    /// Short Turkish label for the readout row.
    var overlayLabel: String {
        switch self {
        case .inactive:
            return ""
        case .armed:
            return L10n.t("Ready", "Hazır")
        case .volumeUp:
            return L10n.t("Volume Up", "Ses Aç")
        case .volumeDown:
            return L10n.t("Volume Down", "Ses Kıs")
        case .brightnessUp:
            return L10n.t("Brightness Up", "Parlaklık Artır")
        case .brightnessDown:
            return L10n.t("Brightness Down", "Parlaklık Azalt")
        case .pointer:
            return L10n.t("Pointer", "İmleç")
        case .topBar(let slot):
            return slot != nil
                ? L10n.t("Slot \(slot! + 1)", "Yuva \(slot! + 1)")
                : L10n.t("Top Bar", "Üst Çubuk")
        case .seekBackward:
            return L10n.t("Seek Backward", "Geri Sar")
        case .seekForward:
            return L10n.t("Seek Forward", "İleri Sar")
        case .drawing:
            return L10n.t("Drawing", "Çizim")
        }
    }

    /// SF Symbol for the readout row.
    var overlaySymbol: String {
        switch self {
        case .inactive, .armed:
            return "hand.draw"
        case .volumeUp:
            return "speaker.wave.3"
        case .volumeDown:
            return "speaker.wave.1"
        case .brightnessUp:
            return "sun.max"
        case .brightnessDown:
            return "sun.min"
        case .pointer:
            return "cursorarrow.rays"
        case .topBar:
            return "menubar.dock.rectangle"
        case .seekBackward:
            return "backward.frame"
        case .seekForward:
            return "forward.frame"
        case .drawing:
            return "scribble"
        }
    }
}

// MARK: - Model

/// Observable state rendered by `OverlayView`; `GuideOverlay` owns it.
final class OverlayModel: ObservableObject {
    @Published var mode: ControlMode = .inactive
    @Published var progress: CGFloat = 0
    @Published var slot: Int?
    @Published var trail: [StrokePoint] = []
    @Published var liveVisible = false
    /// Static "map" face while the user is studying the zones.
    @Published var guideVisible = false
    /// Canvas size (the overlay panel's screen size), set by the controller
    /// whenever the panel is laid out.
    @Published var canvasSize: CGSize?

    var active: Bool { liveVisible || guideVisible }
}

// MARK: - Shared geometry

/// Single source of truth for the pad's on-screen geometry so the overlay,
/// the pointer mode, and the simulator can all agree. All unit-square math
/// is y-up (trackpad space); AppKit rects inherit that.
enum TrackpadGeometry {
    /// Width / height of the drawn pad.
    static let aspect: CGFloat = 1.6

    /// Preferred diagram width for a given screen width.
    static func diagramWidth(forScreenWidth screenWidth: CGFloat) -> CGFloat {
        min(340, screenWidth * 0.32)
    }

    /// AppKit rect (y-up) of the pad on `screen`, in its visible frame.
    static func padRect(on screen: NSScreen, guide: Bool = false) -> NSRect {
        let visible = screen.visibleFrame
        let width = diagramWidth(forScreenWidth: visible.width)
        let height = (width / aspect).rounded()
        let factor: CGFloat = guide ? 0.36 : 0.30
        return NSRect(
            x: visible.midX - width / 2,
            y: visible.minY + visible.height * factor,
            width: width,
            height: height
        )
    }

    /// A unit-square point (y-up, origin bottom-left) in the pad rect's space.
    static func point(_ p: StrokePoint, in rect: NSRect) -> CGPoint {
        CGPoint(x: rect.minX + CGFloat(p.x) * rect.width,
                y: rect.minY + CGFloat(p.y) * rect.height)
    }

    /// Band rectangles for the given thresholds (pad-local, y-up).
    static func zoneRects(settings: AppSettings) -> [OverlayZone: NSRect] {
        let l = settings.edgeThreshold
        let t = settings.topThreshold
        let b = settings.bottomThreshold
        return [
            .left: NSRect(x: 0, y: 0, width: l, height: 1),
            .right: NSRect(x: 1 - l, y: 0, width: l, height: 1),
            // y-up: the top zone starts at y = topThreshold.
            .top: NSRect(x: 0, y: t, width: 1, height: 1 - t),
            .bottom: NSRect(x: 0, y: 0, width: 1, height: b),
        ]
    }
}

// MARK: - View

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        let fallback = NSScreen.main.map { $0.frame.size } ?? CGSize(width: 1, height: 1)
        let size = model.canvasSize ?? fallback
        let pad = padRect(in: size)
        ZStack(alignment: .topLeading) {
            if model.guideVisible {
                guideFace(pad: pad)
            } else {
                liveFace(pad: pad)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .ignoresSafeArea()
    }

    /// The pad rect in this SwiftUI space (y-down), matching exactly what
    /// `GuideOverlay.padRectOnScreen()` reports in screen coordinates.
    private func padRect(in size: CGSize) -> CGRect {
        let source = NSScreen.screens.first(where: {
            abs($0.frame.width - size.width) < 1 && abs($0.frame.height - size.height) < 1
        }) ?? NSScreen.main ?? NSScreen()
        let appKit = TrackpadGeometry.padRect(on: source, guide: model.guideVisible)
        // Panel content spans screen.frame, so drop the origin, then flip.
        return appKit.offsetBy(dx: -source.frame.minX, dy: -source.frame.minY)
            .swiftUI(in: size)
    }

    // MARK: Faces

    private func liveFace(pad: CGRect) -> some View {
        let zone = model.mode.overlayZone
        return ZStack(alignment: .topLeading) {
            padShell(pad: pad, dim: true)
            if let zone {
                highlight(zone: zone, pad: pad)
            }
            trailPath(pad: pad)
            if case .topBar = model.mode {
                slotChips(pad: pad, highlight: model.slot)
            }
            if model.mode != .inactive {
                readout(pad: pad)
            }
        }
        .opacity(model.liveVisible ? 1 : 0)
    }

    private func guideFace(pad: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            padShell(pad: pad, dim: false)
            // The top band is shown by the slot chips themselves; a badge there
            // would sit on top of them.
            ForEach(OverlayZone.allCases.filter { $0 != .top }, id: \.self) { zone in
                guideZoneBadge(zone: zone, pad: pad)
            }
            slotChips(pad: pad, highlight: nil)
            VStack(spacing: 4) {
                Text(L10n.t("Trackpad Control Guide", "Trackpad Kontrol Rehberi"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                Text(L10n.t("Drag from the edges · Press Escape to close",
                            "Kenarlardan sürükleyin · Escape ile kapatın"))
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .position(x: pad.midX, y: pad.minY - 44)
        }
    }

    // MARK: Pad building blocks

    private func padShell(pad: CGRect, dim: Bool) -> some View {
        RoundedRectangle(cornerRadius: pad.width * 0.08, style: .continuous)
            .fill(Color.black.opacity(dim ? 0.35 : 0.45))
            .overlay(
                RoundedRectangle(cornerRadius: pad.width * 0.08, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.25), lineWidth: 1.5)
            )
            .overlay(
                // Faint crosshair through the pad centre for orientation.
                Path { p in
                    p.move(to: CGPoint(x: pad.midX, y: pad.minY + 10))
                    p.addLine(to: CGPoint(x: pad.midX, y: pad.maxY - 10))
                }
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
            )
            .frame(width: pad.width, height: pad.height)
            .position(x: pad.midX, y: pad.midY)
    }

    private func highlight(zone: OverlayZone, pad: CGRect) -> some View {
        let local = TrackpadGeometry.zoneRects(settings: settings)[zone] ?? .zero
        return RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.white.opacity(0.18))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.5), lineWidth: 1)
            )
            .frame(width: local.width * pad.width, height: local.height * pad.height)
            .position(x: pad.minX + (local.minX + local.width / 2) * pad.width,
                      y: pad.minY + (1 - local.maxY + local.height / 2) * pad.height)
    }

    private func guideZoneBadge(zone: OverlayZone, pad: CGRect) -> some View {
        let local = TrackpadGeometry.zoneRects(settings: settings)[zone] ?? .zero
        let rect = CGRect(
            x: pad.minX + local.minX * pad.width,
            y: pad.minY + (1 - local.maxY) * pad.height,
            width: local.width * pad.width,
            height: local.height * pad.height
        )
        let (symbol, label): (String, String)
        switch zone {
        case .left: (symbol, label) = ("sun.max", L10n.t("Brightness", "Parlaklık"))
        case .right: (symbol, label) = ("speaker.wave.2", L10n.t("Volume", "Ses"))
        case .top: (symbol, label) = ("square.grid.2x2", L10n.t("Slots", "Yuvalar"))
        case .bottom: (symbol, label) = ("forward.frame", L10n.t("Media", "Medya"))
        }
        let badge = HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
            Text(label).font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.white.opacity(0.10)))
        .fixedSize()

        // Keep every badge fully inside the pad: side badges sit just inside
        // the left/right edges, the bottom badge just above the bottom edge.
        switch zone {
        case .left:
            return AnyView(badge.frame(width: pad.width, height: rect.height, alignment: .leading)
                .padding(.horizontal, 10)
                .frame(width: pad.width, alignment: .leading)
                .position(x: pad.midX, y: rect.midY))
        case .right:
            return AnyView(badge.frame(width: pad.width, height: rect.height, alignment: .trailing)
                .padding(.horizontal, 10)
                .frame(width: pad.width, alignment: .trailing)
                .position(x: pad.midX, y: rect.midY))
        case .bottom:
            return AnyView(badge.position(x: pad.midX, y: pad.maxY - rect.height / 2 - 2))
        case .top:
            return AnyView(badge.position(x: pad.midX, y: rect.midY))
        }
    }

    @ViewBuilder
    private func trailPath(pad: CGRect) -> some View {
        if model.trail.count > 1 {
            Path { path in
                for (index, point) in model.trail.enumerated() {
                    // Unit square is y-up; SwiftUI is y-down.
                    let p = CGPoint(
                        x: pad.minX + CGFloat(point.x) * pad.width,
                        y: pad.minY + (1 - CGFloat(point.y)) * pad.height
                    )
                    if index == 0 {
                        path.move(to: p)
                    } else {
                        path.addLine(to: p)
                    }
                }
            }
            .stroke(Color.white.opacity(0.85),
                    style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        }
    }

    private func slotChips(pad: CGRect, highlight: Int?) -> some View {
        let slots = Array(settings.topSlots.prefix(5))
        guard !slots.isEmpty else { return AnyView(EmptyView()) }
        let inset: CGFloat = 7
        let gap: CGFloat = 6
        let count = CGFloat(slots.count)
        let sliceWidth = (pad.width - 2 * inset) / count
        let chipWidth = sliceWidth - gap
        let bandHeight = pad.height * CGFloat(1 - settings.topThreshold)
        let chipHeight = min(chipWidth, max(22, bandHeight - 8))
        return AnyView(
            ForEach(Array(slots.enumerated()), id: \.element.id) { index, config in
                // Equal horizontal slices, matching the drag-zone slot mapping.
                let center = pad.minX + inset + sliceWidth * (CGFloat(index) + 0.5)
                VStack(spacing: 2) {
                    Image(systemName: config.symbol)
                        .font(.system(size: chipHeight * 0.34, weight: .medium))
                    Text(config.label)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: chipWidth - 6)
                }
                .foregroundStyle(.white.opacity(highlight == index ? 1 : 0.65))
                .frame(width: chipWidth, height: chipHeight)
                .background(
                    RoundedRectangle(cornerRadius: min(9, chipHeight * 0.28), style: .continuous)
                        .fill(highlight == index
                              ? Color.white.opacity(0.30)
                              : Color.white.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: min(9, chipHeight * 0.28), style: .continuous)
                        .strokeBorder(Color.white.opacity(highlight == index ? 0.7 : 0.15),
                                      lineWidth: 1)
                )
                .position(x: center, y: pad.minY + bandHeight / 2)
            }
        )
    }

    private func readout(pad: CGRect) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: model.mode.overlaySymbol)
                Text(model.mode.overlayLabel)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.22))
                    Capsule()
                        .fill(Color.white.opacity(0.95))
                        .frame(width: max(2, geo.size.width * CGFloat(min(max(model.progress, 0), 1))))
                }
            }
            .frame(width: 120, height: 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.black.opacity(0.6)))
        .position(x: pad.midX, y: pad.maxY + 40)
    }
}

private extension NSRect {
    /// Flips into a SwiftUI coordinate space of the given canvas size (y-down).
    func swiftUI(in size: CGSize) -> CGRect {
        CGRect(x: minX, y: size.height - maxY, width: width, height: height)
    }
}

// MARK: - Window

/// Manages the overlay panel. Only visible while a control gesture runs, or
/// while the static guide is open from the menu.
final class GuideOverlay {
    static let shared = GuideOverlay()

    let model = OverlayModel()

    private let panel: NSPanel
    private let settings = AppSettings.shared
    private var hosting: NSHostingView<OverlayView>?

    private init() {
        panel = NSPanel(
            contentRect: NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false

        installContentIfNeeded()
        model.canvasSize = panel.frame.size
    }

    /// Shows the live gesture indicator (no-op when the user disabled it).
    func update(mode: ControlMode, progress: CGFloat, slot: Int?, trail: [StrokePoint]) {
        let onMain = {
            self.model.mode = mode
            self.model.progress = min(max(progress, 0), 1)
            self.model.slot = slot
            self.model.trail = trail
            let wantLive = mode.overlayZone != nil
                || mode == .armed
                || mode == .pointer
                || mode == .drawing
            if wantLive && !self.model.liveVisible {
                self.model.liveVisible = true
                if !self.model.guideVisible { self.present() }
            } else if !wantLive && self.model.liveVisible && !self.model.guideVisible {
                self.model.liveVisible = false
                self.panel.orderOut(nil)
            }
        }
        if Thread.isMainThread { onMain() } else { DispatchQueue.main.sync(execute: onMain) }
    }

    /// Opens the static "map" until `hide()` (bound to the menu).
    func show() {
        let onMain = {
            self.model.guideVisible = true
            self.present(allowWhenDisabled: true)
        }
        if Thread.isMainThread { onMain() } else { DispatchQueue.main.async(execute: onMain) }
    }

    func hide() {
        let onMain = {
            self.model.guideVisible = false
            if !self.model.liveVisible { self.panel.orderOut(nil) }
        }
        if Thread.isMainThread { onMain() } else { DispatchQueue.main.async(execute: onMain) }
    }

    func toggleGuide() {
        if model.guideVisible { hide() } else { show() }
    }

    /// Current pad rect in screen coordinates (for the pointer mode, etc.).
    static func padRectOnScreen() -> NSRect {
        let screen = NSScreen.main ?? NSScreen.screens.first ?? NSScreen()
        return TrackpadGeometry.padRect(on: screen)
    }

    // MARK: Private

    private func present(allowWhenDisabled: Bool = false) {
        guard allowWhenDisabled || settings.showGuideOverlay else { return }
        installContentIfNeeded()
        layoutPanel()
        panel.orderFrontRegardless()
    }

    private func installContentIfNeeded() {
        guard hosting == nil else { return }
        let view = OverlayView(model: model, settings: settings)
        let host = NSHostingView(rootView: view)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        hosting = host
    }

    private func layoutPanel() {
        // The overlay covers the screen the cursor is on (falls back to main).
        let cursor = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(cursor, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
            ?? NSScreen()
        panel.setFrame(screen.frame, display: true)
        hosting?.frame = NSRect(origin: .zero, size: screen.frame.size)
        if model.canvasSize != screen.frame.size {
            model.canvasSize = screen.frame.size
        }
    }
}
