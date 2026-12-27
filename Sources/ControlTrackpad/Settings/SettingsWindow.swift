import AppKit
import SwiftUI

/// Shared selection so the window can open directly on a given tab.
final class SettingsSelection: ObservableObject {
    @Published var tab: SettingsTab = .general
}

/// AppKit-hosted settings window (the app runs as a menu-bar accessory,
/// so there is no SwiftUI `Settings` scene).
final class SettingsWindow {
    static let shared = SettingsWindow()

    let selection = SettingsSelection()
    private var window: NSWindow?

    /// Show the window, optionally switching to `tab` first.
    func show(tab: SettingsTab? = nil) {
        if let tab {
            selection.tab = tab
        }
        if window == nil {
            let root = SettingsRootView().environmentObject(selection)
            let hosting = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: hosting)
            window.title = L10n.t("ControlTrackpad Settings", "ControlTrackpad Ayarları")
            window.styleMask = [.titled, .closable, .miniaturizable]
            // Fixed-size window: the SwiftUI content already sizes it.
            window.contentMinSize = NSSize(width: 720, height: 520)
            window.contentMaxSize = NSSize(width: 720, height: 520)
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 720, height: 520))
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
