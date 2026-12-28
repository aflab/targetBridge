import AppKit
import CoreAudio
import Foundation

/// Mutes this Mac's default output device while at least one session relays
/// audio to a receiver, then restores it.
///
/// ScreenCaptureKit captures system audio before the output device's volume
/// and mute are applied, so the receiver keeps playing while this Mac is
/// silent, and the receiver's own volume keys control the level.
///
/// Only a mute this class applied is undone: if the output was already muted,
/// it is left alone. The muted device is remembered in UserDefaults, so a
/// crash or forced quit while muted is repaired on the next launch.
@MainActor
final class TBLocalAudioMute {
    static let shared = TBLocalAudioMute()

    static let enabledDefaultsKey = "fd.tbdisplaysender.muteLocalAudioWhileRelaying"
    private static let pendingRestoreDefaultsKey = "fd.tbdisplaysender.localAudioMutePendingRestoreUID"

    /// Whether the user wants this Mac muted while audio is relayed (default on).
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledDefaultsKey) as? Bool ?? true
    }

    private var relayingSessions = Set<UUID>()
    private var mutedDevice: AudioObjectID?

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                TBLocalAudioMute.shared.restore()
            }
        }
    }

    /// Undo a mute left behind by a previous run that ended while muted.
    func restoreAfterUnexpectedExit() {
        guard let uid = UserDefaults.standard.string(forKey: Self.pendingRestoreDefaultsKey) else { return }
        UserDefaults.standard.removeObject(forKey: Self.pendingRestoreDefaultsKey)
        guard mutedDevice == nil, let device = Self.device(forUID: uid) else { return }
        if Self.setMute(false, on: device) {
            NSLog("[TBLocalAudioMute] restored output mute left by a previous run")
        }
    }

    /// Report whether a session currently relays audio to its receiver.
    func setRelaying(_ relaying: Bool, session: UUID) {
        if relaying {
            relayingSessions.insert(session)
        } else {
            relayingSessions.remove(session)
        }
        apply()
    }

    /// Re-evaluate after the user changed the setting.
    func settingChanged() {
        apply()
    }

    private func apply() {
        let wantsMute = Self.isEnabled && !relayingSessions.isEmpty
        if wantsMute, mutedDevice == nil {
            mute()
        } else if !wantsMute, mutedDevice != nil {
            restore()
        }
    }

    private func mute() {
        guard let device = Self.defaultOutputDevice() else { return }
        guard let alreadyMuted = Self.isMuted(device) else {
            NSLog("[TBLocalAudioMute] output device has no mute control; leaving it unchanged")
            return
        }
        // Already muted by the user: nothing to do and nothing to undo later.
        guard !alreadyMuted else { return }
        guard Self.setMute(true, on: device) else {
            NSLog("[TBLocalAudioMute] could not mute the output device")
            return
        }
        mutedDevice = device
        if let uid = Self.uid(of: device) {
            UserDefaults.standard.set(uid, forKey: Self.pendingRestoreDefaultsKey)
        }
    }

    private func restore() {
        guard let device = mutedDevice else { return }
        mutedDevice = nil
        UserDefaults.standard.removeObject(forKey: Self.pendingRestoreDefaultsKey)
        _ = Self.setMute(false, on: device)
    }

    // MARK: - Core Audio

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutputDevice() -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func isMuted(_ device: AudioObjectID) -> Bool? {
        var addr = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        var settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(device, &addr, &settable) == noErr, settable.boolValue else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    @discardableResult
    private static func setMute(_ muted: Bool, on device: AudioObjectID) -> Bool {
        var addr = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(device, &addr, 0, nil, size, &value) == noErr
    }

    private static func uid(of device: AudioObjectID) -> String? {
        var addr = address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &uid) == noErr,
              let value = uid?.takeRetainedValue() else { return nil }
        return value as String
    }

    private static func device(forUID uid: String) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &addr,
                UInt32(MemoryLayout<CFString>.size), uidPointer,
                &size, &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }
}
