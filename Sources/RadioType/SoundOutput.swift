// Lowers or mutes the Mac's sound output during a dictation, so music from the speakers is not transcribed, and puts
// it back afterwards. Only the default output device is touched, through its own mute switch and volume, the same
// controls as the menu bar's sound slider. No permission is needed for this.

import AudioToolbox
import CoreAudio
import Foundation

/// A change the app made to an output device, enough to undo it later, also after a relaunch.
struct SoundChange: Equatable {
    /// The device's UID. The numeric device ID can differ after a relaunch or a reconnection; the UID does not.
    let device: String
    let kind: Kind

    enum Kind: Equatable {
        case muted
        case lowered(from: Float32, to: Float32)   // volume, 0...1 as on the sound slider
    }
}

/// The change to make on a device at the start of a dictation.
enum SoundAction: Equatable {
    case mute
    case setVolume(Float32)
}

/// The undo to apply at the end of a dictation.
enum SoundUndo: Equatable {
    case unmute
    case setVolume(Float32)
}

/// "Lower Volume" plays at a fifth of the current volume: quiet enough that music is rarely transcribed, loud enough
/// to keep hearing it. Relative, so a quiet setting never gets louder.
func loweredVolume(_ volume: Float32) -> Float32 { volume * 0.2 }

/// What to change at the start of a dictation. `muted` and `volume` are the device's current mute state and volume,
/// nil where the device has no such control that can be set. nil: nothing to do, also when it is muted already.
/// A device without the control that was asked for gets the other one: a mute in place of a lower volume, a volume of
/// zero in place of a mute.
func soundAction(_ choice: DictationSound, muted: Bool?, volume: Float32?) -> SoundAction? {
    guard choice != .unchanged, muted != true else { return nil }
    switch choice {
    case .unchanged:
        return nil
    case .lower:
        if let volume { return volume > 0 ? .setVolume(loweredVolume(volume)) : nil }
        return muted == false ? .mute : nil
    case .mute:
        if muted == false { return .mute }
        if let volume, volume > 0 { return .setVolume(0) }
        return nil
    }
}

/// Changes of the volume within this distance count as the app's own: a device can round the volume it is given.
/// One press of a volume key moves it by 1/16, which is well outside.
let volumeTolerance: Float32 = 0.02

/// What to undo, given the device's state now. nil: nothing, because the user unmuted or moved the volume during the
/// dictation, and their choice stays.
func soundUndo(_ kind: SoundChange.Kind, muted: Bool?, volume: Float32?) -> SoundUndo? {
    switch kind {
    case .muted:
        return muted == true ? .unmute : nil
    case let .lowered(from, to):
        guard let volume, abs(volume - to) <= volumeTolerance else { return nil }
        return .setVolume(from)
    }
}

/// The CoreAudio side. Main thread.
enum SoundOutput {
    /// Start of a dictation. Records what it changed in Settings before returning.
    static func quiet(_ choice: DictationSound) {
        guard choice != .unchanged, Settings.pendingSoundChange == nil,
              let device = defaultOutputDevice(), let uid = uid(of: device) else { return }
        let volume = volume(of: device)
        switch soundAction(choice, muted: muted(device), volume: volume) {
        case nil:
            return
        case .mute:
            if set(mute: true, device) { Settings.pendingSoundChange = SoundChange(device: uid, kind: .muted) }
        case let .setVolume(target):
            guard let volume, set(volume: target, device) else { return }
            Settings.pendingSoundChange = SoundChange(device: uid, kind: .lowered(from: volume, to: target))
        }
        devLog("sound output \(choice)")
    }

    /// End of a dictation, quit, and launch (a crash may have left a change in place). Does nothing if there is no
    /// change, or if the device is gone (unplugged headphones get their own volume back when they reconnect).
    static func restore() {
        guard let change = Settings.pendingSoundChange else { return }
        Settings.pendingSoundChange = nil
        guard let device = device(uid: change.device) else { return }
        switch soundUndo(change.kind, muted: muted(device), volume: volume(of: device)) {
        case nil: break
        case .unmute: set(mute: false, device)
        case let .setVolume(volume): set(volume: volume, device)
        }
        devLog("sound output restored")
    }

    // MARK: - CoreAudio properties

    private static let output = kAudioDevicePropertyScopeOutput
    private static let mainVolume = kAudioHardwareServiceDeviceProperty_VirtualMainVolume

    private static func defaultOutputDevice() -> AudioObjectID? {
        let device: AudioObjectID? = read(AudioObjectID(kAudioObjectSystemObject),
                                          kAudioHardwarePropertyDefaultOutputDevice)
        return device == kAudioObjectUnknown ? nil : device
    }

    /// nil: the device has no mute switch that can be set.
    private static func muted(_ device: AudioObjectID) -> Bool? {
        guard settable(device, kAudioDevicePropertyMute, output) else { return nil }
        let value: UInt32? = read(device, kAudioDevicePropertyMute, output)
        return value.map { $0 != 0 }
    }

    /// nil: the device has no volume that can be set.
    private static func volume(of device: AudioObjectID) -> Float32? {
        guard settable(device, mainVolume, output) else { return nil }
        let value: Float32? = read(device, mainVolume, output)
        return value.map { min(max($0, 0), 1) }
    }

    @discardableResult
    private static func set(mute: Bool, _ device: AudioObjectID) -> Bool {
        write(device, kAudioDevicePropertyMute, output, UInt32(mute ? 1 : 0))
    }

    @discardableResult
    private static func set(volume: Float32, _ device: AudioObjectID) -> Bool {
        write(device, mainVolume, output, min(max(volume, 0), 1))
    }

    private static func uid(of device: AudioObjectID) -> String? {
        var address = self.address(kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String   // a CoreAudio string is returned retained
    }

    /// The device with this UID, if it is connected.
    private static func device(uid: String) -> AudioObjectID? {
        var address = self.address(kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal)
        let string = uid as CFString
        var qualifier = Unmanaged.passUnretained(string)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withExtendedLifetime(string) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<Unmanaged<CFString>>.size), &qualifier, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func settable(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                 _ scope: AudioObjectPropertyScope) -> Bool {
        var address = self.address(selector, scope)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(object, &address)
            && AudioObjectIsPropertySettable(object, &address, &settable) == noErr && settable.boolValue
    }

    // One reader and one writer per value type: CoreAudio takes a raw pointer, so the value must be a plain number.

    private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = self.address(selector, scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope) -> Float32? {
        var address = self.address(selector, scope)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func write(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                              _ scope: AudioObjectPropertyScope, _ value: UInt32) -> Bool {
        var address = self.address(selector, scope)
        var value = value
        return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private static func write(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                              _ scope: AudioObjectPropertyScope, _ value: Float32) -> Bool {
        var address = self.address(selector, scope)
        var value = value
        return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }
}

// MARK: - Stored form (Settings.pendingSoundChange)

extension SoundChange {
    /// Property-list values only, so UserDefaults can keep it.
    var stored: [String: Any] {
        switch kind {
        case .muted:
            return ["device": device, "kind": "muted"]
        case let .lowered(from, to):
            return ["device": device, "kind": "lowered", "from": Double(from), "to": Double(to)]
        }
    }

    /// nil for anything malformed, which then undoes nothing.
    init?(stored: [String: Any]) {
        guard let device = stored["device"] as? String, !device.isEmpty else { return nil }
        switch stored["kind"] as? String {
        case "muted":
            self.init(device: device, kind: .muted)
        case "lowered":
            guard let from = stored["from"] as? Double, let to = stored["to"] as? Double,
                  (0...1).contains(from), (0...1).contains(to) else { return nil }
            self.init(device: device, kind: .lowered(from: Float32(from), to: Float32(to)))
        default:
            return nil
        }
    }
}
