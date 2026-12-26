//
//  AudioController.swift
//
//  Master volume / mute control for the default macOS output device,
//  implemented directly on CoreAudio (AudioObjectGetPropertyData /
//  AudioObjectSetPropertyData) so the app needs no entitlements and works
//  on every supported macOS version.
//

import Foundation
import CoreAudio
import os.log

/// Controls the system output volume (master + per-channel) and mute state.
///
/// All public members are main-thread only, matching how the gesture bridge
/// delivers events.
final class AudioController {

    static let shared = AudioController()

    private let log = Logger(subsystem: "com.controltrackpad.app", category: "AudioController")

    /// Posted after the volume or mute state changes on the default device,
    /// or when the default output device itself changes.
    static let didChangeNotification = Notification.Name("ControlTrackpad.audioDidChange")

    // MARK: - State

    private(set) var volume: Float = 0
    private(set) var isMuted: Bool = false
    /// Volume restored when unmuting on hardware that lacks a mute switch.
    private var volumeBeforeMute: Float?
    private var listenerInstalled = false

    private init() {
        refresh()
        installDeviceListener()
    }

    // MARK: - Device access

    /// The current default output device, or 0 when there is none
    /// (e.g. no headphones/speakers attached).
    private func defaultOutputDevice() -> AudioDeviceID {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        return status == noErr ? deviceID : 0
    }

    private func deviceSupportsOutputVolume(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectHasProperty(deviceID, &address)
    }

    // MARK: - Reading

    /// Re-reads hardware state into `volume` / `isMuted` and posts the change notification.
    @discardableResult
    func refresh() -> Bool {
        let deviceID = defaultOutputDevice()
        guard deviceSupportsOutputVolume(deviceID) else {
            volume = 0
            isMuted = false
            return false
        }

        var master: Float32 = 0
        if readVolume(kAudioObjectPropertyElementMain, from: deviceID, into: &master) {
            volume = Double(master)
        } else {
            // Some (mostly USB) devices have no master element; average the channels.
            let left = readChannelVolume(1, from: deviceID)
            let right = readChannelVolume(2, from: deviceID)
            switch (left, right) {
            case let (l?, r?): volume = (l + r) / 2
            case let (l?, nil): volume = l
            case let (nil, r): volume = r
            default: volume = 0
            }
        }

        var muted: UInt32 = 0
        if readMute(from: deviceID, into: &muted) {
            isMuted = muted != 0
        } else {
            // No hardware mute: emulate from the saved pre-mute volume.
            isMuted = (volume <= 0.0001 && volumeBeforeMute != nil)
        }
        return true
    }

    private func readVolume(_ element: UInt32, from deviceID: AudioDeviceID, into value: inout Float32) -> Bool {
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return false
        }
        guard AudioObjectIsPropertySettable(deviceID, &address) == noErr else { return false }
        return true
    }

    private func readChannelVolume(_ channel: UInt32, from deviceID: AudioDeviceID) -> Double? {
        guard deviceID != 0 else { return nil }
        var value = Float32(0)
        guard readVolume(channel, from: deviceID, into: &value) else { return nil }
        return Double(value)
    }

    private func readMute(from deviceID: AudioDeviceID, into value: inout UInt32) -> Bool {
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr
    }

    // MARK: - Writing

    /// Sets the master output volume. Clamped to 0...1.
    /// When the device has no master element, both channels are set together.
    @discardableResult
    func setVolume(_ newVolume: Double) -> Double {
        let clamped = min(max(newVolume, 0), 1)
        let deviceID = defaultOutputDevice()
        guard deviceID != 0 else { return volume }

        var succeeded = false
        var value = Float32(clamped)

        var masterAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &masterAddress) {
            let status = AudioObjectSetPropertyData(
                deviceID, &masterAddress, 0, nil,
                UInt32(MemoryLayout<Float32>.size), &value
            )
            succeeded = status == noErr
        }

        if !succeeded {
            // Per-channel fallback (element 1 = left, 2 = right).
            var channelAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: 1
            )
            let l = AudioObjectSetPropertyData(
                deviceID, &channelAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &value
            )
            channelAddress.mElement = 2
            let r = AudioObjectSetPropertyData(
                deviceID, &channelAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &value
            )
            succeeded = (l == noErr || r == noErr)
        }

        guard succeeded else {
            log.error("setVolume failed for device \(deviceID)")
            return volume
        }

        volume = clamped
        // If we are (emulating) muted and the user drags volume up, unmute.
        if clamped > 0.0001 { volumeBeforeMute = nil }
        postChange()
        return volume
    }

    /// Moves the volume by `delta` (in 0...1 units) and returns the new value.
    @discardableResult
    func changeVolume(by delta: Double) -> Double {
        setVolume(volume + delta)
    }

    /// Toggles mute. Devices without a hardware mute property are handled by
    /// saving the volume and setting it to 0 for the duration of the mute.
    func toggleMute() {
        setMuted(!isMuted)
    }

    func setMuted(_ muted: Bool) {
        let deviceID = defaultOutputDevice()
        guard deviceID != 0 else { return }

        if muted == isMuted { return }

        var value = UInt32(muted ? 1 : 0)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        if AudioObjectHasProperty(deviceID, &address) {
            let status = AudioObjectSetPropertyData(
                deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value
            )
            if status == noErr {
                isMuted = muted
                postChange()
                return
            }
        }

        // No hardware mute: emulate with volume.
        if muted {
            volumeBeforeMute = volume
            setVolume(0)
            isMuted = true
        } else {
            let restore = volumeBeforeMute ?? 0.5
            volumeBeforeMute = nil
            setVolume(restore)
            isMuted = false
        }
        postChange()
    }

    // MARK: - Device change listener

    private func installDeviceListener() {
        guard !listenerInstalled else { return }
        listenerInstalled = true

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        // Pass `self` as the listener data so the C callback can hop back
        // to this instance; the controller lives for the whole app lifetime.
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address,
            DispatchQueue.main
        ) { [weak self] _, _ in
            guard let self else { return }
            self.volumeBeforeMute = nil
            self.refresh()
            self.postChange()
        }
    }

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
