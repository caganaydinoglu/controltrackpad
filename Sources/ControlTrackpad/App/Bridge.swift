import AppKit

/// Manual application bootstrap (replaces the SwiftUI `@main` App struct).
/// Creates NSApplication, installs the delegate and runs the runloop.
enum AppBootstrap {
    static func bootstrap() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        // NSApplication.delegate is unowned — keep a strong reference.
        retain = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)

        MainController.shared.bootstrap()

        app.run()
    }

    private static var retain: AppDelegate?
}
