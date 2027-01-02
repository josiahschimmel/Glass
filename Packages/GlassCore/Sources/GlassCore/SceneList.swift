import Foundation

public struct SceneList: Codable, Equatable, Sendable {
    public struct Scene: Codable, Equatable, Sendable, Identifiable {
        public var start: Double
        public var end: Double
        public var category: String
        public var channel: String?
        public var severity: String?
        public var comment: String?

        public var id: String { "\(start)-\(end)-\(category)-\(channel ?? "both")" }

        public init(start: Double, end: Double, category: String = "nudity",
                    channel: String? = "both", severity: String? = "high", comment: String? = nil) {
            self.start = start
            self.end = end
            self.category = category
            self.channel = channel
            self.severity = severity
            self.comment = comment
        }

        public var visual: Bool {
            channel != "audio" && Self.nudityCategories.contains(category)
        }

        public static let nudityCategories: Set<String> = [
            "nudity", "bareButtocks", "exposedGenitalia", "fullNudity", "toplessness"
        ]
    }

    public enum Invalid: Error, Equatable, LocalizedError {
        case format
        case timing
        case release

        public var errorDescription: String? {
            switch self {
            case .format: return "That file isn't a valid MovieContentFilter (.mcf) or Glass scene list."
            case .timing: return "The scene timestamps aren't valid for this title's duration."
            case .release: return "This scene list doesn't match the selected title or release."
            }
        }
    }

    public var version: Int = 1
    public var type: String
    public var titleID: String
    public var title: String?
    public var season: Int?
    public var episode: Int?
    public var episodeID: String?
    public var release: String
    public var filename: String?
    public var videoHash: String?
    public var videoSize: Int64?
    public var duration: Double
    public var offset: Double?
    public var metadata: [String: String]?
    public var scenes: [Scene] = []

    /// Stable key identifying this release-bound list in local storage.
    public var storageKey: String {
        let epPart = episodeID ?? (season.flatMap { s in episode.map { "s\(s)e\($0)" } } ?? "movie")
        let relPart = videoHash ?? filename ?? release
        return "\(type)|\(titleID)|\(epPart)|\(relPart)"
    }

    public init(titleID: String, title: String? = nil, duration: Double,
                filename: String?, videoHash: String?, videoSize: Int64?,
                season: Int? = nil, episode: Int? = nil, episodeID: String? = nil,
                release: String? = nil, scenes: [Scene] = [], offset: Double? = nil) {
        self.titleID = titleID
        self.title = title
        self.duration = duration
        self.filename = filename
        self.videoHash = videoHash
        self.videoSize = videoSize
        self.season = season
        self.episode = episode
        self.episodeID = episodeID
        self.type = (episodeID == nil && episode == nil) ? "movie" : "episode"
        self.release = release ?? filename ?? videoHash ?? ""
        self.scenes = scenes
        self.offset = offset
    }

    public var identifiable: Bool {
        guard duration.isFinite, duration > 0, duration <= 86_400, !titleID.isEmpty,
              !(filename ?? "").isEmpty || !(videoHash ?? "").isEmpty || !release.isEmpty else { return false }
        switch type {
        case "movie":
            return episode == nil && season == nil && episodeID == nil
        case "episode", "series":
            return !(episodeID ?? "").isEmpty || ((season ?? -1) >= 0 && (episode ?? 0) > 0)
        default:
            return false
        }
    }

    /// Strong release identity check. Title and runtime alone cannot identify a cut:
    /// at least one release signal (videoHash, filename, or confirmed release label) must match.
    public func matches(_ file: SceneList) -> Bool {
        guard identifiable, file.identifiable, titleID == file.titleID,
              (type == "movie") == (file.type == "movie"),
              abs(duration - file.duration) <= 1.5,
              season == nil || season == file.season,
              episode == nil || episode == file.episode,
              episodeID == nil || episodeID == file.episodeID else { return false }

        if let h1 = videoHash, !h1.isEmpty, let h2 = file.videoHash, !h2.isEmpty {
            guard h1 == h2 else { return false }
        } else if let h1 = videoHash, !h1.isEmpty, (file.videoHash ?? "").isEmpty {
            return false
        }

        if let s1 = videoSize, let s2 = file.videoSize {
            guard s1 == s2 else { return false }
        } else if videoSize != nil && file.videoSize == nil {
            return false
        }

        if let f1 = filename, !f1.isEmpty {
            guard f1 == file.filename else { return false }
        }

        // Must have at least one confirmed release identifier match.
        let matchedHash = (videoHash?.isEmpty == false) && videoHash == file.videoHash
        let matchedFile = (filename?.isEmpty == false) && filename == file.filename
        let matchedRelease = !release.isEmpty && release == file.release
        return matchedHash || matchedFile || matchedRelease
    }

    public func validate() throws {
        guard version == 1, identifiable, !release.isEmpty, (videoSize ?? 1) > 0 else {
            throw Invalid.release
        }
        let shift = offset ?? 0
        guard shift.isFinite, abs(shift) < duration, scenes.count <= 5000,
              scenes.contains(where: \.visual) else {
            throw Invalid.timing
        }
        for cue in scenes {
            guard cue.start.isFinite, cue.end.isFinite,
                  cue.start >= 0, cue.start < cue.end,
                  cue.start + shift >= 0, cue.end + shift <= duration + 0.01,
                  ["audio", "both", "video"].contains(cue.channel ?? "both"),
                  ["low", "medium", "high"].contains(cue.severity ?? "low") else {
                throw Invalid.timing
            }
        }
        if let metadata, let start = metadata["START"], let end = metadata["END"] {
            guard let a = Self.timestamp(start), let b = Self.timestamp(end),
                  a < b, a + shift >= 0, b + shift <= duration + 1 else {
                throw Invalid.timing
            }
        }
    }

    /// Parses a standalone Glass JSON export (for phone import without a pre-selected file):
    /// one scene list, or the array "Export All Lists" writes.
    public static func parseStandaloneJSON(_ input: String) throws -> [SceneList] {
        guard input.utf8.count <= 1_000_000 else { throw Invalid.format }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("WEBVTT") else { throw Invalid.format }
        let lists: [SceneList]
        do {
            let data = Data(trimmed.utf8)
            lists = trimmed.hasPrefix("[")
                ? try JSONDecoder().decode([SceneList].self, from: data)
                : [try JSONDecoder().decode(SceneList.self, from: data)]
        } catch {
            throw Invalid.format
        }
        guard !lists.isEmpty else { throw Invalid.format }
        for list in lists { try list.validate() }
        return lists
    }

    /// Parses either a Glass JSON or MovieContentFilter (`.mcf` 1.0.0 / 1.1.0) scene list
    /// and binds it to a confirmed release `file`.
    public static func parse(_ input: String, for file: SceneList) throws -> SceneList {
        guard input.utf8.count <= 1_000_000 else { throw Invalid.format }
        let text = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Invalid.format }

        if !text.hasPrefix("WEBVTT") {
            let list: SceneList
            do {
                list = try JSONDecoder().decode(SceneList.self, from: Data(text.utf8))
            } catch {
                throw Invalid.format
            }
            guard list.matches(file) else { throw Invalid.release }
            try list.validate()
            var bound = list
            bound.videoHash = file.videoHash ?? list.videoHash
            bound.videoSize = file.videoSize ?? list.videoSize
            bound.filename = file.filename ?? list.filename
            bound.episodeID = file.episodeID ?? list.episodeID
            bound.title = list.title ?? file.title
            return bound
        }

        var blocks = text.components(separatedBy: "\n\n")[...]
        guard let header = blocks.popFirst(),
              ["WEBVTT MovieContentFilter 1.0.0", "WEBVTT MovieContentFilter 1.1.0"].contains(header),
              var note = blocks.popFirst(), note.hasPrefix("NOTE\n") else {
            throw Invalid.format
        }
        var meta = ["format": header]
        if !note.hasPrefix("NOTE\nSTART ") {
            guard header.hasSuffix("1.1.0") else { throw Invalid.format }
            for line in note.split(separator: "\n").dropFirst() {
                let pair = line.split(separator: " ", maxSplits: 1).map(String.init)
                guard pair.count == 2, meta[pair[0]] == nil else { throw Invalid.format }
                meta[pair[0]] = pair[1]
            }
            guard let anchors = blocks.popFirst() else { throw Invalid.format }
            note = anchors
        }
        let anchors = note.components(separatedBy: "\n")
        guard anchors.count == 3, anchors[0] == "NOTE",
              anchors[1].hasPrefix("START "), anchors[2].hasPrefix("END ") else {
            throw Invalid.format
        }
        meta["START"] = String(anchors[1].dropFirst(6))
        meta["END"] = String(anchors[2].dropFirst(4))
        if let type = meta["TYPE"] {
            guard ["movie", "episode", "series"].contains(type),
                  (type == "movie") == (file.type == "movie") else {
                throw Invalid.release
            }
        }
        if let season = meta["SEASON"], Int(season) == nil || Int(season) != file.season {
            throw Invalid.release
        }
        if let episode = meta["EPISODE"], Int(episode) == nil || Int(episode) != file.episode {
            throw Invalid.release
        }
        if let imdb = meta["IMDB"], file.titleID.hasPrefix("tt"), file.type == "movie",
           !imdb.split(separator: "/").contains(Substring(file.titleID)) {
            throw Invalid.release
        }

        if let declared = meta["RELEASE"], let filename = file.filename,
           ["mkv", "mp4", "m4v", "avi", "ts"].contains((declared as NSString).pathExtension.lowercased()),
           declared != filename {
            throw Invalid.release
        }
        var list = file
        list.scenes = []
        list.metadata = meta
        // Without a file name or hash the release label is the only thing that can match playback.
        let labelOnly = (file.filename ?? "").isEmpty && (file.videoHash ?? "").isEmpty
        list.release = labelOnly ? file.release : (meta["RELEASE"] ?? file.release)
        if list.title == nil { list.title = meta["TITLE"] }
        for block in blocks where !block.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var lines = block.split(separator: "\n")[...]
            if lines.first?.contains("-->") == false { _ = lines.popFirst() }
            guard let timing = lines.popFirst(), !lines.isEmpty else { throw Invalid.format }
            let ends = timing.components(separatedBy: " --> ")
            guard ends.count == 2, let a = timestamp(ends[0]), let b = timestamp(ends[1]) else {
                throw Invalid.timing
            }
            for line in lines {
                let parts = line.components(separatedBy: " # ")
                let fields = parts[0].components(separatedBy: "=")
                guard (2...3).contains(fields.count), !fields[0].isEmpty,
                      list.scenes.count < 5000, !line.contains("-->") else {
                    throw Invalid.format
                }
                var scene = Scene(start: a, end: b, category: fields[0])
                scene.severity = fields[1]
                scene.channel = fields.count == 3 ? fields[2] : "both"
                if parts.count > 1 { scene.comment = parts.dropFirst().joined(separator: " # ") }
                list.scenes.append(scene)
            }
        }
        try list.validate()
        return list
    }

    public func exportJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Parses `HH:MM:SS.mmm`, `HH:MM:SS`, `MM:SS`, or plain seconds for manual TV entry.
    public static func parseFlexibleTime(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let secs = Double(trimmed), secs.isFinite, secs >= 0 { return secs }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let nums = parts.compactMap(Double.init)
        guard nums.count == parts.count, nums.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        if parts.count == 2 {
            guard nums[1] < 60 else { return nil }
            return nums[0] * 60 + nums[1]
        }
        guard nums[1] < 60, nums[2] < 60 else { return nil }
        return nums[0] * 3600 + nums[1] * 60 + nums[2]
    }

    public static func formatTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let whole = Int(min(clamped, 86_400))
        let h = whole / 3600
        let m = (whole % 3600) / 60
        let s = whole % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Applies offset, filters to visual nudity scenes, pads, and merges overlapping/adjacent scenes.
    public func visualIntervals(
        visualLead: Double = 0.50,
        visualTail: Double = 0.50,
        mergeGap: Double = 2.0
    ) -> [SceneInterval] {
        let shift = offset ?? 0
        let raw: [(start: Double, end: Double)] = scenes
            .filter(\.visual)
            .map { (start: max(0, $0.start + shift), end: max(0, $0.end + shift)) }
            .filter { $0.end > $0.start }
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }
        guard !raw.isEmpty else { return [] }

        var merged: [(rawStart: Double, rawEnd: Double, protStart: Double, protEnd: Double)] = []
        for item in raw {
            let pStart = max(0, item.start - visualLead)
            let pEnd = min(duration > 0 ? duration : item.end + visualTail, item.end + visualTail)
            if var last = merged.last, pStart - last.protEnd <= mergeGap {
                last.rawEnd = max(last.rawEnd, item.end)
                last.protEnd = max(last.protEnd, pEnd)
                merged[merged.count - 1] = last
            } else {
                merged.append((item.start, item.end, pStart, pEnd))
            }
        }
        return merged.enumerated().map { idx, item in
            SceneInterval(
                id: idx + 1,
                rawStart: item.rawStart,
                rawEnd: item.rawEnd,
                protectedStart: item.protStart,
                protectedEnd: item.protEnd
            )
        }
    }

    private static func timestamp(_ raw: String) -> Double? {
        guard raw.range(of: #"^[0-9]{2,}:[0-5][0-9]:[0-5][0-9]\.[0-9]{3}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return raw.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? .nan) }
    }
}
