//
//  HUD.swift
//
//  A transient heads-up display (volume/brightness/seek feedback) rendered
//  as a SwiftUI view inside a borderless, non-activating NSPanel, similar
//  in spirit to the macOS system HUD. It never steals key focus, so the
//  user's current app keeps receiving events while the finger is on the
//  trackpad.
//

import AppKit
import SwiftUI
import Combine

// MARK: - SwiftUI content

/// The rounded capsule shown inside the HUD panel.
struct HUDView: View {
    let action: String
    let value: Double      // 0...1 for meters; negative hides the meter
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 22)

            Text(action)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .lineLimit(1)

            if value >= 0 {
                HUDMeter(value: value)
                    .frame(width: 96, height: 6)
                Text("\(Int((min(max(value, 0), 1) * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .frame(width: 38, alignment: .trailing)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(
            // Dark translucent pill; .hudWindow material is lighter than we
            // want here, a plain semantic material also adapts away from dark
            // in light mode, so pin the color explicitly.
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(white: 0.08).opacity(0.86))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .fixedSize()
    }
}

/// Slim linear meter with a leading icon-free track and rounded fill.
private struct HUDMeter: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22))
                Capsule()
                    .fill(Color.white.opacity(0.95))
                    .frame(width: max(2, geo.size.width * CGFloat(min(max(value, 0), 1))))
            }
        }
    }
}

// MARK: - HUD controller

/// Owns the HUD panel; all public methods hop to the main queue themselves
/// so the gesture bridge can call them from any thread.
final class HUD {

    static let shared = HUD()

    /// How long the HUD stays up after the last update.
    private let autoHideInterval: TimeInterval = 1.4

    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    /// Cached content size so re-shows do not resize the panel mid-gesture.
    private var lastSize: CGSize = .zero

    private init() {}

    // MARK: - Public API

    /// Shows (or live-updates) the HUD. Safe to call from any thread.
    ///
    /// - Parameters:
    ///   - action: human label, e.g. "Volume".
    ///   - value: 0...1 meter value; pass a negative number to hide the meter.
    ///   - symbol: SF Symbol name for the leading icon.
    func show(action: String, value: Double, symbol: String) {
        dispatchMain { [weak self] in
            self?.present(action: action, value: value, symbol: symbol)
        }
    }

    /// Convenience for actions without a meter (slot triggers, mute, ...).
    func show(action: String, symbol: String) {
        show(action: action, value: -1, symbol: symbol)
    }

    /// Hides the HUD immediately. Safe to call from any thread.
    func hide() {
        dispatchMain { [weak self] in
            self?.hideNow()
        }
    }

    // MARK: - Main-thread implementation

    private func present(action: String, value: Double, symbol: String) {
        guard AppSettings.shared.showHUD else { return }

        let panel = ensurePanel()

        let root = HUDView(action: action, value: value, symbol: symbol)
        let host = NSHostingView(rootView: root)
        // Size to fit; the view uses .fixedSize() so this is exact.
        host.layoutSubtreeIfNeeded()
        var size = host.fittingSize
        if size.width < 1 {
            size = NSSize(width: 240, height: 44)
        }
        // Keep the panel the same size while a gesture is in flight so it
        // does not visibly jump as the label text width changes.
        if lastSize.width > 1 && abs(size.width - lastSize.width) < 28 {
            size = NSSize(width: max(size.width, lastSize.width), height: max(size.height, lastSize.height))
        }
        lastSize = size

        panel.contentView = host
        panel.setContentSize(size, animate: false)
        position(panel: panel, size: size)
        panel.orderFrontRegardless() // never makeKey: do not steal focus

        scheduleHide()
    }

    private func hideNow() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        // .nonactivatingPanel keeps the frontmost app frontmost; combined
        // with never calling makeKey(), the HUD is completely focus-neutral.
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true           // pure feedback, never clickable
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        // Floats at HUD level: above normal windows, below the Dock menu.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.hudWindow)))
        panel.isMovable = false

        self.panel = panel
        return panel
    }

    /// Bottom-center of the screen containing the pointer, about 18% of the
    /// screen height above the bottom edge (clear of the Dock).
    private func position(panel: NSPanel, size: NSSize) {
        let screen = screenForPointer()
        guard let frame = screen?.visibleFrame else { return }

        let inset = (screen?.frame.height ?? 900) * 0.18
        let x = frame.midX - size.width / 2
        let y = frame.minY + inset
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    private func screenForPointer() -> NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
            ?? NSScreen.main
    }

    private func scheduleHide() {
        hideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.hideNow()
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + autoHideInterval, execute: work)
    }

    private func dispatchMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }
}
