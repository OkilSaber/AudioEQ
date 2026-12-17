import XCTest
@testable import AudioEQCore

final class BiquadTests: XCTestCase {
    func testPeakGainAtCenter() {
        for gain in [-12.0, -3.0, 6.0, 12.0] {
            let c = BiquadCoefficients(band: EQBand(type: .peak, frequency: 1000, gain: gain, q: 1.4), sampleRate: 48000)
            XCTAssertEqual(c.magnitudeDB(at: 1000, sampleRate: 48000), gain, accuracy: 0.1)
            XCTAssertEqual(c.magnitudeDB(at: 20, sampleRate: 48000), 0, accuracy: 0.2)
        }
    }

    func testShelves() {
        let low = BiquadCoefficients(band: EQBand(type: .lowShelf, frequency: 100, gain: 6, q: 0.707), sampleRate: 48000)
        XCTAssertEqual(low.magnitudeDB(at: 20, sampleRate: 48000), 6, accuracy: 0.3)
        XCTAssertEqual(low.magnitudeDB(at: 10000, sampleRate: 48000), 0, accuracy: 0.1)
        let high = BiquadCoefficients(band: EQBand(type: .highShelf, frequency: 5000, gain: -6, q: 0.707), sampleRate: 48000)
        XCTAssertEqual(high.magnitudeDB(at: 18000, sampleRate: 48000), -6, accuracy: 0.4)
        XCTAssertEqual(high.magnitudeDB(at: 100, sampleRate: 48000), 0, accuracy: 0.1)
    }

    func testPassFilters() {
        let lp = BiquadCoefficients(band: EQBand(type: .lowPass, frequency: 1000, q: 0.707), sampleRate: 48000)
        XCTAssertEqual(lp.magnitudeDB(at: 1000, sampleRate: 48000), -3, accuracy: 0.1)
        XCTAssertLessThan(lp.magnitudeDB(at: 10000, sampleRate: 48000), -30)
    }

    func testProcessorAppliesGainToSine() {
        let p = EQProcessor()
        let profile = EQProfile(name: "t", preamp: 0, bands: [EQBand(type: .peak, frequency: 1000, gain: -6, q: 1)])
        p.update(profile: profile, sampleRate: 48000, enabled: true)
        var buf = (0..<48000).map { Float(0.5 * sin(2 * Double.pi * 1000 * Double($0) / 48000)) }
        p.beginCycle()
        buf.withUnsafeMutableBufferPointer { p.process($0.baseAddress!, frames: 48000, stride: 1, channel: 0) }
        let tailPeak = buf[24000...].map(abs).max()!
        XCTAssertEqual(Double(tailPeak), 0.5 * pow(10, -6.0 / 20), accuracy: 0.01)
    }

    func testBypassAndExtraGain() {
        let p = EQProcessor()
        p.update(profile: nil, sampleRate: 48000, enabled: true, extraGainDB: 6)
        var buf: [Float] = [0.1, -0.1, 0.2]
        p.beginCycle()
        buf.withUnsafeMutableBufferPointer { p.process($0.baseAddress!, frames: 3, stride: 1, channel: 0) }
        XCTAssertEqual(buf[0], 0.1995, accuracy: 0.001)
    }

    func testSoftClipNeverExceedsOne() {
        for x in stride(from: -10.0 as Float, through: 10, by: 0.25) {
            XCTAssertLessThanOrEqual(abs(EQProcessor.softClip(x)), 1.0)
        }
        XCTAssertEqual(EQProcessor.softClip(0.5), 0.5)
    }

    func testSuggestedPreamp() {
        let p = EQProfile(name: "t", bands: [EQBand(type: .peak, frequency: 100, gain: 6, q: 1)])
        XCTAssertEqual(p.suggestedPreamp(), -6, accuracy: 0.1)
    }
}

final class AutoEqTests: XCTestCase {
    func testParse() throws {
        let text = """
        Preamp: -6.4 dB
        Filter 1: ON LSC Fc 105 Hz Gain 6.2 dB Q 0.70
        Filter 2: ON PK Fc 2463 Hz Gain -3,5 dB Q 1.66
        Filter 3: OFF PK Fc 3000 Hz Gain 2 dB Q 1
        Filter 4: ON HSC Fc 10000 Hz Gain -2.0 dB Q 0.70
        """
        let p = try AutoEqImporter.parse(text, name: "AirPods Pro")
        XCTAssertEqual(p.preamp, -6.4)
        XCTAssertEqual(p.bands.count, 3)
        XCTAssertEqual(p.bands[0].type, .lowShelf)
        XCTAssertEqual(p.bands[1].gain, -3.5)
        XCTAssertEqual(p.bands[1].q, 1.66)
        XCTAssertEqual(p.bands[2].type, .highShelf)
    }

    func testRejectsGarbage() {
        XCTAssertThrowsError(try AutoEqImporter.parse("hello", name: "x"))
    }
}

final class ConfigTests: XCTestCase {
    func testDiff() {
        XCTAssertEqual(DeviceDiff.newlyAppeared(previous: ["a", "b"], current: ["a", "c", "b", "d"]), ["c", "d"])
    }

    func testProfileFallback() {
        var cfg = AppConfig()
        XCTAssertEqual(cfg.profile(forDevice: "unknown").id, EQProfile.flatID)
        let bass = cfg.profiles[1]
        cfg.devices["airpods"] = DeviceSettings(name: "AirPods", profileID: bass.id)
        XCTAssertEqual(cfg.profile(forDevice: "airpods").id, bass.id)
        cfg.profiles.removeAll { $0.id == bass.id }
        XCTAssertEqual(cfg.profile(forDevice: "airpods").id, EQProfile.flatID)
    }

    func testCodableRoundTrip() throws {
        let cfg = AppConfig()
        let data = try JSONEncoder().encode(cfg)
        let back = try JSONDecoder().decode(AppConfig.self, from: data)
        XCTAssertEqual(back.profiles, cfg.profiles)
    }
}
