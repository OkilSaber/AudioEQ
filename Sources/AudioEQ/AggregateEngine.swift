import AudioEQCore
import CoreAudio
import Foundation

/// Locates channel `index` across the (possibly multi-buffer, interleaved) buffers of an AudioBufferList.
@inline(__always)
func channelPointer(_ list: UnsafeMutableAudioBufferListPointer, _ index: Int) -> (UnsafeMutablePointer<Float>, Int, Int)? {
    var base = 0
    for buffer in list {
        let n = Int(buffer.mNumberChannels)
        if index < base + n, let data = buffer.mData {
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * max(n, 1))
            return (data.assumingMemoryBound(to: Float.self) + (index - base), n, frames)
        }
        base += n
    }
    return nil
}

@inline(__always)
func totalChannels(_ list: UnsafeMutableAudioBufferListPointer) -> Int {
    list.reduce(0) { $0 + Int($1.mNumberChannels) }
}

@inline(__always)
func zeroAll(_ list: UnsafeMutableAudioBufferListPointer) {
    for buffer in list { if let d = buffer.mData { memset(d, 0, Int(buffer.mDataByteSize)) } }
}

/// A private aggregate device (sub-devices + optional process tap) driven by one IOProc.
final class AggregateEngine {
    struct SubDevice { let uid: String; let driftCompensation: Bool }

    private(set) var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    init(name: String, mainUID: String, subDevices: [SubDevice], tapUUID: String?, block: @escaping AudioDeviceIOBlock) throws {
        var description: [String: Any] = [
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceUIDKey: "com.audioeq.aggregate.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: mainUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: subDevices.map {
                [kAudioSubDeviceUIDKey: $0.uid, kAudioSubDeviceDriftCompensationKey: $0.driftCompensation]
            },
        ]
        if let tapUUID {
            description[kAudioAggregateDeviceTapAutoStartKey] = true
            description[kAudioAggregateDeviceTapListKey] = [[kAudioSubTapUIDKey: tapUUID, kAudioSubTapDriftCompensationKey: true]]
        }
        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), "Création de l'agrégat \(name)")
        aggregateID = id
        do {
            try check(AudioDeviceCreateIOProcIDWithBlock(&procID, id, nil, block), "Création de l'IOProc")
        } catch {
            AudioHardwareDestroyAggregateDevice(id)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
            throw error
        }
    }

    var sampleRate: Double { CA.nominalSampleRate(aggregateID) }

    func start() throws {
        guard let procID else { return }
        try check(AudioDeviceStart(aggregateID, procID), "Démarrage de l'agrégat")
    }

    func stop() {
        guard aggregateID != kAudioObjectUnknown else { return }
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        AudioHardwareDestroyAggregateDevice(aggregateID)
        aggregateID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }
}
