import AudioEQCore
import CoreAudio
import Foundation

/// Captures all system audio with a muted global process tap, runs it through the EQ
/// and plays it on the given output device.
final class OutputEQEngine {
    let processor = EQProcessor()
    private(set) var deviceUID: String?
    private(set) var sampleRate: Double = 48000
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregate: AggregateEngine?
    private var rateListener: (AudioObjectID, AudioObjectPropertyListenerBlock)?
    var onSampleRateChange: (() -> Void)?

    var isRunning: Bool { aggregate != nil }

    func start(deviceUID: String, profile: EQProfile) throws {
        stop()
        guard let device = CA.device(forUID: deviceUID) else { throw CAError(status: -1, what: "Sortie introuvable") }

        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [Self.ownProcessObject()].compactMap { $0 })
        tapDescription.uuid = UUID()
        tapDescription.name = "AudioEQ System Tap"
        tapDescription.muteBehavior = .muted
        tapDescription.isPrivate = true
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(tapDescription, &tap), "Création du tap système")
        tapID = tap

        let processor = self.processor
        let block: AudioDeviceIOBlock = { _, inInput, _, outOutput, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            zeroAll(output)
            processor.beginCycle()
            let inCount = totalChannels(input)
            let outCount = min(totalChannels(output), 2)
            guard inCount > 0, outCount > 0 else { return }
            // The tap's stereo stream comes after the output device's own inputs (if any).
            let tapFirst = max(inCount - 2, 0)
            for ch in 0..<outCount {
                let srcIndex = min(tapFirst + ch, inCount - 1)
                guard let (src, srcStride, srcFrames) = channelPointer(input, srcIndex),
                      let (dst, dstStride, dstFrames) = channelPointer(output, ch) else { continue }
                let frames = min(srcFrames, dstFrames)
                var si = 0, di = 0
                for _ in 0..<frames { dst[di] = src[si]; si += srcStride; di += dstStride }
                processor.process(dst, frames: frames, stride: dstStride, channel: ch)
            }
        }

        do {
            let agg = try AggregateEngine(name: "AudioEQ Output", mainUID: deviceUID,
                                          subDevices: [.init(uid: deviceUID, driftCompensation: false)],
                                          tapUUID: tapDescription.uuid.uuidString, block: block)
            aggregate = agg
            sampleRate = agg.sampleRate
            processor.update(profile: profile, sampleRate: sampleRate, enabled: true)
            try agg.start()
        } catch {
            stop()
            throw error
        }
        self.deviceUID = deviceUID
        watchSampleRate(of: device)
    }

    func update(profile: EQProfile) {
        processor.update(profile: profile, sampleRate: sampleRate, enabled: true)
    }

    func stop() {
        if let (dev, block) = rateListener {
            var addr = CA.address(kAudioDevicePropertyNominalSampleRate)
            AudioObjectRemovePropertyListenerBlock(dev, &addr, .main, block)
            rateListener = nil
        }
        aggregate?.stop()
        aggregate = nil
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        deviceUID = nil
    }

    private func watchSampleRate(of device: AudioObjectID) {
        var addr = CA.address(kAudioDevicePropertyNominalSampleRate)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onSampleRateChange?() }
        if AudioObjectAddPropertyListenerBlock(device, &addr, .main, block) == noErr {
            rateListener = (device, block)
        }
    }

    static func ownProcessObject() -> AudioObjectID? {
        var addr = CA.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }
}
