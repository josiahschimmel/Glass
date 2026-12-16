import Foundation

/// Settings → Audio system.
public enum AudioSystem: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, atmos, surround, stereo
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .auto: return "Auto"
        case .atmos: return "Atmos"
        case .surround: return "Surround"
        case .stereo: return "Stereo"
        }
    }
}

/// What the room can play, as source ranking sees it.
public enum AudioTier: String, Codable, Sendable {
    case atmos, surround, stereo
    public var label: String {
        switch self {
        case .atmos: return "Atmos"
        case .surround: return "Surround"
        case .stereo: return "Stereo"
        }
    }
}

/// The setup sources are ranked for: the audio tier and what the display can
/// show. `full` is the ordering Glass has always used.
public struct SetupProfile: Hashable, Sendable {
    public var audio: AudioTier
    public var supportsDolbyVision: Bool
    public var supportsHDR: Bool

    public init(audio: AudioTier, supportsDolbyVision: Bool, supportsHDR: Bool) {
        self.audio = audio
        self.supportsDolbyVision = supportsDolbyVision
        self.supportsHDR = supportsHDR
    }

    public static let full = SetupProfile(audio: .atmos, supportsDolbyVision: true, supportsHDR: true)

    /// Auto, from the audio route:
    /// - HDMI advertising more than 8 channels → Atmos. A sink that takes Dolby
    ///   MAT (Atmos over HDMI) advertises well past its speaker count: a Sonos
    ///   Arc over eARC reports 32. An LPCM-only sink tops out at 8 (7.1).
    /// - HDMI with 6 to 8 channels → Surround.
    /// - Anything else (TV speakers, AirPods, Bluetooth, two channels) → Stereo.
    /// `renderingAtmos` is an extra yes: AVAudioSession only reports `.dolbyAtmos`
    /// on CarPlay or AirPlay ports while AVPlayer plays, never on HDMI.
    public static func detectedAudio(renderingAtmos: Bool, isHDMI: Bool, maxChannels: Int) -> AudioTier {
        if renderingAtmos { return .atmos }
        guard isHDMI else { return .stereo }
        if maxChannels > 8 { return .atmos }
        if maxChannels >= 6 { return .surround }
        return .stereo
    }

    /// A short name for the output, from `AVAudioSession.Port` raw values.
    /// Port types only: device names (someone's AirPods) never appear.
    public static func routeKind(portTypes: [String]) -> String {
        let types = Set(portTypes)
        if types.contains("HDMIOutput") { return "HDMI" }
        if types.contains("AirPlay") { return "AirPlay" }
        if !types.isDisjoint(with: ["BluetoothA2DPOutput", "BluetoothLE", "BluetoothHFP"]) { return "Bluetooth" }
        if types.contains("USBAudio") { return "USB" }
        if types.contains("Headphones") { return "Headphones" }
        return types.isEmpty ? "No output" : "Built-in"
    }

    /// Why Auto chose its tier: "HDMI, 32 channels".
    public static func routeSummary(kind: String, maxChannels: Int) -> String {
        "\(kind), \(maxChannels) channel\(maxChannels == 1 ? "" : "s")"
    }

    /// The tier ranking uses. Auto before the first route read keeps Atmos
    /// (today's order) rather than guessing.
    public static func audio(setting: AudioSystem, detected: AudioTier?) -> AudioTier {
        switch setting {
        case .auto: return detected ?? .atmos
        case .atmos: return .atmos
        case .surround: return .surround
        case .stereo: return .stereo
        }
    }

    /// "Auto: Atmos (HDMI, 32 channels)", "Auto: Atmos" before the first read,
    /// or the fixed choice, which always wins.
    public static func label(setting: AudioSystem, tier: AudioTier, route: String? = nil) -> String {
        guard setting == .auto else { return tier.label }
        return route.map { "Auto: \(tier.label) (\($0))" } ?? "Auto: \(tier.label)"
    }
}
