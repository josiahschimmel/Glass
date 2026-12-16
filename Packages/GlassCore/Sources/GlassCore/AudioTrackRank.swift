/// Compare candidates within the user's selected language. Track metadata
/// guides selection, while live renderer telemetry drives the playback badge.
public struct AudioTrackRank: Comparable, Sendable {
    /// Codec tier: TrueHD Atmos 4, E-AC-3 Atmos 3, TrueHD 2, E-AC-3 1, else 0.
    /// Internal so `AudioAtOpen` can compare tiers without the tie-breaks.
    let tier: Int
    private let tieBreak: Int
    fileprivate var isTrueHDAtmos: Bool { tier == 4 }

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

/// One automatic choice per engine, plus one opportunity for late TrueHD Atmos
/// metadata to improve it. A manual choice ends automatic selection immediately.
public struct AudioTrackSelection {
    private enum Phase { case initial, awaitingTrueHDAtmos, settled }
    private var phase = Phase.initial

    public init() {}

    public mutating func didSelectManually() { phase = .settled }

    public mutating func pick<Track>(from candidates: [Track], rank: (Track) -> AudioTrackRank) -> Track? {
        guard phase != .settled, let best = candidates.max(by: { rank($0) < rank($1) }) else { return nil }
        let confirmed = rank(best).isTrueHDAtmos
        guard phase == .initial || confirmed else { return nil }
        phase = confirmed ? .settled : .awaitingTrueHDAtmos
        return best
    }
}
