import Foundation

// MARK: - P1: credit chapters

/// Chapter titles that genuinely mean "the end credits start here".
///
/// The old test matched "end"/"ed" as prefixes and "ed " anywhere, so a
/// chapter past 60 % called "The Locked Door", "Edward" or "Endgame" counted
/// as credits: the title was marked watched there, and Up Next fired
/// mid-episode.
public enum ChapterNames {
    private static let creditPhrases: Set<String> = [
        "credits", "credit", "end credits", "end credit", "closing credits", "closing credit",
        "ending credits", "ending", "ending theme", "ending song", "end theme", "end song",
        "outro", "ed", "nced", "end", "the end", "closing", "closing theme",
    ]
    /// Scenes inside or after the credits are content, not the credits'
    /// start; opening credits are not the end.
    private static let notCredits: Set<String> = ["post", "mid", "after", "scene", "stinger", "tag", "opening"]

    public static func isCredits(_ title: String) -> Bool {
        let words = title.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        guard !words.isEmpty else { return false }
        if words.contains(where: notCredits.contains) { return false }
        // Drop a trailing number: "ED 2", "Ending 1", "Credits 01".
        var core = words
        if core.count > 1, core.last?.allSatisfy(\.isNumber) == true { core.removeLast() }
        let phrase = core.joined(separator: " ")
        if creditPhrases.contains(phrase) { return true }
        // Anime numbering glued on: "ED1", "NCED2".
        if let digits = phrase.firstIndex(where: \.isNumber),
           phrase[digits...].allSatisfy(\.isNumber),
           ["ed", "nced"].contains(String(phrase[..<digits])) {
            return true
        }
        // "Credits" or "Outro" as a whole word anywhere ("Main Credits",
        // "Outro: Song Title").
        return words.contains("credits") || words.contains("outro")
    }
}

// MARK: - P8: sidecar subtitle text

public enum SubtitleTextDecoder {
    /// UTF-8 (with or without a BOM), UTF-16 LE/BE (BOM, or the zero-byte
    /// pattern of plain-ASCII text without one), then Latin-1. UTF-16 files
    /// used to decode as UTF-8 full of NULs, never matched "-->", and showed
    /// nothing.
    public static func decode(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(4))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        if bytes.starts(with: [0xFF, 0xFE]) {
            return String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
        }
        if bytes.starts(with: [0xFE, 0xFF]) {
            return String(data: data.dropFirst(2), encoding: .utf16BigEndian)
        }
        if let endian = bomlessUTF16(data) {
            return String(data: data, encoding: endian)
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// Text that is mostly ASCII has a zero in every other byte as UTF-16.
    private static func bomlessUTF16(_ data: Data) -> String.Encoding? {
        let sample = [UInt8](data.prefix(512))
        guard sample.count >= 8 else { return nil }
        var evenZeros = 0, oddZeros = 0
        for (i, b) in sample.enumerated() where b == 0 {
            if i % 2 == 0 { evenZeros += 1 } else { oddZeros += 1 }
        }
        let half = sample.count / 2
        if oddZeros * 10 >= half * 7, evenZeros * 10 <= half { return .utf16LittleEndian }
        if evenZeros * 10 >= half * 7, oddZeros * 10 <= half { return .utf16BigEndian }
        return nil
    }
}

// MARK: - Hybrid cache: Range header

public enum ByteRangeRequest: Equatable, Sendable {
    /// `bytes=start-` or `bytes=start-end` (end inclusive).
    case from(start: Int64, endInclusive: Int64?)
    /// `bytes=-N`: the last N bytes.
    case suffix(length: Int64)

    /// The value after `bytes=`. Only the first range of a list is used.
    public static func parse(_ spec: Substring) -> ByteRangeRequest? {
        let first = spec.split(separator: ",", maxSplits: 1).first ?? spec
        let parts = first.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let lhs = parts[0].trimmingCharacters(in: .whitespaces)
        let rhs = parts[1].trimmingCharacters(in: .whitespaces)
        if lhs.isEmpty {
            // Suffix form. `Int64("")` used to fail here and the request fell
            // through to a whole-file 200 — the tail prefetch got the film.
            guard let n = Int64(rhs), n > 0 else { return nil }
            return .suffix(length: n)
        }
        guard let start = Int64(lhs), start >= 0 else { return nil }
        if rhs.isEmpty { return .from(start: start, endInclusive: nil) }
        guard let end = Int64(rhs), end >= start else { return nil }
        return .from(start: start, endInclusive: end)
    }

    /// Start and inclusive end once the file's length is known.
    public func resolved(total: Int64) -> (start: Int64, endInclusive: Int64?) {
        switch self {
        case .from(let start, let end):
            return (start, end)
        case .suffix(let length):
            return (max(0, total - length), total - 1)
        }
    }
}

/// The first chunks a playback reader is sent: small, then up to the steady
/// size, so the first bytes leave before a full 8 MB disk read.
public enum ServeChunkRamp {
    public static let first = 512 * 1024
    public static let second = 2 * 1_048_576

    public static func size(alreadySent: Int64, steady: Int) -> Int {
        if alreadySent < Int64(first) { return min(first, steady) }
        if alreadySent < Int64(first + second) { return min(second, steady) }
        return steady
    }
}

// MARK: - P2: a picked source that fails to open

public enum SourceSwitchFailure {
    public enum Outcome: Equatable, Sendable {
        /// Leave the link that is playing alone; say the pick didn't open.
        case keepCurrent
        /// The engine itself failed: move on to the next ranked link.
        case failOver
    }

    /// A source the viewer picked that fails to resolve is that source's
    /// problem: it is marked tried and the current link keeps playing. Before,
    /// the failure went through failover, which marked the CURRENT link tried
    /// and switched away from a stream that was playing fine.
    public static func outcome(isManualPick: Bool) -> Outcome {
        isManualPick ? .keepCurrent : .failOver
    }
}

// MARK: - Audio track at open

public enum AudioAtOpen {
    /// Handed to the engine before the load, so its single probe opens on
    /// the right language instead of opening on the container default and
    /// reloading. Settings language first, then this title's remembered one.
    public static func preferredLanguages(settings: String?, remembered: String?) -> [String] {
        var out: [String] = []
        for raw in [settings, remembered] {
            guard let value = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !value.isEmpty,
                  !out.contains(value) else { continue }
            out.append(value)
        }
        return out
    }

    /// After the load: the engine's own pick stands when it is one of the
    /// acceptable tracks (the language the policy would choose from) AND no
    /// track there has a better codec tier (`AudioTrackRank`: TrueHD Atmos >
    /// E-AC-3 Atmos > TrueHD > E-AC-3 > other). Channel counts and the default
    /// flag don't count: a 5.1 vs 7.1 of the same codec isn't worth a 1.2–1.4 s
    /// `select(audio:)` reload, but AC-3 over a DD+ Atmos track in the same
    /// language is. Otherwise `AudioTrackSelection` picks the best (and never
    /// overrides a manual choice).
    public static func keepsEnginePick<Track, ID: Equatable>(selected: Track?, pool: [Track], id: (Track) -> ID,
                                                             rank: (Track) -> AudioTrackRank) -> Bool {
        guard let selected else { return false }
        let selectedID = id(selected)
        guard pool.contains(where: { id($0) == selectedID }) else { return false }
        let bestTier = pool.map { rank($0).tier }.max() ?? 0
        return rank(selected).tier >= bestTier
    }
}
