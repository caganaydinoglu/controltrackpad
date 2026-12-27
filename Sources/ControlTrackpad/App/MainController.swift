import AppKit
import Combine
import CoreGraphics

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
///
/// Battery model: nothing runs periodically while idle.
///  - the event tap only listens for modifier changes (mouse traffic is
///    tapped only while Control is held);
///  - the trackpad reader starts on Control down and stops on Control up;
///  - settings changes arrive through Combine instead of a polling timer;
///  - the only timers are one-shot retries while Accessibility is missing.
final class MainController: NSObject, NSMenuDelegate {
    private let tap = EventTapController()
    private let reader = MTReader.shared
    private var statusItem: NSStatusItem?
    private var tapRetryTimer: Timer?
    private var wakeObservers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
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
            // Reset the gesture engine first so tearing down the tap cannot
            // end a session as a normal Control release and fire an action.
            ControlPadController.shared.hardReset()
            ControlPadController.trackpadFingerActive = false
            EventTapController.shutdownAll()
        }
        FailSafe.register {
            MTReader.shared.stop()
        }

        // FailSafe stops the event tap and the trackpad reader when the Mac
        // goes to sleep. Re-arm both immediately when it wakes up so Control
        // Mode works again without toggling the feature.
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            let observer = workspaceCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                self?.handleWake()
            }
            wakeObservers.append(observer)
        }

        // React to Settings changes without any periodic polling.
        AppSettings.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // objectWillChange fires before the new value is stored.
                DispatchQueue.main.async { self?.syncSettings() }
            }
            .store(in: &cancellables)

        PermissionManager.shared.onChange = { [weak self] in
            self?.permissionsChanged()
        }

        installStatusItem()
    }

    // MARK: - Lifecycle

    func start() {
        let settings = AppSettings.shared
        appliedEnabled = settings.featureEnabled
        applyTriggerKey(settings)

        if appliedEnabled {
            ensureTapRunning()
            ensureTrackpadAvailable()
        }
    }

    func stopAll() {
        tapRetryTimer?.invalidate()
        tapRetryTimer = nil
        cancellables.removeAll()
        let center = NSWorkspace.shared.notificationCenter
        for observer in wakeObservers { center.removeObserver(observer) }
        wakeObservers.removeAll()
        PermissionManager.shared.onChange = nil
        ControlPadController.shared.hardReset()
        tap.stop()
        reader.stop()
        HUD.shared.hide()
        GuideOverlay.shared.hide()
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

    /// Installs the key tap; retries only while Accessibility is missing.
    private func ensureTapRunning() {
        if tap.start() {
            stopTapRetry()
        } else {
            startTapRetry()
        }
    }

    /// Retry tap creation every 3 seconds for up to ~15 minutes after an
    /// Accessibility failure. Stops as soon as the tap is installed.
    private func startTapRetry() {
        guard tapRetryTimer == nil else { return }
        var remaining = 300
        let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            remaining -= 1
            if self.tap.start() || remaining <= 0 {
                timer.invalidate()
                self.tapRetryTimer = nil
            }
        }
        timer.tolerance = 0.75
        tapRetryTimer = timer
    }

    private func stopTapRetry() {
        tapRetryTimer?.invalidate()
        tapRetryTimer = nil
    }

    /// Trackpad access is on-demand (Control down), so idle cost is zero.
    /// Here we only make sure the device is visible and nudge the Input
    /// Monitoring prompt when it is not.
    private func ensureTrackpadAvailable() {
        guard appliedEnabled else { return }
        if reader.refreshAvailability() { return }
        let probeStatus = TrackpadProbe.shared.status
        if probeStatus == .unknown || probeStatus == .blockedNoPermission {
            TrackpadProbe.shared.startProbing()
        }
    }

    private func permissionsChanged() {
        guard appliedEnabled else { return }
        let permissions = PermissionManager.shared
        if permissions.accessibilityGranted, !tap.isRunning {
            ensureTapRunning()
        }
        if permissions.inputMonitoringGranted {
            reader.refreshAvailability()
        }
    }

    /// Re-arm after a wake from sleep: reset any stale gesture state, make
    /// sure the event tap is alive and re-check trackpad availability.
    private func handleWake() {
        ControlPadController.shared.hardReset()
        guard appliedEnabled else { return }
        ensureTapRunning()
        ensureTrackpadAvailable()
    }

    private func syncSettings() {
        let settings = AppSettings.shared

        if settings.featureEnabled != appliedEnabled {
            appliedEnabled = settings.featureEnabled
            if appliedEnabled {
                applyTriggerKey(settings)
                ensureTapRunning()
                ensureTrackpadAvailable()
            } else {
                ControlPadController.shared.hardReset()
                tap.stop()
                stopTapRetry()
                reader.stop()
                HUD.shared.hide()
                GuideOverlay.shared.hide()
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
        if !tap.isRunning {
            ensureTapRunning()
        }
    }

    // MARK: - Status item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.split.3x3", accessibilityDescription: "ControlTrackpad")
        item.button?.toolTip = L10n.t("ControlTrackpad — hold Control, use the trackpad", "ControlTrackpad — Control'ü basılı tutun, trackpad'i kullanın")

        let menu = NSMenu()
        menu.delegate = self

        menu.addItem(withTitle: L10n.t("Settings…", "Ayarlar…"), action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(.separator())

        let enabledItem = NSMenuItem(title: L10n.t("Enable Trackpad Control", "Trackpad Denetimini Etkinleştir"), action: #selector(toggleEnabled(_:)), keyEquivalent: "")
        enabledItem.state = AppSettings.shared.featureEnabled ? .on : .off
        menu.addItem(enabledItem)

        let guideItem = NSMenuItem(title: L10n.t("Show Guide Overlay", "Rehber Katmanını Göster"), action: #selector(toggleGuide(_:)), keyEquivalent: "")
        guideItem.state = AppSettings.shared.showGuideOverlay ? .on : .off
        menu.addItem(guideItem)

        menu.addItem(withTitle: L10n.t("Zone Guide…", "Bölge Rehberi…"), action: #selector(toggleGuidePanel), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.t("GitHub Page", "GitHub Sayfası"), action: #selector(openGitHub), keyEquivalent: "")
        menu.addItem(.separator())

        let quit = NSMenuItem(title: L10n.t("Quit ControlTrackpad", "ControlTrackpad'den Çık"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
            case #selector(openSettings):
                item.title = L10n.t("Settings…", "Ayarlar…")
            case #selector(toggleEnabled(_:)):
                item.title = L10n.t("Enable Trackpad Control", "Trackpad Denetimini Etkinleştir")
                item.state = settings.featureEnabled ? .on : .off
            case #selector(toggleGuide(_:)):
                item.title = L10n.t("Show Guide Overlay", "Rehber Katmanını Göster")
                item.state = settings.showGuideOverlay ? .on : .off
            case #selector(toggleGuidePanel):
                item.title = L10n.t("Zone Guide…", "Bölge Rehberi…")
            case #selector(openGitHub):
                item.title = L10n.t("GitHub Page", "GitHub Sayfası")
            case #selector(NSApplication.terminate(_:)):
                item.title = L10n.t("Quit ControlTrackpad", "ControlTrackpad'den Çık")
            default:
                break
            }
        }
    }
}
