/// Compare candidates within the user's selected language. Track metadata
/// guides selection, while live renderer telemetry drives the playback badge.
public struct AudioTrackRank: Comparable, Sendable {
    private let tier: Int
    private let tieBreak: Int

    public init(codec: String?, isAtmos: Bool, channels: Int?, isDefault: Bool) {
        let name = codec?.lowercased() ?? ""
        switch name {
        case "truehd": tier = isAtmos ? 4 : 2
        case "eac3", "e-ac-3", "ec-3", "ddp": tier = isAtmos ? 3 : 1
        default: tier = 0
        }
        let count = channels ?? 2
        let surroundAC3 = (name == "ac3" || name == "ac-3") && count > 2
        tieBreak = count * 2 + (isDefault ? 3 : 0) + (surroundAC3 ? 5 : 0)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.tier, lhs.tieBreak) < (rhs.tier, rhs.tieBreak)
    }
}
