import CoreAudio
import Foundation

enum VirtualDeviceUID {
    static let mic = "AudioEQMic_UID"
    static let feed = "AudioEQMicFeed_UID"
    static func isOurs(_ uid: String) -> Bool { uid.hasPrefix("AudioEQ") }
}

struct CAError: Error, CustomStringConvertible {
    let status: OSStatus
    let what: String
    var description: String { "\(what) (OSStatus \(status))" }
}

@discardableResult
func check(_ status: OSStatus, _ what: @autoclosure () -> String) throws -> OSStatus {
    if status != noErr { throw CAError(status: status, what: what()) }
    return status
}

enum CA {
    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default value: T) -> T {
        var addr = address(selector, scope)
        var result = value
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &result) { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) }
        return status == noErr ? result : value
    }

    static func getArray<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, of: T.Type) -> [T] {
        var addr = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, buffer) == noErr else { return [] }
        let typed = buffer.bindMemory(to: T.self, capacity: count)
        return Array(UnsafeBufferPointer(start: typed, count: Int(size) / MemoryLayout<T>.stride))
    }

    static func getString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var addr = address(selector, scope)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    @discardableResult
    static func set<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> OSStatus {
        var addr = address(selector, scope)
        var v = value
        return withUnsafePointer(to: &v) { AudioObjectSetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<T>.size), $0) }
    }

    static func channelCount(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func device(forUID uid: String) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var result = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &cfUID) { q in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                       UInt32(MemoryLayout<CFString>.size), q, &size, &result)
        }
        return status == noErr && result != kAudioObjectUnknown ? result : nil
    }

    static func defaultDevice(input: Bool) -> AudioObjectID {
        get(AudioObjectID(kAudioObjectSystemObject),
            input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            default: AudioObjectID(kAudioObjectUnknown))
    }

    @discardableResult
    static func setDefaultDevice(_ id: AudioObjectID, input: Bool) -> OSStatus {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let status = set(system, input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice, id)
        // Keep alerts/system sounds on the same output.
        if !input { set(system, kAudioHardwarePropertyDefaultSystemOutputDevice, id) }
        return status
    }

    static func nominalSampleRate(_ device: AudioObjectID) -> Double {
        get(device, kAudioDevicePropertyNominalSampleRate, default: Float64(48000))
    }
}

/// Snapshot of a hardware device.
struct AudioDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transportType: UInt32
    let inputChannels: Int
    let outputChannels: Int
    let isHidden: Bool
    let canBeDefault: Bool
    /// Selected data source (e.g. "Headphones" vs "Internal Speakers" on older Macs).
    let outputDataSource: UInt32?
    let outputDataSourceName: String?

    var hasInput: Bool { inputChannels > 0 }
    var hasOutput: Bool { outputChannels > 0 }
    var isBluetooth: Bool { transportType == kAudioDeviceTransportTypeBluetooth || transportType == kAudioDeviceTransportTypeBluetoothLE }
    var isVirtual: Bool { transportType == kAudioDeviceTransportTypeVirtual }
    var isAggregate: Bool { transportType == kAudioDeviceTransportTypeAggregate || transportType == kAudioDeviceTransportTypeAutoAggregate }
    var isOurs: Bool { VirtualDeviceUID.isOurs(uid) }

    /// Real hardware we may auto-switch to and attach settings to.
    var isSelectable: Bool { !isHidden && !isAggregate && !isOurs && canBeDefault }

    /// Settings key for the output side: the UID, plus the data source when the device exposes several.
    var outputKey: String { outputDataSource.map { "\(uid)#\($0)" } ?? uid }
    var inputKey: String { uid }

    var outputDisplayName: String {
        if let s = outputDataSourceName, s != name { return "\(name) — \(s)" }
        return name
    }

    /// Fake device for the anonymised screenshots (`--snapshot <dir> --demo`).
    init(demoID: AudioObjectID, uid: String, name: String, transport: UInt32, inputs: Int, outputs: Int) {
        self.id = demoID; self.uid = uid; self.name = name; self.transportType = transport
        self.inputChannels = inputs; self.outputChannels = outputs
        self.isHidden = false; self.canBeDefault = true
        self.outputDataSource = nil; self.outputDataSourceName = nil
    }

    init?(id: AudioObjectID) {
        guard let uid = CA.getString(id, kAudioDevicePropertyDeviceUID) else { return nil }
        self.id = id
        self.uid = uid
        self.name = CA.getString(id, kAudioObjectPropertyName) ?? uid
        self.transportType = CA.get(id, kAudioDevicePropertyTransportType, default: UInt32(0))
        self.inputChannels = CA.channelCount(id, scope: kAudioObjectPropertyScopeInput)
        self.outputChannels = CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput)
        self.isHidden = CA.get(id, kAudioDevicePropertyIsHidden, default: UInt32(0)) != 0
        let canIn = CA.get(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: kAudioObjectPropertyScopeInput, default: UInt32(0))
        let canOut = CA.get(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: kAudioObjectPropertyScopeOutput, default: UInt32(0))
        self.canBeDefault = canIn != 0 || canOut != 0

        var dsAddr = CA.address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput)
        let sources = CA.getArray(id, kAudioDevicePropertyDataSources, scope: kAudioObjectPropertyScopeOutput, of: UInt32.self)
        if sources.count > 1, AudioObjectHasProperty(id, &dsAddr) {
            let ds = CA.get(id, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput, default: UInt32(0))
            self.outputDataSource = ds
            self.outputDataSourceName = AudioDevice.dataSourceName(device: id, source: ds)
        } else {
            self.outputDataSource = nil
            self.outputDataSourceName = nil
        }
    }

    private static func dataSourceName(device: AudioObjectID, source: UInt32) -> String? {
        var src = source
        var name: Unmanaged<CFString>?
        var addr = CA.address(kAudioDevicePropertyDataSourceNameForIDCFString, kAudioObjectPropertyScopeOutput)
        var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
        let status = withUnsafeMutablePointer(to: &src) { srcPtr in
            withUnsafeMutablePointer(to: &name) { namePtr in
                var translation = AudioValueTranslation(
                    mInputData: UnsafeMutableRawPointer(srcPtr),
                    mInputDataSize: UInt32(MemoryLayout<UInt32>.size),
                    mOutputData: UnsafeMutableRawPointer(namePtr),
                    mOutputDataSize: UInt32(MemoryLayout<CFString?>.size))
                return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &translation)
            }
        }
        guard status == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    static func all() -> [AudioDevice] {
        CA.getArray(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices, of: AudioObjectID.self)
            .compactMap(AudioDevice.init(id:))
    }
}
