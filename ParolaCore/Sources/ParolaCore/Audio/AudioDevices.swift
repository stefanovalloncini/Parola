import Foundation

#if canImport(CoreAudio)
import CoreAudio
#endif

public struct AudioInputDevice: Sendable, Identifiable, Hashable {
    public let uid: String
    public let name: String
    public let isDefault: Bool
    /// The Mac's own microphone, which a laptop's closed lid covers.
    public let isBuiltIn: Bool

    public var id: String { uid }

    public init(uid: String, name: String, isDefault: Bool, isBuiltIn: Bool = false) {
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
        self.isBuiltIn = isBuiltIn
    }
}

public enum AudioDevices {
    public static func inputDevices() -> [AudioInputDevice] {
        #if canImport(CoreAudio) && os(macOS)
        let allIDs = systemDeviceIDs()
        let defaultID = defaultInputDeviceID()
        var out: [AudioInputDevice] = []
        for id in allIDs {
            guard hasInputStreams(id) else { continue }
            guard let uid = deviceUID(id), let name = deviceName(id) else { continue }
            out.append(AudioInputDevice(uid: uid, name: name, isDefault: id == defaultID, isBuiltIn: transportType(id) == kAudioDeviceTransportTypeBuiltIn))
        }
        out.sort { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return out
        #else
        return []
        #endif
    }

    /// How the input `uid` names is connected, the default one when it is nil or gone, and how late the device its engine runs on
    /// says it hands sound over. An engine can run on an aggregate that macOS puts around the input.
    static func link(ofInput uid: String?, engineDevice: UInt32?) -> MicLink {
        #if canImport(CoreAudio) && os(macOS)
        let input = uid.flatMap { $0.isEmpty ? nil : deviceID(forUID: $0) } ?? defaultInputDeviceID()
        guard let device = engineDevice ?? input else { return MicLink() }
        var link = MicLink(kind: linkKind(of: input ?? device))
        let scope = kAudioDevicePropertyScopeInput
        if let offset: UInt32 = property(kAudioDevicePropertySafetyOffset, of: device, scope: scope, initial: 0),
           let buffer: UInt32 = property(kAudioDevicePropertyBufferFrameSize, of: device, scope: scope, initial: 0),
           let rate: Float64 = property(kAudioDevicePropertyNominalSampleRate, of: device, scope: scope, initial: 0), rate > 0 {
            link.statedDelay = Int((Double(offset) + Double(buffer)) / rate * 1_000)
        }
        return link
        #else
        return MicLink()
        #endif
    }

    /// The name of the device with `uid`, or the default device's name when `uid` is nil or empty.
    public static func name(forUID uid: String?, in devices: [AudioInputDevice]) -> String? {
        guard let uid, !uid.isEmpty else { return devices.first { $0.isDefault }?.name }
        return devices.first { $0.uid == uid }?.name
    }

    #if canImport(CoreAudio) && os(macOS)
    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        for id in systemDeviceIDs() {
            if deviceUID(id) == uid { return id }
        }
        return nil
    }

    public static func defaultInputDeviceID() -> AudioDeviceID? {
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let result = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &size, &deviceID
        )
        return result == noErr ? deviceID : nil
    }

    public static func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let result = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &size, &deviceID
        )
        return result == noErr ? deviceID : nil
    }

    /// Whether the system's default input is a Bluetooth device, which a headset drops to phone quality for every app once it is opened.
    public static func defaultInputIsBluetooth() -> Bool {
        guard let id = defaultInputDeviceID(), let transport = transportType(id) else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func transportType(_ deviceID: AudioDeviceID) -> UInt32? {
        property(kAudioDevicePropertyTransportType, of: deviceID, scope: kAudioObjectPropertyScopeGlobal, initial: 0)
    }

    private static func linkKind(of deviceID: AudioDeviceID) -> MicLink.Kind {
        switch transportType(deviceID) {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeVirtual: .virtual
        case kAudioDeviceTransportTypeAggregate: .aggregate
        default: .other
        }
    }

    private static func property<Value: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector, of deviceID: AudioDeviceID, scope: AudioObjectPropertyScope, initial: Value
    ) -> Value? {
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func systemDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &dataSize
        ) == noErr, dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &dataSize, &ids
        ) == noErr else { return [] }
        return ids
    }

    private static func hasInputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return false }
        let bufferList = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: Int(dataSize))
        defer { bufferList.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, bufferList) == noErr else {
            return false
        }
        let ablPointer = UnsafeMutableAudioBufferListPointer(bufferList)
        for buffer in ablPointer where buffer.mNumberChannels > 0 { return true }
        return false
    }

    private static func deviceUID(_ deviceID: AudioDeviceID) -> String? {
        getStringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    private static func deviceName(_ deviceID: AudioDeviceID) -> String? {
        getStringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName)
    }

    private static func getStringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let result = withUnsafeMutablePointer(to: &cfStr) { pointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, pointer)
        }
        guard result == noErr, let cf = cfStr?.takeRetainedValue() else { return nil }
        return cf as String
    }
    #endif
}
