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

    /// Auto, from the audio route: Atmos rendering → Atmos; HDMI (eARC) with
    /// six or more output channels → Surround; anything else (TV speakers,
    /// headphones, AirPods, two channels) → Stereo.
    public static func detectedAudio(renderingAtmos: Bool, isHDMI: Bool, maxChannels: Int) -> AudioTier {
        if renderingAtmos { return .atmos }
        if isHDMI && maxChannels >= 6 { return .surround }
        return .stereo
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

    /// "Auto: Atmos", or the fixed choice.
    public static func label(setting: AudioSystem, tier: AudioTier) -> String {
        setting == .auto ? "Auto: \(tier.label)" : tier.label
    }
}
