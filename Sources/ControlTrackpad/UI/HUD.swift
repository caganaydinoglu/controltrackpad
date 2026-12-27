//
//  HUD.swift
//
//  Transient heads-up display for volume, brightness, media seek, top-bar
//  slots and shape feedback. Mirrors the system HUD language: a small
//  top-right glass card (Liquid Glass on macOS 26+, hudWindow material
//  before that) with an SF Symbol and either a level bar or a short label.
//  The panel is borderless, click-through and never becomes key, so the
//  user's current app keeps focus.
//

import AppKit
import SwiftUI
import Combine

// MARK: - SwiftUI content

/// Content shown inside the HUD card.
enum HUDContent: Equatable {
    /// Continuous value with a level bar (volume, brightness).
    case slider(icon: String, value: Double)
    /// One-shot feedback with an icon and a short label (seek, slots, shapes).
    case message(icon: String, text: String)
}

/// Observable model backing the single hosted HUD view.
final class HUDModel: ObservableObject {
    @Published var content: HUDContent = .message(icon: "hand.draw", text: "")
}

/// Root SwiftUI view hosted inside the glass container.
struct HUDRootView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        Group {
            switch model.content {
            case .slider(let icon, let value):
                HStack(spacing: 14) {
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .medium))
                        .frame(width: 26, height: 26)
                    LevelBar(value: value)
                        .frame(height: 8)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Level")
                .accessibilityValue("\(Int((min(max(value, 0), 1) * 100).rounded()))%")

            case .message(let icon, let text):
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                    Text(text)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                }
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Slim system-style level bar.
struct LevelBar: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            let clamped = min(max(value, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.16))
                Capsule()
                    .fill(Color.primary.opacity(0.95))
                    .frame(width: clamped > 0.001
                           ? max(8, geo.size.width * CGFloat(clamped))
                           : 0)
            }
        }
        .animation(.easeOut(duration: 0.12), value: value)
    }
}

// MARK: - HUD controller

/// Owns the HUD panel; all public methods hop to the main queue themselves
/// so the gesture engine can call them from any thread.
final class HUD {

    static let shared = HUD()

    /// How long the HUD stays up after the last update.
    private let autoHideInterval: TimeInterval = 1.3
    private let sliderSize = NSSize(width: 208, height: 56)
    private let messageHeight: CGFloat = 50

    private var panel: NSPanel?
    private var container: NSView?
    private var hosting: NSHostingView<HUDRootView>?
    private let model = HUDModel()
    private var hideWorkItem: DispatchWorkItem?
    private var isVisible = false

    private init() {}

    // MARK: - Public API

    /// Shows or live-updates the level-bar HUD (volume, brightness).
    /// `action` is used for accessibility only; the visual matches the system
    /// HUD (icon + bar). Safe to call from any thread.
    func show(action: String, value: Double, symbol: String) {
        dispatchMain { [weak self] in
            self?.present(.slider(icon: symbol, value: min(max(value, 0), 1)))
        }
    }

    /// Convenience for actions without a meter (seek, slots, shapes, errors).
    func show(action: String, symbol: String) {
        dispatchMain { [weak self] in
            self?.present(.message(icon: symbol, text: action))
        }
    }

    /// Hides the HUD immediately. Safe to call from any thread.
    func hide() {
        dispatchMain { [weak self] in
            self?.hideNow(animated: true)
        }
    }

    // MARK: - Main-thread implementation

    private func present(_ content: HUDContent) {
        guard AppSettings.shared.showHUD else {
            hideNow(animated: false)
            return
        }

        let panel = ensurePanel()
        if model.content != content {
            model.content = content
        }

        let size = size(for: content)
        container?.frame = NSRect(origin: .zero, size: size)
        hosting?.frame = container?.bounds ?? NSRect(origin: .zero, size: size)
        panel.setContentSize(size)
        position(panel: panel, size: size)

        if !isVisible {
            isVisible = true
            panel.alphaValue = 0
            panel.orderFrontRegardless() // never makeKey: do not steal focus
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                panel.animator().alphaValue = 1
            }
        } else if panel.alphaValue < 1 {
            panel.alphaValue = 1
        }
        scheduleHide()
    }

    private func hideNow(animated: Bool) {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        guard let panel, isVisible else { return }
        isVisible = false
        guard animated else {
            panel.alphaValue = 0
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.isVisible else { return }
            panel.orderOut(nil)
        })
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        // .nonactivatingPanel keeps the frontmost app frontmost; combined
        // with never calling makeKey(), the HUD is completely focus-neutral.
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: sliderSize),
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
        // Floats at status-bar level: above normal windows and the menu bar,
        // below the Dock and pop-up menus (same tier as system HUDs).
        panel.level = .statusBar
        panel.isMovable = false
        panel.isReleasedWhenClosed = false

        let host = NSHostingView(rootView: HUDRootView(model: model))
        host.autoresizingMask = [.width, .height]

        let container = makeGlassContainer(radius: 16)
        container.frame = NSRect(origin: .zero, size: sliderSize)
        host.frame = container.bounds
        if #available(macOS 26.0, *), NSClassFromString("NSGlassEffectView") != nil {
            // NSGlassEffectView embeds its content inside the glass effect.
            container.setValue(host, forKey: "contentView")
        } else {
            container.addSubview(host)
        }
        panel.contentView = container

        self.panel = panel
        self.container = container
        self.hosting = host
        return panel
    }

    /// Liquid Glass on macOS 26+ (resolved dynamically so the binary still
    /// builds against older SDKs); hudWindow vibrancy on older systems.
    private func makeGlassContainer(radius: CGFloat) -> NSView {
        if let cls = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let glass = cls.init(frame: .zero)
            glass.setValue(radius, forKey: "cornerRadius")
            glass.setValue(0, forKey: "style") // .regular
            return glass
        }
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = radius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        return effect
    }

    private func size(for content: HUDContent) -> NSSize {
        switch content {
        case .slider:
            return sliderSize
        case .message(_, let text):
            let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
            let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
            let width = min(max(18 + 22 + 10 + ceil(textWidth) + 18, 108), 360)
            return NSSize(width: width, height: messageHeight)
        }
    }

    /// Top-right corner below the menu bar, on the screen containing the
    /// pointer — like the system volume / brightness HUD.
    private func position(panel: NSPanel, size: NSSize) {
        guard let screen = screenForPointer() else { return }
        let vf = screen.visibleFrame
        let x = vf.maxX - size.width - 16
        let y = vf.maxY - size.height - 14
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
            self?.hideNow(animated: true)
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
