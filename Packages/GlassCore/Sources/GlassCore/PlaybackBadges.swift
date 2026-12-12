import Foundation

/// What the player HUD needs in order to name the picture and the audio bed.
public struct PlaybackSignals: Equatable, Sendable {
    public var dynamicRange: String?
    public var isDolbyVision: Bool
    public var dvProfile: Int?
    public var convertedToProfile81: Bool
    public var audioCodec: String?
    public var atmos: Bool
    /// `streamCopy` (DD+ Atmos bitstream) or `bridged` (TrueHD rendered to 5.1.2 PCM / Dolby MAT).
    public var delivery: String?

    public init(dynamicRange: String? = nil, isDolbyVision: Bool = false, dvProfile: Int? = nil,
                convertedToProfile81: Bool = false, audioCodec: String? = nil, atmos: Bool = false,
                delivery: String? = nil) {
        self.dynamicRange = dynamicRange
        self.isDolbyVision = isDolbyVision
        self.dvProfile = dvProfile
        self.convertedToProfile81 = convertedToProfile81
        self.audioCodec = audioCodec
        self.atmos = atmos
        self.delivery = delivery
    }
}

public enum PlaybackBadges {
    public static func labels(_ signals: PlaybackSignals) -> [String] {
        var out: [String] = []
        out.append(contentsOf: picture(signals))
        out.append(contentsOf: audio(signals))
        return out
    }

    private static func picture(_ s: PlaybackSignals) -> [String] {
        let profile81 = s.convertedToProfile81 || s.dvProfile == 8
        if profile81 || s.isDolbyVision || s.dvProfile != nil {
            if profile81 { return ["DV Profile 8.1"] }
            if let profile = s.dvProfile { return ["DV Profile \(profile)"] }
            return ["Dolby Vision"]
        }
        switch s.dynamicRange {
        case "HDR10", "HDR10+", "HLG":
            return [s.dynamicRange].compactMap { $0 }
        default:
            return []
        }
    }

    private static func audio(_ s: PlaybackSignals) -> [String] {
        let codec = (s.audioCodec ?? "").lowercased()
        let truehd = codec.contains("truehd") || (s.atmos && s.delivery == "bridged")
        if truehd {
            var labels = ["TrueHD Atmos"]
            if s.delivery == "bridged" || s.delivery == nil {
                labels.append("Dolby MAT 5.1.2")
            }
            return labels
        }
        let eac3 = codec.contains("eac3") || codec.contains("e-ac") || codec.contains("ec-3") || codec.contains("ddp")
        if s.atmos && (s.delivery == "streamCopy" || eac3) {
            return ["DD+ Atmos"]
        }
        if s.atmos { return ["Dolby Atmos"] }
        return []
    }
}
