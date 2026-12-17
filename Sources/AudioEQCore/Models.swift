import Foundation

public enum FilterType: String, Codable, CaseIterable, Sendable {
    case peak, lowShelf, highShelf, lowPass, highPass

    public var label: String {
        switch self {
        case .peak: return "Peak"
        case .lowShelf: return "Low shelf"
        case .highShelf: return "High shelf"
        case .lowPass: return "Passe-bas"
        case .highPass: return "Passe-haut"
        }
    }

    public var hasGain: Bool { self == .peak || self == .lowShelf || self == .highShelf }
}

public struct EQBand: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var type: FilterType
    public var frequency: Double
    public var gain: Double
    public var q: Double
    public var enabled: Bool

    public init(id: UUID = UUID(), type: FilterType = .peak, frequency: Double, gain: Double = 0, q: Double = 1.0, enabled: Bool = true) {
        self.id = id
        self.type = type
        self.frequency = frequency
        self.gain = gain
        self.q = q
        self.enabled = enabled
    }
}

public struct EQProfile: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var preamp: Double
    public var bands: [EQBand]

    public init(id: UUID = UUID(), name: String, preamp: Double = 0, bands: [EQBand] = []) {
        self.id = id
        self.name = name
        self.preamp = preamp
        self.bands = bands
    }

    public static let maxBands = 16

    /// Fixed id so the flat profile survives reloads and can be the fallback.
    public static let flatID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    public static var flat: EQProfile { EQProfile(id: flatID, name: "Plat", bands: []) }

    public static var builtInPresets: [EQProfile] {
        [
            flat,
            EQProfile(name: "Basses +", preamp: -5, bands: [
                EQBand(type: .lowShelf, frequency: 105, gain: 6, q: 0.7),
                EQBand(type: .peak, frequency: 250, gain: -1, q: 1.0),
            ]),
            EQProfile(name: "Voix", preamp: -3, bands: [
                EQBand(type: .highPass, frequency: 90, q: 0.7),
                EQBand(type: .peak, frequency: 300, gain: -2, q: 1.0),
                EQBand(type: .peak, frequency: 2500, gain: 3, q: 1.0),
            ]),
            EQProfile(name: "Aigus −", bands: [
                EQBand(type: .highShelf, frequency: 6000, gain: -4, q: 0.7),
            ]),
        ]
    }
}

public struct DeviceSettings: Codable, Hashable, Sendable {
    public var name: String
    public var profileID: UUID?
    public var autoSwitchOutput: Bool
    public var autoSwitchInput: Bool
    public var micGainDB: Double
    public var hasOutput: Bool
    public var hasInput: Bool

    public init(name: String, profileID: UUID? = nil, autoSwitchOutput: Bool = true, autoSwitchInput: Bool = true,
                micGainDB: Double = 0, hasOutput: Bool = true, hasInput: Bool = false) {
        self.name = name
        self.profileID = profileID
        self.autoSwitchOutput = autoSwitchOutput
        self.autoSwitchInput = autoSwitchInput
        self.micGainDB = micGainDB
        self.hasOutput = hasOutput
        self.hasInput = hasInput
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        profileID = try c.decodeIfPresent(UUID.self, forKey: .profileID)
        autoSwitchOutput = try c.decodeIfPresent(Bool.self, forKey: .autoSwitchOutput) ?? true
        autoSwitchInput = try c.decodeIfPresent(Bool.self, forKey: .autoSwitchInput) ?? true
        micGainDB = try c.decodeIfPresent(Double.self, forKey: .micGainDB) ?? 0
        hasOutput = try c.decodeIfPresent(Bool.self, forKey: .hasOutput) ?? true
        hasInput = try c.decodeIfPresent(Bool.self, forKey: .hasInput) ?? false
    }
}

public struct AppConfig: Codable, Sendable {
    public var profiles: [EQProfile]
    public var devices: [String: DeviceSettings]
    public var eqEnabled: Bool
    public var defaultProfileID: UUID
    public var autoSwitchEnabled: Bool
    /// Real mic last routed through AudioEQ Mic, restored at launch.
    public var lastInputSourceUID: String?

    public init(profiles: [EQProfile] = EQProfile.builtInPresets, devices: [String: DeviceSettings] = [:],
                eqEnabled: Bool = true, defaultProfileID: UUID = EQProfile.flatID, autoSwitchEnabled: Bool = true,
                lastInputSourceUID: String? = nil) {
        self.profiles = profiles
        self.devices = devices
        self.eqEnabled = eqEnabled
        self.defaultProfileID = defaultProfileID
        self.autoSwitchEnabled = autoSwitchEnabled
        self.lastInputSourceUID = lastInputSourceUID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try c.decodeIfPresent([EQProfile].self, forKey: .profiles) ?? EQProfile.builtInPresets
        if !profiles.contains(where: { $0.id == EQProfile.flatID }) { profiles.insert(.flat, at: 0) }
        devices = try c.decodeIfPresent([String: DeviceSettings].self, forKey: .devices) ?? [:]
        eqEnabled = try c.decodeIfPresent(Bool.self, forKey: .eqEnabled) ?? true
        defaultProfileID = try c.decodeIfPresent(UUID.self, forKey: .defaultProfileID) ?? EQProfile.flatID
        autoSwitchEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSwitchEnabled) ?? true
        lastInputSourceUID = try c.decodeIfPresent(String.self, forKey: .lastInputSourceUID)
    }

    public func profile(id: UUID?) -> EQProfile? {
        guard let id else { return nil }
        return profiles.first { $0.id == id }
    }

    /// Profile for an output device key, falling back to the default profile, then flat.
    public func profile(forDevice key: String) -> EQProfile {
        profile(id: devices[key]?.profileID) ?? profile(id: defaultProfileID) ?? .flat
    }
}

public enum DeviceDiff {
    /// Keys present in `current` that were not in `previous`, in `current` order.
    public static func newlyAppeared(previous: Set<String>, current: [String]) -> [String] {
        current.filter { !previous.contains($0) }
    }
}
