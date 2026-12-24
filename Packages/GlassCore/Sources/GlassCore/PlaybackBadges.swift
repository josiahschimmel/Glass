import Foundation

public enum PlaybackBadges {
    public struct Audio: Equatable, Sendable {
        /// The whole badge as one line ("TrueHD Atmos · 5.1.2"): the transport,
        /// the Info sheet and the on-screen badge's accessibility label.
        public let text: String
        public let isTrueHDAtmos: Bool
        public let isAtmos: Bool
        /// The codec alone ("TrueHD", "DD+"). The on-screen badge places the
        /// Atmos mark after it, in place of the word.
        public let codecText: String
        /// The channel layout ("5.1.2", "7.1"), or nil.
        public let layoutText: String?

        init(codec: String, layout: String?, isTrueHDAtmos: Bool = false, isAtmos: Bool = false) {
            codecText = codec
            layoutText = layout
            self.isTrueHDAtmos = isTrueHDAtmos
            self.isAtmos = isAtmos
            text = (isAtmos ? codec + " Atmos" : codec) + (layout.map { " · " + $0 } ?? "")
        }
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
            // The two beds Glass asks for (`AtmosLayout`); any other layout isn't ours.
            if delivery == "bridged", let bed = objectLayout.flatMap(AtmosLayout.init(rawValue:)) {
                return Audio(codec: "TrueHD", layout: bed.rawValue, isTrueHDAtmos: true, isAtmos: true)
            }
            name = "TrueHD"
        case "eac3", "e-ac-3", "ec-3", "ddp":
            if joc && delivery == "streamCopy" {
                return Audio(codec: "DD+", layout: nil, isAtmos: true)
            }
            name = "DD+"
        case "ac3", "ac-3": name = "AC-3"
        case "dca", "dts": name = "DTS"
        case let raw where raw.hasPrefix("pcm"): name = "PCM"
        default: name = codec.uppercased()
        }
        return Audio(codec: name, layout: channelLayout(layout, channels: channels))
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
