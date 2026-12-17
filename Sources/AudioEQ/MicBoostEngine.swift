import AudioEQCore
import CoreAudio
import Foundation

/// Reads the real microphone, applies gain + limiter, and writes into the hidden
/// "AudioEQ Mic Feed" device so it comes out of the virtual "AudioEQ Mic".
/// Runs only while some app is actually recording from AudioEQ Mic.
final class MicBoostEngine {
    let processor = EQProcessor()
    private var aggregate: AggregateEngine?
    private var runningListener: (AudioObjectID, AudioObjectPropertyListenerBlock)?
    private(set) var sourceUID: String?
    private(set) var gainDB: Double = 0
    var onStateChange: (() -> Void)?
    var onError: ((String) -> Void)?

    var isRunning: Bool { aggregate != nil }

    static var isDriverInstalled: Bool {
        CA.device(forUID: VirtualDeviceUID.mic) != nil && CA.device(forUID: VirtualDeviceUID.feed) != nil
    }

    /// Starts watching the virtual mic. Call again after the driver appears.
    func activate() {
        guard runningListener == nil, let mic = CA.device(forUID: VirtualDeviceUID.mic) else { return }
        var addr = CA.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.evaluate() }
        if AudioObjectAddPropertyListenerBlock(mic, &addr, .main, block) == noErr {
            runningListener = (mic, block)
        }
        evaluate()
    }

    func deactivate() {
        if let (dev, block) = runningListener {
            var addr = CA.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
            AudioObjectRemovePropertyListenerBlock(dev, &addr, .main, block)
            runningListener = nil
        }
        stopIO()
    }

    func configure(sourceUID: String?, gainDB: Double) {
        let sourceChanged = sourceUID != self.sourceUID
        self.sourceUID = sourceUID
        self.gainDB = gainDB
        processor.update(profile: nil, sampleRate: 48000, enabled: true, extraGainDB: gainDB)
        if sourceChanged, isRunning { stopIO() }
        evaluate()
    }

    private var virtualMicInUse: Bool {
        guard let (mic, _) = runningListener else { return false }
        return CA.get(mic, kAudioDevicePropertyDeviceIsRunningSomewhere, default: UInt32(0)) != 0
    }

    private func evaluate() {
        if virtualMicInUse, sourceUID != nil {
            if !isRunning { startIO() }
        } else if isRunning {
            stopIO()
        }
        onStateChange?()
    }

    private func startIO() {
        guard let sourceUID, let source = CA.device(forUID: sourceUID),
              let feed = CA.device(forUID: VirtualDeviceUID.feed) else { return }
        // The virtual device follows the real mic's rate so the aggregate needs no conversion.
        let rate = CA.nominalSampleRate(source)
        if CA.nominalSampleRate(feed) != rate { CA.set(feed, kAudioDevicePropertyNominalSampleRate, Float64(rate)) }

        let processor = self.processor
        let block: AudioDeviceIOBlock = { _, inInput, _, outOutput, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            zeroAll(output)
            processor.beginCycle()
            // Feed is the first sub-device: its two channels come first in the output.
            guard let (src, srcStride, srcFrames) = channelPointer(input, 0),
                  let (left, lStride, lFrames) = channelPointer(output, 0) else { return }
            let frames = min(srcFrames, lFrames)
            var si = 0, di = 0
            for _ in 0..<frames { left[di] = src[si]; si += srcStride; di += lStride }
            processor.process(left, frames: frames, stride: lStride, channel: 0)
            if let (right, rStride, rFrames) = channelPointer(output, 1) {
                var li = 0, ri = 0
                for _ in 0..<min(frames, rFrames) { right[ri] = left[li]; li += lStride; ri += rStride }
            }
        }
        do {
            let agg = try AggregateEngine(name: "AudioEQ Mic Boost", mainUID: sourceUID,
                                          subDevices: [.init(uid: VirtualDeviceUID.feed, driftCompensation: true),
                                                       .init(uid: sourceUID, driftCompensation: false)],
                                          tapUUID: nil, block: block)
            processor.update(profile: nil, sampleRate: agg.sampleRate, enabled: true, extraGainDB: gainDB)
            try agg.start()
            aggregate = agg
            log.notice("Boost micro démarré : \(sourceUID, privacy: .public) +\(self.gainDB) dB à \(rate) Hz")
        } catch {
            onError?("Boost micro : \(error)")
            log.error("Boost micro échec : \(String(describing: error), privacy: .public)")
        }
    }

    private func stopIO() {
        aggregate?.stop()
        aggregate = nil
    }
}
