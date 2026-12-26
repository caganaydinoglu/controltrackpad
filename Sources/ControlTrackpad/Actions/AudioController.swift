import Foundation
import CoreAudio
import AudioToolbox

/// Controls the system output volume and mute through CoreAudio.
///
/// Volume is read and written through the default output device's
/// `kAudioDevicePropertyVolumeScalar` (output scope, `kAudioObjectPropertyElementMain`),
/// the standard master-volume API on macOS 13. Some (mostly professional) devices only
/// expose the scalar per channel; those are averaged for reading and written together.
///
/// All methods must be called on the main thread: the CoreAudio listeners below are
/// registered with the main run loop as dispatch queue target, so callbacks are
/// hopped onto the main queue before touching state.
final class AudioController {

    static let didChangeNotification = Notification.Name("ControlTrackpad.AudioDidChange")

    static let shared = AudioController()

    /// Most recent master volume in 0...1, kept in sync with hardware.
    private(set) var volume: Double = 0

    /// Most recent mute state, kept in sync with hardware.
    private(set) var isMuted = false

    /// True while `isMuted` is emulated by parking the volume at zero
    /// (used on the rare devices without a settable mute control).
    private var emulatedMute = false
    private var volumeBeforeEmulatedMute: Double = 0.5

    private var defaultDevice: AudioDeviceID = kAudioObjectUnknown

    private static let volumeEpsilon = 0.0001
    private static let defaultStep = 0.05

    private var listeningForDeviceChanges = false
    private var muteAddress: AudioObjectPropertyAddress?

    private init() {
        startObservingDeviceChanges()
        refresh()
    }

    // MARK: - Public API

    /// Re-reads the current default output device and caches volume and mute state.
    func refresh() {
        defaultDevice = Self.defaultOutputDevice()
        installDeviceListeners()
        emulatedMute = false
        volume = Self.masterVolume(of: defaultDevice) ?? 0
        isMuted = Self.muteState(of: defaultDevice, volume: volume) ?? false
    }

    /// Applies `delta` (e.g. +/-0.05) to the master volume, clamped to 0...1.
    /// Any volume write cancels an emulated mute. Returns the resulting volume.
    @discardableResult
    func changeVolume(by delta: Double) -> Double {
        let target = min(max(volume + delta, 0), 1)
        setVolume(target)
        return volume
    }

    /// Writes an absolute master volume in 0...1. Passing any non-zero value also
    /// cancels an active (real or emulated) mute, matching user expectations:
    /// dragging the volume up while muted should unmute.
    func setVolume(_ newValue: Double) {
        let target = min(max(newValue, 0), 1)
        guard defaultDevice != kAudioObjectUnknown else { return }

        if emulatedMute && target > 0 {
            emulatedMute = false
            isMuted = false
        }

        guard Self.setMasterVolume(target, on: defaultDevice) else { return }

        volume = target
        if isMuted, target > Self.volumeEpsilon,
           Self.setMute(false, on: defaultDevice) {
            isMuted = false
        }
        notifyChange()
    }

    func toggleMute() {
        setMuted(!isMuted)
    }

    func setMuted(_ muted: Bool) {
        guard defaultDevice != kAudioObjectUnknown else { return }

        if emulatedMute {
            // Leave an existing emulated mute regardless of the requested state,
            // then re-emulate below if still muting.
            emulatedMute = false
            if muted != isMuted {
                volume = volumeBeforeEmulatedMute
                Self.setMasterVolume(volume, on: defaultDevice)
            }
        }

        if muted == isMuted { return }

        if Self.setMute(muted, on: defaultDevice) {
            isMuted = muted
        } else {
            // Device has no (settable) mute control: emulate it with the volume.
            if muted {
                volumeBeforeEmulatedMute = max(volume, 0.001)
                guard Self.setMasterVolume(0, on: defaultDevice) else { return }
                volume = 0
                emulatedMute = true
                isMuted = true
            } else {
                return
            }
        }
        notifyChange()
    }

    // MARK: - Notifications

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    // MARK: - CoreAudio

    private static func defaultOutputDevice() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr ? device : kAudioObjectUnknown
    }

    /// Master (or channel-averaged) volume of a device in 0...1, nil when unsupported.
    private static func masterVolume(of device: AudioDeviceID) -> Double? {
        if device == kAudioObjectUnknown { return nil }
        if let master = readVolume(device, element: kAudioObjectPropertyElementMain) {
            return master
        }
        // Some devices expose the scalar per channel instead of at the main element.
        var channels: [Double] = []
        for channel in [1, 2] {
            if let value = readVolume(device, element: UInt32(channel)) {
                channels.append(value)
            }
        }
        guard !channels.isEmpty else { return nil }
        return channels.reduce(0, +) / Double(channels.count)
    }

    private static func readVolume(_ device: AudioDeviceID, element: AudioObjectPropertyElement) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return Double(value)
    }

    /// Writes the master volume; on devices that reject the main element, writes
    /// channels 1 and 2 with the same value.
    @discardableResult
    private static func setMasterVolume(_ value: Double, on device: AudioDeviceID) -> Bool {
        guard device != kAudioObjectUnknown else { return false }
        let clamped = Float32(min(max(value, 0), 1))
        if writeVolume(clamped, device, element: kAudioObjectPropertyElementMain) {
            return true
        }
        let left = writeVolume(clamped, device, element: 1)
        let right = writeVolume(clamped, device, element: 2)
        return left || right
    }

    private static func writeVolume(
        _ value: Float32,
        _ device: AudioDeviceID,
        element: AudioObjectPropertyElement
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        guard isPropertySettable(device, &address) else { return false }
        let size = UInt32(MemoryLayout<Float32>.size)
        var v = value
        return AudioObjectSetPropertyData(
            device, &address, 0, nil, size, &v) == noErr
    }

    /// Mute state, read from the main element or, failing that, from channel 1.
    private static func muteState(of device: AudioDeviceID, volume: Double) -> Bool? {
        guard device != kAudioObjectUnknown else { return nil }
        if let muted = readMute(device, element: kAudioObjectPropertyElementMain) {
            return muted
        }
        if let muted = readMute(device, element: 1) {
            return muted
        }
        // No mute control at all: treat zero volume as muted.
        return volume <= volumeEpsilon
    }

    private static func readMute(_ device: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        guard hasProperty(device, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return value != 0
    }

    @discardableResult
    private static func setMute(_ muted: Bool, on device: AudioDeviceID) -> Bool {
        guard device != kAudioObjectUnknown else { return false }
        let flag: UInt32 = muted ? 1 : 0
        if writeMute(flag, device, element: kAudioObjectPropertyElementMain) {
            return true
        }
        // Fall back to per-channel mute (some devices only implement this per channel).
        let left = writeMute(flag, device, element: 1)
        let right = writeMute(flag, device, element: 2)
        return left || right
    }

    private static func writeMute(
        _ value: UInt32,
        _ device: AudioDeviceID,
        element: AudioObjectPropertyElement
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        guard isPropertySettable(device, &address) else { return false }
        let size = UInt32(MemoryLayout<UInt32>.size)
        var v = value
        return AudioObjectSetPropertyData(
            device, &address, 0, nil, size, &v) == noErr
    }

    private static func hasProperty(
        _ device: AudioDeviceID,
        _ address: inout AudioObjectPropertyAddress
    ) -> Bool {
        AudioObjectHasProperty(device, &address)
    }

    private static func isPropertySettable(
        _ device: AudioDeviceID,
        _ address: inout AudioObjectPropertyAddress
    ) -> Bool {
        var settable = DarwinBoolean(false)
        let status = AudioObjectIsPropertySettable(
            device, &address, &settable)
        return status == noErr && settable.boolValue
    }

    // MARK: - Device / mute observers

    private static let deviceChangeBlock: AudioObjectPropertyListenerBlock = { _, _ in
        DispatchQueue.main.async { AudioController.shared.deviceDidChange() }
    }

    private static let muteChangeBlock: AudioObjectPropertyListenerBlock = { _, _ in
        DispatchQueue.main.async { AudioController.shared.deviceMuteDidChange() }
    }

    private func startObservingDeviceChanges() {
        guard !listeningForDeviceChanges else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            Self.deviceChangeBlock
        )
        listeningForDeviceChanges = (status == noErr)
    }

    private func deviceDidChange() {
        defaultDevice = Self.defaultOutputDevice()
        installDeviceListeners()
        emulatedMute = false
        volume = Self.masterVolume(of: defaultDevice) ?? volume
        isMuted = Self.muteState(of: defaultDevice, volume: volume) ?? false
        notifyChange()
    }

    /// Keeps a listener on the current device's mute control so hardware keys and
    /// System Settings changes are reflected in `isMuted`.
    private func installDeviceListeners() {
        removeDeviceListener()
        guard defaultDevice != kAudioObjectUnknown else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectAddPropertyListenerBlock(
            defaultDevice, &address, DispatchQueue.main, Self.muteChangeBlock) == noErr
        else { return }
        muteAddress = address
    }

    private func removeDeviceListener() {
        guard var address = muteAddress else { return }
        AudioObjectRemovePropertyListenerBlock(
            defaultDevice, &address, DispatchQueue.main, Self.muteChangeBlock)
        muteAddress = nil
    }

    private func deviceMuteDidChange() {
        guard defaultDevice != kAudioObjectUnknown, !emulatedMute else { return }
        let muted = Self.muteState(of: defaultDevice, volume: volume) ?? isMuted
        let volumeNow = Self.masterVolume(of: defaultDevice) ?? volume
        let changed = muted != isMuted || abs(volumeNow - volume) > Self.volumeEpsilon
        isMuted = muted
        volume = volumeNow
        if changed { notifyChange() }
    }
}
