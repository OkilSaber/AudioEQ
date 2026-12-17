import Foundation
import os

/// Real-time safe EQ: biquad cascade + preamp + soft limiter.
/// `update` is called from the main thread; `process*` from the audio thread.
/// The audio thread only ever try-locks, so it never blocks.
public final class EQProcessor: @unchecked Sendable {
    public static let maxChannels = 8
    static let maxBands = EQProfile.maxBands

    // Pending (written by main thread under lock)
    private var lock = os_unfair_lock()
    private var pendingCoeffs: UnsafeMutablePointer<Double>    // maxBands * 5
    private var pendingCount = 0
    private var pendingPreamp: Float = 1
    private var pendingBypass = false
    private var pendingGain: Float = 1
    private var dirty = false

    // Active (audio thread only)
    private var coeffs: UnsafeMutablePointer<Double>
    private var count = 0
    private var preamp: Float = 1
    private var bypass = false
    private var gain: Float = 1
    private var state: UnsafeMutablePointer<Double>           // maxChannels * maxBands * 2

    /// Peak level of the last processed block (0...1+), read by the UI.
    public private(set) var peak: Float = 0

    public init() {
        pendingCoeffs = .allocate(capacity: Self.maxBands * 5)
        coeffs = .allocate(capacity: Self.maxBands * 5)
        state = .allocate(capacity: Self.maxChannels * Self.maxBands * 2)
        pendingCoeffs.initialize(repeating: 0, count: Self.maxBands * 5)
        coeffs.initialize(repeating: 0, count: Self.maxBands * 5)
        state.initialize(repeating: 0, count: Self.maxChannels * Self.maxBands * 2)
    }

    deinit {
        pendingCoeffs.deallocate()
        coeffs.deallocate()
        state.deallocate()
    }

    /// - Parameters:
    ///   - profile: EQ curve, or nil for no filtering.
    ///   - extraGainDB: additional linear gain (used for mic boost).
    public func update(profile: EQProfile?, sampleRate: Double, enabled: Bool, extraGainDB: Double = 0) {
        let bands = (profile?.bands ?? []).filter(\.enabled).prefix(Self.maxBands)
        let list = bands.map { BiquadCoefficients(band: $0, sampleRate: sampleRate) }
        os_unfair_lock_lock(&lock)
        for (i, c) in list.enumerated() {
            pendingCoeffs[i * 5 + 0] = c.b0
            pendingCoeffs[i * 5 + 1] = c.b1
            pendingCoeffs[i * 5 + 2] = c.b2
            pendingCoeffs[i * 5 + 3] = c.a1
            pendingCoeffs[i * 5 + 4] = c.a2
        }
        pendingCount = list.count
        pendingPreamp = Float(pow(10, (profile?.preamp ?? 0) / 20))
        pendingBypass = !enabled
        pendingGain = Float(pow(10, extraGainDB / 20))
        dirty = true
        os_unfair_lock_unlock(&lock)
    }

    /// Call once at the start of every audio cycle.
    public func beginCycle() {
        guard os_unfair_lock_trylock(&lock) else { return }
        if dirty {
            let structureChanged = pendingCount != count || pendingBypass != bypass
            coeffs.update(from: pendingCoeffs, count: Self.maxBands * 5)
            count = pendingCount
            preamp = pendingPreamp
            bypass = pendingBypass
            gain = pendingGain
            dirty = false
            if structureChanged { state.update(repeating: 0, count: Self.maxChannels * Self.maxBands * 2) }
        }
        os_unfair_lock_unlock(&lock)
        peak = 0
    }

    /// Processes one channel in place. `stride` is the distance between consecutive samples.
    public func process(_ samples: UnsafeMutablePointer<Float>, frames: Int, stride: Int, channel: Int) {
        guard channel < Self.maxChannels else { return }
        let g = gain * (bypass ? 1 : preamp)
        let n = bypass ? 0 : count
        let st = state + channel * Self.maxBands * 2
        var localPeak = peak
        var idx = 0
        for _ in 0..<frames {
            var x = Double(samples[idx])
            for b in 0..<n {
                let c = coeffs + b * 5
                let s = st + b * 2
                // Transposed direct form II
                let y = c[0] * x + s[0]
                s[0] = c[1] * x - c[3] * y + s[1]
                s[1] = c[2] * x - c[4] * y
                x = y
            }
            var out = Float(x) * g
            out = Self.softClip(out)
            let a = abs(out)
            if a > localPeak { localPeak = a }
            samples[idx] = out
            idx += stride
        }
        peak = localPeak
    }

    @inline(__always)
    public static func softClip(_ x: Float) -> Float {
        let t: Float = 0.9
        let a = abs(x)
        if a <= t { return x }
        let shaped = t + (1 - t) * tanh((a - t) / (1 - t))
        return x < 0 ? -shaped : shaped
    }
}
