import Foundation

/// Parses AutoEq / Equalizer APO "ParametricEQ.txt" files, e.g.
///   Preamp: -6.2 dB
///   Filter 1: ON PK Fc 105 Hz Gain -3.2 dB Q 0.70
///   Filter 2: ON LSC Fc 105 Hz Gain 6.0 dB Q 0.70
public enum AutoEqImporter {
    public enum ImportError: Error, LocalizedError {
        case noFilters
        public var errorDescription: String? { "Aucun filtre reconnu dans ce fichier." }
    }

    public static func parse(_ text: String, name: String) throws -> EQProfile {
        var preamp = 0.0
        var bands: [EQBand] = []

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("preamp") {
                if let v = number(after: ":", in: line) { preamp = v }
                continue
            }
            guard line.lowercased().hasPrefix("filter") else { continue }
            let tokens = line.replacingOccurrences(of: ":", with: " ").split(separator: " ").map(String.init)
            guard tokens.contains(where: { $0.uppercased() == "ON" }) else { continue }
            guard let typeToken = tokens.first(where: { typeMap[$0.uppercased()] != nil }),
                  let type = typeMap[typeToken.uppercased()] else { continue }
            guard let fc = value(after: "Fc", in: tokens) else { continue }
            let gain = value(after: "Gain", in: tokens) ?? 0
            let q = value(after: "Q", in: tokens) ?? (type == .peak ? 1.0 : 0.707)
            bands.append(EQBand(type: type, frequency: fc, gain: gain, q: q))
            if bands.count == EQProfile.maxBands { break }
        }
        guard !bands.isEmpty else { throw ImportError.noFilters }
        return EQProfile(name: name, preamp: preamp, bands: bands)
    }

    private static let typeMap: [String: FilterType] = [
        "PK": .peak, "PEQ": .peak,
        "LS": .lowShelf, "LSC": .lowShelf, "LSQ": .lowShelf,
        "HS": .highShelf, "HSC": .highShelf, "HSQ": .highShelf,
        "LP": .lowPass, "LPQ": .lowPass,
        "HP": .highPass, "HPQ": .highPass,
    ]

    private static func value(after key: String, in tokens: [String]) -> Double? {
        guard let i = tokens.firstIndex(where: { $0.caseInsensitiveCompare(key) == .orderedSame }), i + 1 < tokens.count else { return nil }
        return Double(tokens[i + 1].replacingOccurrences(of: ",", with: "."))
    }

    private static func number(after sep: Character, in line: String) -> Double? {
        guard let idx = line.firstIndex(of: sep) else { return nil }
        let rest = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
        let num = rest.split(separator: " ").first.map(String.init) ?? ""
        return Double(num.replacingOccurrences(of: ",", with: "."))
    }
}
