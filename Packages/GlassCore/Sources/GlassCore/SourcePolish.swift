import Foundation

// MARK: - Subtitle dedupe

/// Add-on subtitles arrive from more than one source for the same file:
/// Glass always installs OpenSubtitles v3, and the AIOStreams manifest serves
/// OpenSubtitles too, under its own URLs. Two rows are the same subtitle when
/// their language matches and their release is the same: the same URL, the
/// same label, or the same OpenSubtitles file number. The first row wins, so
/// pass the rows in add-on order.
public enum SubtitleDedupe {
    public static func unique<T>(_ items: [T], lang: (T) -> String, id: (T) -> String,
                                 url: (T) -> String, label: (T) -> String? = { _ in nil }) -> [T] {
        var seen = Set<String>()
        var out: [T] = []
        for item in items {
            let language = normalizedLanguage(lang(item))
            let keys = releaseKeys(id: id(item), url: url(item), label: label(item)).map { language + "|" + $0 }
            guard !keys.contains(where: seen.contains) else { continue }
            keys.forEach { seen.insert($0) }
            out.append(item)
        }
        return out
    }

    /// "en", "eng", "English", "en-US" are one language.
    static func normalizedLanguage(_ tag: String) -> String {
        EnglishSubtitles.isEnglish(tag) ? "en" : tag.trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func releaseKeys(id: String, url: String, label: String?) -> [String] {
        var keys: [String] = []
        let trimmedURL = url.trimmingCharacters(in: .whitespaces)
        if !trimmedURL.isEmpty { keys.append("u:" + trimmedURL) }
        if let label, let name = normalizedRelease(label), name.count >= 4 { keys.append("l:" + name) }
        if let number = fileNumber(id) ?? fileNumber(lastPathNumber(trimmedURL)) { keys.append("n:" + number) }
        return keys
    }

    /// Lowercased letters and digits only, file extension dropped:
    /// "Movie.2019.1080p.BluRay.x264-GRP.srt" → "movie20191080pblurayx264grp".
    static func normalizedRelease(_ label: String) -> String? {
        var text = label.lowercased().trimmingCharacters(in: .whitespaces)
        for ext in [".srt", ".vtt", ".ass", ".ssa", ".sub", ".zip", ".gz"] where text.hasSuffix(ext) {
            text.removeLast(ext.count)
        }
        let kept = text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return kept.isEmpty ? nil : String(String.UnicodeScalarView(kept))
    }

    /// An OpenSubtitles file number: five or more digits, alone or at the end
    /// of an id such as "opensubtitles:1954321".
    static func fileNumber(_ text: String?) -> String? {
        guard let text else { return nil }
        let digits = String(text.reversed().prefix { $0.isNumber }.reversed())
        return digits.count >= 5 ? digits : nil
    }

    /// The last path segment that is a number, ignoring an extension:
    /// ".../src-api/file/1954321" or ".../1954321.srt".
    static func lastPathNumber(_ url: String) -> String? {
        let path = url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? url
        for segment in path.split(separator: "/").reversed() {
            let stem = segment.split(separator: ".").first.map(String.init) ?? String(segment)
            if stem.count >= 5, stem.allSatisfy(\.isNumber) { return stem }
        }
        return nil
    }
}

// MARK: - Log secrets

/// Pieces of a stream, playback or manifest URL that must never appear in a
/// log line, for `EngineLog.registerSecret`. The engine already removes whole
/// URLs it recognises; this covers the parts it may print on their own: the
/// path after the host, an AIOStreams `/stremio/<uuid>/<config>` pair, and any
/// long path segment or query value (debrid keys travel as base64 in the path).
public enum LogSecrets {
    public static let minimumFragment = 32

    public static func fragments(of urlString: String) -> [String] {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return [] }
        var out: [String] = [trimmed]
        guard let components = URLComponents(string: trimmed) else {
            return unique(out + longPieces(trimmed))
        }
        let path = components.percentEncodedPath
        if path.count > 1 {
            var tail = path
            if let query = components.percentEncodedQuery { tail += "?" + query }
            if tail.count >= 8 { out.append(tail) }
        }
        let segments = path.split(separator: "/").map(String.init)
        for (index, segment) in segments.enumerated() {
            let decoded = segment.removingPercentEncoding ?? segment
            if segment.count >= minimumFragment { out.append(segment) }
            if decoded != segment, decoded.count >= minimumFragment { out.append(decoded) }
            // AIOStreams: /stremio/<uuid>/<encrypted config>/... — the uuid
            // alone opens the user's setup.
            if segment.lowercased() == "stremio", index + 1 < segments.count {
                let next = segments[index + 1]
                if next.count >= 8 { out.append(next) }
                if index + 2 < segments.count, segments[index + 2].count >= 8 { out.append(segments[index + 2]) }
            }
        }
        for item in components.percentEncodedQueryItems ?? [] {
            if let value = item.value, value.count >= minimumFragment { out.append(value) }
        }
        return unique(out)
    }

    private static func longPieces(_ text: String) -> [String] {
        text.split(whereSeparator: { "/?&=#".contains($0) }).map(String.init).filter { $0.count >= minimumFragment }
    }

    private static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}

// MARK: - Episode numbering

/// Stream add-ons answer `tt…:season:episode` in the META ADD-ON's numbering
/// (Cinemeta, which follows IMDb). TMDB numbers some seasons differently: a
/// double episode such as The Office S7 "Classy Christmas" is one episode on
/// one side and two on the other, so everything after it is off by one. A
/// TMDB season/episode pair must never be glued to an IMDb id. A TMDB-numbered
/// episode becomes an IMDb-keyed one only through the meta add-on's own list,
/// matched by air date and title, never by number.
public enum EpisodeNumbering {
    public struct Episode: Sendable {
        public var id: String
        public var season: Int?
        public var episode: Int?
        public var released: Date?
        public var title: String

        public init(id: String, season: Int?, episode: Int?, released: Date?, title: String) {
            self.id = id
            self.season = season
            self.episode = episode
            self.released = released
            self.title = title
        }
    }

    /// The meta add-on's episode id for a TMDB-numbered episode, or nil when
    /// the match isn't certain (then the caller keeps the `tmdb:` id).
    public static func metaVideoID(for tmdb: Episode, in meta: [Episode]) -> String? {
        let candidates = meta.filter { !$0.id.hasPrefix("tmdb:") && ($0.season ?? -1) > 0 }
        let title = normalizedTitle(tmdb.title)
        let sameDay = tmdb.released.map { day in candidates.filter { $0.released.map { sameDate($0, day) } ?? false } } ?? []
        if !title.isEmpty, let hit = sameDay.first(where: { normalizedTitle($0.title) == title }) { return hit.id }
        if sameDay.count == 1 { return sameDay[0].id }
        if !title.isEmpty, !isGeneric(title) {
            let named = candidates.filter { normalizedTitle($0.title) == title }
            if named.count == 1 { return named[0].id }
        }
        return nil
    }

    /// True for ids made of a TMDB show id and TMDB numbering.
    public static func isTMDBNumbered(_ videoID: String) -> Bool { videoID.hasPrefix("tmdb:") }

    /// Each meta video id paired with the TMDB-numbered episode (TMDB, or
    /// Trakt, which numbers like TMDB) it certainly is: `metaVideoID`'s rule,
    /// and a TMDB-numbered meta video pairs by its numbers. A meta id that
    /// two episodes claim pairs with neither. Keys are meta video ids, values
    /// the TMDB-side `Episode.id`s.
    public static func pairs(tmdb: [Episode], meta: [Episode]) -> [String: String] {
        var claims: [String: [String]] = [:]
        for t in tmdb {
            let direct = meta.first { isTMDBNumbered($0.id) && $0.season == t.season && $0.episode == t.episode }
            if let hit = direct?.id ?? metaVideoID(for: t, in: meta) {
                claims[hit, default: []].append(t.id)
            }
        }
        return claims.compactMapValues { $0.count == 1 ? $0[0] : nil }
    }

    static func normalizedTitle(_ title: String) -> String {
        let kept = title.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(kept))
    }

    /// "Episode 3", "Pilot"-style placeholders repeat across shows and seasons.
    static func isGeneric(_ normalized: String) -> Bool {
        normalized.hasPrefix("episode") || normalized.hasPrefix("chapter") || normalized.count < 4
    }

    /// TMDB gives a calendar date; Cinemeta gives the US air time in UTC,
    /// which can fall on the next day.
    private static func sameDate(_ a: Date, _ b: Date) -> Bool {
        abs(a.timeIntervalSince(b)) <= 36 * 3600
    }
}

/// One show's Trakt episode numbers mapped to the meta add-on's video ids
/// (`EpisodeNumbering.pairs`), kept between syncs. Only the episodes whose id
/// is not simply `show:S:E` are stored, so a show that numbers like the meta
/// add-on costs a few bytes.
public struct TrackerEpisodeMap: Codable, Equatable, Sendable {
    public static let maxAge: TimeInterval = 7 * 24 * 3600

    public var savedAt: Date
    /// Season → highest Trakt episode number that was looked at.
    public var covered: [Int: Int]
    /// "S:E" → meta video id, or "" when the match isn't certain.
    public var exceptions: [String: String]

    /// `tracker` ids are "S:E" in the tracker's (TMDB) numbering.
    public init(show: String, tracker: [EpisodeNumbering.Episode], meta: [EpisodeNumbering.Episode], now: Date) {
        savedAt = now
        covered = [:]
        exceptions = [:]
        let paired = EpisodeNumbering.pairs(tmdb: tracker, meta: meta)
        var byTracker: [String: String] = [:]
        for (metaID, trackerID) in paired { byTracker[trackerID] = metaID }
        for t in tracker {
            guard let season = t.season, let episode = t.episode, season > 0 else { continue }
            covered[season] = max(covered[season] ?? 0, episode)
            let found = byTracker[t.id]
            if found != "\(show):\(season):\(episode)" { exceptions[t.id] = found ?? "" }
        }
    }

    public func isFresh(now: Date) -> Bool { now.timeIntervalSince(savedAt) < Self.maxAge }

    public func covers(season: Int, episode: Int) -> Bool { (covered[season] ?? 0) >= episode }

    /// The meta video id for a Trakt episode this map covers; nil when it
    /// isn't certain (then the row stays out of `show:S:E`).
    public func videoID(show: String, season: Int, episode: Int) -> String? {
        guard covers(season: season, episode: episode) else { return nil }
        guard let exception = exceptions["\(season):\(episode)"] else { return "\(show):\(season):\(episode)" }
        return exception.isEmpty ? nil : exception
    }

    /// The Trakt numbers for a meta video id of this show, for removals.
    public func trackerNumbers(show: String, videoID: String) -> (season: Int, episode: Int)? {
        if let key = exceptions.first(where: { $0.value == videoID })?.key {
            return Self.numbers(key)
        }
        let prefix = "\(show):"
        guard videoID.hasPrefix(prefix), let numbers = Self.numbers(String(videoID.dropFirst(prefix.count))),
              exceptions["\(numbers.season):\(numbers.episode)"] == nil else { return nil }
        return numbers
    }

    private static func numbers(_ key: String) -> (season: Int, episode: Int)? {
        let parts = key.split(separator: ":")
        guard parts.count == 2, let s = Int(parts[0]), let e = Int(parts[1]) else { return nil }
        return (s, e)
    }
}
