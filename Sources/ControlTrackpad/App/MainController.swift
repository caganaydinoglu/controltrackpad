import AppKit

/// Decides whether the event tap should swallow mouse events.
///
/// The tap callback is a C function, so it reaches app state through this
/// global entry point. Cursor suppression is only correct while Control is
/// held *and* the trackpad actually has fingers on it — an external mouse
/// must keep working at all times.
func shouldSuppressMouseEvents() -> Bool {
    ControlPadController.trackpadFingerActive
}

/// Owns the running pieces (event tap, trackpad reader, status item) and
/// wires the trigger key to the gesture engine.
final class MainController: NSObject, NSMenuDelegate {
    private let tap = EventTapController()
    private let reader = MTReader.shared
    private var statusItem: NSStatusItem?
    private var probeTimer: Timer?
    private var launchTimer: Timer?
    private var appliedTriggerKey: CGKeyCode?
    private var appliedEnabled = true

    override init() {
        super.init()
        // Instantiating the gesture engine wires MTReader.onTouches to it.
        _ = ControlPadController.shared

        tap.onTriggerDown = {
            ControlPadController.shared.controlDown()
        }
        tap.onTriggerUp = {
            ControlPadController.shared.controlUp()
        }

        FailSafe.install {
            ControlPadController.trackpadFingerActive = false
            EventTapController.shutdownAll()
        }
        FailSafe.register {
            MTReader.shared.stop()
        }

        installStatusItem()
    }

    // MARK: - Lifecycle

    func start() {
        let settings = AppSettings.shared
        appliedEnabled = settings.featureEnabled
        applyTriggerKey(settings)

        if appliedEnabled, !tap.start() {
            pollTapUntilGranted()
        }
        startReader()
        startProbeTimer()

        // Re-apply settings shortly after launch so the 15-minute cached
        // device scan does not permanently hide the trackpad when input
        // monitoring was still pending at first launch.
        launchTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            self?.reader.stop()
            self?.startReader()
        }
    }

    func stopAll() {
        probeTimer?.invalidate()
        launchTimer?.invalidate()
        tap.stop()
        reader.stop()
        ControlPadController.shared.controlUp()
        HUD.shared.hide()
    }

    // MARK: - Wiring

    private func applyTriggerKey(_ settings: AppSettings) {
        switch settings.triggerKey {
        case .anyControl:
            appliedTriggerKey = nil
            tap.setTrigger(keyCode: nil)
        case .leftControl:
            appliedTriggerKey = 59
            tap.setTrigger(keyCode: 59)
        case .rightControl:
            appliedTriggerKey = 60
            tap.setTrigger(keyCode: 60)
        }
    }

    private func startReader() {
        guard appliedEnabled else { return }
        if !reader.start() {
            // Permission still pending — keep poking the driver so the OS
            // Input Monitoring prompt comes up.
            TrackpadProbe.shared.startProbing()
        }
    }

    /// Retry tap creation until Accessibility is granted.
    private func pollTapUntilGranted() {
        probeTimer?.invalidate()
        var remaining = 400 // ~20 minutes
        let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            remaining -= 1
            if self.tap.start() || remaining <= 0 {
                timer.invalidate()
                self.startProbeTimer()
            }
        }
        probeTimer = timer
    }

    /// Low-frequency sync: picks up settings changes made in the window
    /// (trigger key, master switch) without a change-notification plumbing.
    private func startProbeTimer() {
        probeTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.syncSettings()
        }
        probeTimer = timer
    }

    private func syncSettings() {
        let settings = AppSettings.shared

        if settings.featureEnabled != appliedEnabled {
            appliedEnabled = settings.featureEnabled
            if appliedEnabled {
                if !tap.start() { pollTapUntilGranted() }
                startReader()
            } else {
                tap.stop()
                reader.stop()
                ControlPadController.shared.controlUp()
                HUD.shared.hide()
            }
            return
        }

        guard appliedEnabled else { return }

        let wantKey: CGKeyCode? = {
            switch settings.triggerKey {
            case .anyControl: return nil
            case .leftControl: return 59
            case .rightControl: return 60
            }
        }()
        if wantKey != appliedTriggerKey {
            applyTriggerKey(settings)
        }

        // Keep probing the trackpad while permissions are missing.
        reader.start()
    }

    // MARK: - Status item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.split.3x3", accessibilityDescription: "ControlTrackpad")
        item.button?.toolTip = "ControlTrackpad — hold Control, use the trackpad"

        let menu = NSMenu()
        menu.delegate = self

        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(.separator())

        let enabledItem = NSMenuItem(title: "Enable Trackpad Control", action: #selector(toggleEnabled(_:)), keyEquivalent: "")
        enabledItem.state = AppSettings.shared.featureEnabled ? .on : .off
        menu.addItem(enabledItem)

        let guideItem = NSMenuItem(title: "Show Guide Overlay", action: #selector(toggleGuide(_:)), keyEquivalent: "")
        guideItem.state = AppSettings.shared.showGuideOverlay ? .on : .off
        menu.addItem(guideItem)

        menu.addItem(withTitle: "Zone Guide…", action: #selector(toggleGuidePanel), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "GitHub Page", action: #selector(openGitHub), keyEquivalent: "")
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit ControlTrackpad", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        for mi in menu.items where mi.action != nil {
            mi.target = mi.action == #selector(NSApplication.terminate(_:)) ? NSApp : self
        }

        item.menu = menu
        statusItem = item
    }

    @objc private func openSettings() {
        SettingsWindow.shared.show()
    }

    @objc private func toggleEnabled(_ sender: NSMenuItem) {
        let settings = AppSettings.shared
        settings.featureEnabled.toggle()
        syncSettings()
        sender.state = settings.featureEnabled ? .on : .off
    }

    @objc private func toggleGuide(_ sender: NSMenuItem) {
        let settings = AppSettings.shared
        settings.showGuideOverlay.toggle()
        if !settings.showGuideOverlay { GuideOverlay.shared.hide() }
        sender.state = settings.showGuideOverlay ? .on : .off
    }

    @objc private func toggleGuidePanel() {
        GuideOverlay.shared.toggleGuide()
    }

    @objc private func openGitHub() {
        if let url = URL(string: "https://github.com/caganaydinoglu/controltrackpad") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        let settings = AppSettings.shared
        for item in menu.items {
            switch item.action {
            case #selector(toggleEnabled(_:)):
                item.state = settings.featureEnabled ? .on : .off
            case #selector(toggleGuide(_:)):
                item.state = settings.showGuideOverlay ? .on : .off
            default:
                break
            }
        }
    }
}
