import AudioEQCore
import CoreAudio
import SwiftUI

// MARK: - Device symbols

enum DeviceSymbol {
    /// SF Symbol for a device, from the live device when connected, else from its name.
    static func name(for device: AudioDevice?, name: String, input: Bool) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("webcam") || lower.contains("camera") { return "web.camera" }
        if let t = device?.transportType {
            switch t {
            case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
            case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
            case kAudioDeviceTransportTypeVirtual: return "waveform"
            case kAudioDeviceTransportTypeUSB: return input ? "mic" : "headphones"
            default: break
            }
        }
        if lower.contains("macbook") || lower.contains("imac") { return "laptopcomputer" }
        if lower.contains("ndi") || lower.contains("virtual") { return "waveform" }
        return input ? "mic" : "hifispeaker"
    }
}

/// Round icon like Control Center modules: accent when in use, neutral when available, dimmed when off.
struct IconBadge: View {
    enum Style { case accent, neutral, off }
    let symbol: String
    var style: Style = .accent
    var size: CGFloat = 28

    init(symbol: String, active: Bool = true, size: CGFloat = 28) {
        self.symbol = symbol; self.style = active ? .accent : .off; self.size = size
    }
    init(symbol: String, style: Style, size: CGFloat = 28) {
        self.symbol = symbol; self.style = style; self.size = size
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(style == .accent ? AnyShapeStyle(Color.white) : style == .neutral ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .frame(width: size, height: size)
            .background(Circle().fill(style == .accent ? AnyShapeStyle(Color.accentColor)
                                      : style == .neutral ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.quinary)))
    }
}

/// "+3,5 dB" with the user's decimal separator.
func dbString(_ value: Double, signed: Bool = true) -> String {
    let n = value.formatted(.number.precision(.fractionLength(1)).sign(strategy: signed ? .always(includingZero: true) : .automatic))
    return n + " dB"
}

// MARK: - Response curve

enum EQScale {
    static let minF = 20.0, maxF = 20000.0

    static func x(_ f: Double, _ width: CGFloat) -> CGFloat {
        CGFloat(log10(f / minF) / log10(maxF / minF)) * width
    }
    static func f(_ x: CGFloat, _ width: CGFloat) -> Double {
        minF * pow(maxF / minF, Double(max(0, min(x, width)) / width))
    }
    static func y(_ db: Double, _ height: CGFloat, range: Double) -> CGFloat {
        CGFloat(0.5 - max(-range, min(range, db)) / (2 * range)) * height
    }

    /// Response of the bands alone (preamp excluded, so handles sit on the curve).
    static func curve(_ profile: EQProfile, size: CGSize, range: Double) -> Path {
        let bandsOnly = EQProfile(name: profile.name, preamp: 0, bands: profile.bands)
        var path = Path()
        let steps = max(Int(size.width / 2), 2)
        for i in 0...steps {
            let px = CGFloat(i) / CGFloat(steps) * size.width
            let py = y(bandsOnly.responseDB(at: f(px, size.width)), size.height, range: range)
            if i == 0 { path.move(to: .init(x: px, y: py)) } else { path.addLine(to: .init(x: px, y: py)) }
        }
        return path
    }

    static func filled(_ curve: Path, size: CGSize, range: Double) -> Path {
        var fill = curve
        let zero = y(0, size.height, range: range)
        fill.addLine(to: .init(x: size.width, y: zero))
        fill.addLine(to: .init(x: 0, y: zero))
        fill.closeSubpath()
        return fill
    }
}

/// Small read-only curve for the menu and the profile list.
struct MiniCurve: View {
    let profile: EQProfile
    var active = true
    var range = 12.0

    var body: some View {
        Canvas { ctx, size in
            let zero = EQScale.y(0, size.height, range: range)
            ctx.stroke(Path { $0.move(to: .init(x: 0, y: zero)); $0.addLine(to: .init(x: size.width, y: zero)) },
                       with: .color(.secondary.opacity(0.25)), lineWidth: 1)
            let curve = EQScale.curve(profile, size: size, range: range)
            let tint = active ? Color.accentColor : Color.secondary
            ctx.fill(EQScale.filled(curve, size: size, range: range), with: .color(tint.opacity(0.18)))
            ctx.stroke(curve, with: .color(tint), lineWidth: 1.5)
        }
    }
}

// MARK: - Level meter

/// Peak meter polled at ~20 Hz from the audio engine.
struct MeterView: View {
    let peak: () -> Float

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.05)) { _ in
            let p = peak()
            let db = 20 * log10(max(Double(p), 1e-5))
            let fraction = max(0, min(1, (db + 60) / 60))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(p > 0.89 ? Color.orange : Color.accentColor)
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 4)
        }
    }
}

// MARK: - Gain slider

struct GainSlider: View {
    @Environment(AppState.self) private var state
    let uid: String
    var showsLabel = true

    var body: some View {
        HStack(spacing: 8) {
            if showsLabel {
                Image(systemName: "speaker.wave.1").foregroundStyle(.secondary).font(.caption)
            }
            Slider(value: Binding(get: { state.micGain(for: uid) },
                                  set: { state.setMicGain(($0 * 2).rounded() / 2, for: uid) }),
                   in: 0...30)
                .controlSize(.small)
            Text(dbString(state.micGain(for: uid)))
                .font(.callout.monospacedDigit())
                .foregroundStyle(state.micGain(for: uid) > 0.05 ? .primary : .secondary)
                .frame(width: 58, alignment: .trailing)
        }
    }
}
