import Foundation

public enum PlaybackBadges {
    public struct Audio: Equatable, Sendable {
        public let text: String
        public let isTrueHDAtmos: Bool
        public let isAtmos: Bool
    }

    /// Use the served picture. A DV source can be playing its HDR base layer.
    public static func picture(dynamicRange: String?, profile: Int? = nil,
                               compatibilityID: Int? = nil, convertedTo81: Bool = false) -> String? {
        switch dynamicRange {
        case "Dolby Vision":
            if convertedTo81 || (profile == 8 && compatibilityID == 1) { return "DV Profile 8.1" }
            if let profile { return "DV Profile \(profile)" }
            return "Dolby Vision"
        case "HDR10", "HDR10+", "HLG": return dynamicRange
        default: return nil
        }
    }

    /// Identify the selected track. Only live renderer telemetry can identify the
    /// TrueHD object bed. Neither source metadata nor the bridge proves MAT reception.
    public static func audio(codec: String, layout: String? = nil, channels: Int = 0,
                             delivery: String, joc: Bool = false, objectLayout: String? = nil) -> Audio? {
        guard ["streamCopy", "bridged", "decoded", "playerManaged"].contains(delivery),
              !codec.isEmpty else { return nil }
        let name: String
        switch codec.lowercased() {
        case "truehd":
            if delivery == "bridged", objectLayout == "5.1.2" {
                return Audio(text: "TrueHD Atmos · 5.1.2", isTrueHDAtmos: true, isAtmos: true)
            }
            name = "TrueHD"
        case "eac3", "e-ac-3", "ec-3", "ddp":
            if joc && delivery == "streamCopy" {
                return Audio(text: "DD+ Atmos", isTrueHDAtmos: false, isAtmos: true)
            }
            name = "DD+"
        case "ac3", "ac-3": name = "AC-3"
        case "dca", "dts": name = "DTS"
        case let raw where raw.hasPrefix("pcm"): name = "PCM"
        default: name = codec.uppercased()
        }
        let detail = channelLayout(layout, channels: channels)
        return Audio(text: name + (detail.map { " · " + $0 } ?? ""), isTrueHDAtmos: false, isAtmos: false)
    }

    public static func channelLayout(_ layout: String?, channels: Int) -> String? {
        switch layout?.lowercased() {
        case "mono": return "1.0"
        case "stereo": return "2.0"
        case "5.1(side)": return "5.1"
        case nil, "", "unknown":
            // Six or eight channels alone do not establish an LFE or height layout.
            if channels == 1 { return "1.0" }
            if channels == 2 { return "2.0" }
            return channels > 0 ? "\(channels) ch" : nil
        default: return layout
        }
    }
}
