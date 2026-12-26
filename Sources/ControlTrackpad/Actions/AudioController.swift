import Foundation
import CoreAudio
import os.log

/// Reads and changes the system output volume and mute state through CoreAudio.
///
/// Talks to the *default output device*, so it follows headphones, AirPods and
/// external DACs automatically. Listeners on the device keep the cached state
/// fresh when volume changes from hardware keys, Control Center or a device
/// switch, and every change posts `AudioController.didChangeNotification` so
/// the HUD and the gesture pipeline can mirror it.
///
/// All members are main-thread only (the gesture pipeline runs there and the
/// CoreAudio listener blocks are installed on the main queue).
final class AudioController {

    static let shared = AudioController()

    /// Posted whenever volume or mute state may have changed. `object` is nil.
    static let didChangeNotification = Notification.Name("AudioController.didChange")

    private let log = Logger(subsystem: "com.controltrackpad.app", category: "audio")

    // MARK: - Cached state

    /// Master output volume, 0...1.
    private(set) var volume: Float = 0
    private(set) var isMuted: Bool = false
    private(set) var outputDeviceID: AudioDeviceID = kAudioObjectUnknown
    /// Whether the current device exposes a settable volume at all (some DACs
    /// report a fixed value and ignore writes).
    private(set) var isVolumeControlSupported: Bool = false

    /// Volume saved before an *emulated* mute (devices without a hardware mute
    /// property are muted by zeroing the volume). nil when not emulating.
    private var volumeBeforeEmulatedMute: Float?

    private var listeningDeviceID: AudioDeviceID = kAudioObjectUnknown

    private init() {
        refresh()
        installSystemListener()
    }

    // MARK: - Public API

    /// Re-reads the default device, volume and mute state.
    func refresh() {
        outputDeviceID = Self.defaultOutputDevice()
        guard outputDeviceID != kAudioObjectUnknown else {
            volume = 0
            isMuted = false
            isVolumeControlSupported = false
            return
        }
        if let v = Self.readVolume(of: outputDeviceID) {
            volume = v
            if volumeBeforeEmulatedMute != nil, v > 0 {
                volumeBeforeEmulatedMute = nil // user moved the slider: mute overruled
            }
        }
        if Self.hasMute(of: outputDeviceID) {
            isMuted = Self.readMute(of: outputDeviceID) ?? false
        } else {
            isMuted = volumeBeforeEmulatedMute != nil
        }
        isVolumeControlSupported = Self.isVolumeSettable(of: outputDeviceID)
        attachDeviceListenerIfNeeded()
    }

    /// Nudge the master volume by `delta` (e.g. ±0.02 per gesture tick) and
    /// return the new clamped value.
    @discardableResult
    func changeVolume(by delta: Float) -> Float {
        setVolume(volume + delta)
        return volume
    }

    /// Set master volume to `value` (clamped to 0...1) on both the master
    /// scalar and the output-scope scalar, which keeps Control Center and menu
    /// bar sliders in sync.
    func setVolume(_ value: Float) {
        let clamped = min(max(value, 0), 1)
        guard outputDeviceID != kAudioObjectUnknown else { return }

        var newValue = clamped
        let size = UInt32(MemoryLayout<Float>.size)
        var wrote = false

        var master = Self.address(kAudioHardwarePropertyDeviceMasterVolumeScalar,
                                  scope: kAudioObjectPropertyScopeGlobal)
        if AudioObjectSetPropertyData(outputDeviceID, &master, 0, nil, size, &newValue) == noErr {
            wrote = true
        }
        var output = Self.address(kAudioHardwarePropertyDeviceVolumeScalar,
                                  scope: kAudioDevicePropertyScopeOutput)
        if AudioObjectSetPropertyData(outputDeviceID, &output, 0, nil, size, &newValue) == noErr {
            wrote = true
        }

        guard wrote else {
            log.error("setVolume(\(clamped)) failed on device \(self.outputDeviceID)")
            return
        }

        // Real volume motion cancels an emulated mute (mirrors hardware keys).
        if clamped > 0 { volumeBeforeEmulatedMute = nil }
        volume = clamped
        postChange()
    }

    func toggleMute() {
        setMuted(!isMuted)
    }

    /// Mute or unmute. Uses the device's hardware mute property when present;
    /// otherwise emulates it by saving the volume and setting it to zero.
    func setMuted(_ muted: Bool) {
        guard outputDeviceID != kAudioObjectUnknown else { return }

        if Self.hasMute(of: outputDeviceID) {
            var value: UInt32 = muted ? 1 : 0
            var addr = Self.address(kAudioDevicePropertyMute,
                                    scope: kAudioDevicePropertyScopeOutput)
            let err = AudioObjectSetPropertyData(outputDeviceID, &addr, 0, nil,
                                                 UInt32(MemoryLayout<UInt32>.size), &value)
            guard err == noErr else {
                log.error("setMuted(\(muted)) failed: \(err)")
                return
            }
            volumeBeforeEmulatedMute = nil
            isMuted = muted
            postChange()
            return
        }

        // Emulated path.
        if muted {
            guard volumeBeforeEmulatedMute == nil else { return }
            volumeBeforeEmulatedMute = volume
            if volume > 0 { setVolume(0) }
            isMuted = true
            postChange()
        } else {
            let restore = volumeBeforeEmulatedMute ?? 0.5
            volumeBeforeEmulatedMute = nil
            setVolume(restore)
            isMuted = false
            postChange()
        }
    }

    // MARK: - Change notifications

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    /// Fires when the default output device changes (headphones plugged in,
    /// Bluetooth switch…). Installed on the main queue.
    private lazy var systemChangeBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        guard let self else { return }
        let newID = Self.defaultOutputDevice()
        if newID != self.outputDeviceID {
            self.log.info("default output device changed → \(newID)")
        }
        self.refresh()
        self.postChange()
    }

    private func installSystemListener() {
        var addr = Self.address(kAudioHardwarePropertyDefaultOutputDevice,
                                scope: kAudioObjectPropertyScopeGlobal)
        let err = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, systemChangeBlock)
        if err != noErr {
            log.error("could not install device-change listener: \(err)")
        }
    }

    /// Listens for mute toggles on the current device so hardware-key mutes
    /// reach us even when the volume value itself does not move.
    private func attachDeviceListenerIfNeeded() {
        guard outputDeviceID != kAudioObjectUnknown, listeningDeviceID != outputDeviceID else { return }

        if listeningDeviceID != kAudioObjectUnknown {
            var old = Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
            AudioObjectRemovePropertyListenerBlock(listeningDeviceID, &old, DispatchQueue.main,
                                                   deviceMuteBlock)
        }
        var addr = Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        AudioObjectAddPropertyListenerBlock(outputDeviceID, &addr, DispatchQueue.main, deviceMuteBlock)
        listeningDeviceID = outputDeviceID
    }

    private lazy var deviceMuteBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        guard let self else { return }
        self.isMuted = Self.hasMute(of: self.outputDeviceID)
            ? (Self.readMute(of: self.outputDeviceID) ?? self.isMuted)
            : self.volumeBeforeEmulatedMute != nil
        self.postChange()
    }

    // MARK: - CoreAudio helpers

    private static func address(_ selector: AudioPropertySelector,
                                scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func defaultOutputDevice() -> AudioDeviceID {
        var deviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice,
                           scope: kAudioObjectPropertyScopeGlobal)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &addr, 0, nil, &size, &deviceID) == noErr else {
            return kAudioObjectUnknown
        }
        return deviceID
    }

    private static func readVolume(of device: AudioDeviceID) -> Float? {
        var value: Float = 0
        var size = UInt32(MemoryLayout<Float>.size)

        var master = address(kAudioHardwarePropertyDeviceMasterVolumeScalar,
                             scope: kAudioObjectPropertyScopeGlobal)
        if AudioObjectGetPropertyData(device, &master, 0, nil, &size, &value) == noErr {
            return min(max(value, 0), 1)
        }
        var output = address(kAudioHardwarePropertyDeviceVolumeScalar,
                             scope: kAudioDevicePropertyScopeOutput)
        if AudioObjectGetPropertyData(device, &output, 0, nil, &size, &value) == noErr {
            return min(max(value, 0), 1)
        }
        return nil
    }

    private static func readMute(of device: AudioDeviceID) -> Bool? {
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &muted) == noErr else {
            return nil
        }
        return muted != 0
    }

    private static func isSettable(_ addr: inout AudioObjectPropertyAddress, on device: AudioDeviceID) -> Bool {
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var writable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &addr, &writable) == noErr && writable.boolValue
    }

    private static func isVolumeSettable(of device: AudioDeviceID) -> Bool {
        var master = address(kAudioHardwarePropertyDeviceMasterVolumeScalar,
                             scope: kAudioObjectPropertyScopeGlobal)
        if isSettable(&master, on: device) { return true }
        var output = address(kAudioHardwarePropertyDeviceVolumeScalar,
                             scope: kAudioDevicePropertyScopeOutput)
        return isSettable(&output, on: device)
    }

    private static func hasMute(of device: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        return isSettable(&addr, on: device)
    }
}
