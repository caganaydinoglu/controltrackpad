import AppKit
import SwiftUI

/// NSApplication bootstrap without SwiftUI's App scene graph: the app lives in
/// the menu bar and owns its windows directly, which is more reliable for
/// event-tap driven utilities.
enum AppBootstrap {
    static func bootstrap() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let main = MainController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let permissions = PermissionManager.shared
        permissions.refresh()
        if !permissions.accessibilityGranted {
            permissions.requestAccessibility()
        }
        permissions.pollForChanges()
        main.start()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        main.stopAll()
    }

    // Reopening (e.g. launching a second instance) shows settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindow.shared.show()
        return true
    }
}
