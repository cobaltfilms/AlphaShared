import Foundation
import CoreAudio

/// The Mac's audio outputs, as the monitoring routing needs them: how many
/// channels each has, what the interface calls them, and how late it plays.
public enum AudioOutputDevices {

    public struct Device: Identifiable, Hashable, Sendable {
        /// The persistent UID: survives a replug and a reboot, unlike the id.
        public let id: String
        public let name: String
        public let outputChannels: Int
        /// The interface's own names for its outputs ("SDI 1", "Out 3/4 L"…),
        /// empty where it gives none.
        public let channelNames: [String]
    }

    /// Every device with at least one output channel. An input-only device
    /// would take a routing and play nothing, with no error to explain it.
    public static func outputs() -> [Device] {
        deviceIDs().compactMap { id in
            let channels = outputChannelCount(of: id)
            guard channels > 0, let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return Device(id: uid, name: string(id, kAudioObjectPropertyName) ?? uid,
                          outputChannels: channels,
                          channelNames: (1...channels).map { channelName(id, $0) ?? "" })
        }
    }

    public static func device(uid: String) -> Device? {
        outputs().first { $0.id == uid }
    }

    public static func defaultOutputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    public static func defaultOutputUID() -> String? {
        defaultOutputDevice().flatMap { string($0, kAudioDevicePropertyDeviceUID) }
    }

    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        deviceIDs().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    public static func outputChannelCount(of device: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Seconds from the moment a buffer is handed over to the moment it is
    /// heard: the device's latency and its first output stream's, at its
    /// nominal rate.
    public static func presentationLatency(of device: AudioDeviceID) -> Double {
        let rate = double(device, kAudioDevicePropertyNominalSampleRate, scope: kAudioObjectPropertyScopeGlobal) ?? 48_000
        guard rate > 0 else { return 0 }
        var frames = Double(uint32(device, kAudioDevicePropertyLatency, scope: kAudioDevicePropertyScopeOutput) ?? 0)
        if let stream = firstOutputStream(of: device) {
            frames += Double(uint32(stream, kAudioStreamPropertyLatency, scope: kAudioObjectPropertyScopeGlobal) ?? 0)
        }
        return frames / rate
    }

    // MARK: CoreAudio plumbing

    static func deviceIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func firstOutputStream(of device: AudioDeviceID) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var streams = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr else { return nil }
        return streams.first
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func channelName(_ device: AudioObjectID, _ channel: Int) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyElementName,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: AudioObjectPropertyElement(channel))
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        let name = value.takeRetainedValue() as String
        return name.isEmpty ? nil : name
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func double(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope) -> Double? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
