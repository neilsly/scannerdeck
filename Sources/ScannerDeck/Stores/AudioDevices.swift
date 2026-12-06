import CoreAudio
import Foundation

/// An audio device with input channels, as listed by CoreAudio.
struct AudioInputDevice: Identifiable, Hashable {
    var id: AudioDeviceID
    var uid: String
    var name: String
    var inputChannels: Int
    var sampleRate: Double
}

/// Thin CoreAudio HAL helpers: device lists, defaults and change listeners.
enum AudioDevices {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// Every device that has at least one input channel.
    static func inputDevices() -> [AudioInputDevice] {
        allDeviceIDs().compactMap { id in
            let channels = channelCount(id, scope: kAudioObjectPropertyScopeInput)
            guard channels > 0, let uid = uid(of: id) else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name(of: id) ?? uid, inputChannels: channels,
                                    sampleRate: nominalSampleRate(id) ?? 0)
        }
    }

    static func defaultInputID() -> AudioDeviceID? { deviceID(kAudioHardwarePropertyDefaultInputDevice) }
    static func defaultOutputID() -> AudioDeviceID? { deviceID(kAudioHardwarePropertyDefaultOutputDevice) }

    static func uid(of id: AudioDeviceID) -> String? { string(id, kAudioDevicePropertyDeviceUID) }
    static func name(of id: AudioDeviceID) -> String? { string(id, kAudioObjectPropertyName) }

    static func nominalSampleRate(_ id: AudioDeviceID) -> Double? {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate) == noErr ? rate : nil
    }

    /// Calls `handler` on the main queue when devices come or go, or the default input or
    /// output changes. Returns a token for `removeListeners`.
    static func addListeners(_ handler: @escaping () -> Void) -> [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] {
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        return [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                kAudioHardwarePropertyDefaultOutputDevice].compactMap { selector in
            var addr = address(selector)
            guard AudioObjectAddPropertyListenerBlock(system, &addr, DispatchQueue.main, block) == noErr else { return nil }
            return (addr, block)
        }
    }

    static func removeListeners(_ tokens: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)]) {
        for (addr, block) in tokens {
            var addr = addr
            AudioObjectRemovePropertyListenerBlock(system, &addr, DispatchQueue.main, block)
        }
    }

    // MARK: Helpers

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func deviceID(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var addr = address(selector)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &id) == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func channelCount(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
