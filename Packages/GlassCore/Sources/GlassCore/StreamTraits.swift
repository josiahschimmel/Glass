import Foundation

/// Immutable results for one release. Keep the scoring tier separate from the
/// label shown to the viewer (for example, 1080i is graded in the 1080p tier).
public struct StreamTraits: Hashable, Sendable {
    public let resolution: String?
    public let resolutionTag: String?
    public let isCached: Bool
    public let isMarkedUncached: Bool
    public let debridShort: String?
    public let isDolbyVision: Bool
    public let isHDR10Plus: Bool
    public let isHDR: Bool
    /// HDR10 or HDR10+ named, so the file has a base a non-DV panel shows.
    public let hasHDRBase: Bool
    public let hasAtmos: Bool
    public let isAV1: Bool
    public let isHEVC: Bool
    public let isAVC: Bool
    public let sizeBytes: Int64?
    public let seeders: Int?
    public let hasDDP: Bool
    public let hasTrueHD: Bool
    public let hasDTS: Bool
    public let releaseScore: Int
    public let isCam: Bool

    // These patterns are app constants. Never compile provider-supplied text here.
    private enum Pattern {
        static let wrap = compile(#"(?<=[A-Za-z0-9])-\n(?=[A-Za-z0-9])"#)
        static let cached = compile(#"\b(rd|pm|tb|ad|dl|ed|oc)\+"#)
        static let downloading = compile(#"\[(rd|pm|tb|ad) download\]"#)
        static let dv = compile(#"\b(dv|dovi|dolby[ .]?vision)\b"#)
        static let hdr = compile(#"\bhdr(10)?\b"#)
        static let atmos = compile(#"atmos(?!phere)"#)
        static let av1 = compile(#"\bav1\b"#)
        static let hevc = compile(#"\b(hevc|x265|h\.?265)\b"#)
        static let avc = compile(#"\b(avc|x264|h\.?264)\b"#)
        static let ddp = compile(#"(ddp|dd\+|e-?ac-?3|eac3)"#)
        static let dts = compile(#"\bdts"#)
        static let cam = compile(#"\b(cam|camrip|hdcam|ts|telesync|hdts|telecine|tc)\b"#)
        static let bluRay = compile(#"(blu-?ray|bdrip|brrip)"#)
        static let webDL = compile(#"web-?dl"#)
        static let webRip = compile(#"web-?rip"#)
        static let uhd = compile(#"(2160p|\b4k\b)"#)
        /// "UHD" alone is weaker than an explicit resolution: "1080p.UHD.BluRay"
        /// is a 1080p encode of a UHD disc.
        static let uhdWord = compile(#"\buhd\b"#)
        static let explicitHD = compile(#"(?<![0-9])(1440p|1080p|1080i|720p)\b"#)
        /// 1440p, which AIOStreams prints as "1440P", and "2K".
        static let qhd = compile(#"((?<![0-9])1440p\b|\b2k\b)"#)
        static let fhd = compile(#"\bfhd\b"#)
        static let lowResolution = compile(#"(480p|576p|\bsd\b)"#)
        static let dvd = compile(#"\b(dvd ?rip|dvd5|dvd9|dvd)\b"#)
        static let sd = compile(#"\bsd\b"#)
        // Keep a leading minus for validation, but allow filename separators like "Movie-2GB".
        static let size = compile(#"((?:(?<!\w)-)?\d+(?:[.,]\d+)?)\s*(TB|GB|MB|GiB|MiB|TiB)"#, options: .caseInsensitive)
        static let seeders = compile(#"👤\s*(\d+)"#)

        // The first matching rule wins even when it occurs later in the text.
        static let tags = ["1440p", "1080p", "1080i", "720p", "576p", "576i", "540p", "480p", "480i", "360p", "240p"]
            .map { ($0, compile("(?<![0-9])\($0)\\b")) }
        static let providers = [
            ("rd", "RD"), ("real-debrid", "RD"), ("realdebrid", "RD"), ("pm", "PM"),
            ("premiumize", "PM"), ("tb", "TB"), ("torbox", "TB"), ("ad", "AD"), ("alldebrid", "AD")
        ].map { (needle, short) in
            (short, compile("(^|[\\[\\s(])\(needle)(\\+|\\]|\\s|$| download)"))
        }

        private static func compile(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: options)
        }
    }

    public static func unwrapped(_ text: String) -> String {
        guard text.contains("-\n") else { return text }
        return Pattern.wrap.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: text.utf16.count),
                                                     withTemplate: "")
    }

    /// allText contains the name, title, description and filename in wire order.
    /// Provider markers use the name alone.
    public init(allText: String, name: String?, videoSize: Int64? = nil) {
        let text = Self.unwrapped(allText)
        let lower = text.lowercased()
        let nameLower = (name ?? "").lowercased()
        let fullRange = NSRange(location: 0, length: lower.utf16.count)
        let nameRange = NSRange(location: 0, length: nameLower.utf16.count)
        let originalRange = NSRange(location: 0, length: text.utf16.count)
        func matches(_ regex: NSRegularExpression) -> Bool {
            regex.firstMatch(in: lower, range: fullRange) != nil
        }
        func nameMatches(_ regex: NSRegularExpression) -> Bool {
            regex.firstMatch(in: nameLower, range: nameRange) != nil
        }

        if matches(Pattern.uhd) || (matches(Pattern.uhdWord) && !matches(Pattern.explicitHD)) {
            resolution = "2160p"
            resolutionTag = "4K"
        } else {
            let fhd = matches(Pattern.fhd)
            let qhd = matches(Pattern.qhd)
            if qhd { resolution = "1440p" }
            else if lower.contains("1080p") || lower.contains("1080i") || fhd { resolution = "1080p" }
            else if lower.contains("720p") { resolution = "720p" }
            else if matches(Pattern.lowResolution) { resolution = "480p" }
            else { resolution = nil }

            if let tag = Pattern.tags.first(where: { matches($0.1) }) { resolutionTag = tag.0 }
            else if qhd { resolutionTag = "1440p" }
            else if fhd { resolutionTag = "1080p" }
            else if matches(Pattern.dvd) { resolutionTag = "480p" }
            else if matches(Pattern.sd) { resolutionTag = "SD" }
            else { resolutionTag = nil }
        }

        isCached = lower.contains("⚡") || nameLower.contains("+]") || nameLower.contains("[rd+") || nameLower.contains("instant")
            || nameMatches(Pattern.cached) || lower.contains("[cached]")
        isMarkedUncached = lower.contains("⏳") || nameLower.contains("download]") || lower.contains("uncached")
            || nameMatches(Pattern.downloading)
        debridShort = Pattern.providers.first { nameMatches($0.1) }?.0
        let dv = matches(Pattern.dv)
        isDolbyVision = dv
        isHDR10Plus = lower.contains("hdr10+") || lower.contains("hdr10plus")
        hasHDRBase = isHDR10Plus || matches(Pattern.hdr)
        isHDR = hasHDRBase || dv
        hasAtmos = matches(Pattern.atmos)
        isAV1 = matches(Pattern.av1)
        isHEVC = matches(Pattern.hevc)
        isAVC = matches(Pattern.avc)
        hasDDP = matches(Pattern.ddp)
        hasTrueHD = lower.contains("truehd")
        hasDTS = matches(Pattern.dts)
        if let videoSize {
            sizeBytes = videoSize >= 0 ? videoSize : nil
        } else {
            sizeBytes = Self.size(in: text, range: originalRange)
        }
        if let match = Pattern.seeders.firstMatch(in: text, range: originalRange),
           let digits = Range(match.range(at: 1), in: text) {
            seeders = Int(text[digits])
        } else {
            seeders = nil
        }
        isCam = matches(Pattern.cam)
        if lower.contains("remux") { releaseScore = 140 }
        else if matches(Pattern.bluRay) { releaseScore = 120 }
        else if matches(Pattern.webDL) { releaseScore = 110 }
        else if matches(Pattern.webRip) { releaseScore = 90 }
        else if lower.contains("hdtv") { releaseScore = 60 }
        else if lower.contains("dvdrip") { releaseScore = 40 }
        else { releaseScore = 0 }
    }

    private static func size(in text: String, range: NSRange) -> Int64? {
        guard let result = Pattern.size.firstMatch(in: text, range: range),
              let r = Range(result.range, in: text) else { return nil }
        let match = String(text[r])
        let scanner = Scanner(string: match.replacingOccurrences(of: ",", with: "."))
        guard let n = scanner.scanDouble() else { return nil }
        let unit = match.uppercased()
        let mult: Double = unit.contains("T") ? 1_099_511_627_776 : unit.contains("G") ? 1_073_741_824 : 1_048_576
        return byteCount(n * mult)
    }

    /// Only inputs understood by StreamResolver count. An add-on's externalUrl
    /// can neither qualify a stream nor disqualify an otherwise playable one.
    public static func hasPlaybackTarget(url: String?, infoHash: String?, ytId: String?) -> Bool {
        func present(_ value: String?) -> Bool {
            value?.contains(where: { !$0.isWhitespace }) == true
        }
        return present(url) || present(infoHash) || present(ytId)
    }

    /// Provider hints and scaled size labels both arrive as doubles. Preserve
    /// the original truncation of fractional bytes before checking the range.
    public static func byteCount(_ bytes: Double) -> Int64? {
        guard bytes.isFinite, bytes >= 0 else { return nil }
        return Int64(exactly: bytes.rounded(.towardZero))
    }

    /// `setup` (Settings → Audio system and the display): `.full` is the
    /// order Glass has always used.
    public func sourceScore(isLowPower: Bool, setup: SetupProfile = .full) -> Int {
        var s = 0
        if isCached { s += 1000 }
        s += releaseScore
        if isCam { s -= 400 }
        if isLowPower {
            if isAV1 { s -= 300 } else if isHEVC { s -= 120 } else if isAVC { s += 40 }
        } else {
            if isAV1 { s -= 150 } else if isHEVC { s += 40 } else if isAVC { s += 15 }
        }
        switch (setup.supportsHDR, setup.supportsDolbyVision) {
        case (true, true):
            if isDolbyVision { s += 35 }
            if isHDR10Plus { s += 30 } else if isHDR { s += 25 }
        case (true, false):
            // A DV-only file (no HDR10 base named) sinks below HDR10 copies.
            if isHDR10Plus { s += 30 } else if hasHDRBase { s += 25 } else if isDolbyVision { s -= 40 }
        case (false, _):
            // An SDR panel: SDR copies rank up.
            if !isHDR { s += 30 }
        }
        switch setup.audio {
        case .atmos:
            s += audioScore
            if hasDTS && !hasTrueHD && !hasDDP { s += Self.dtsScore }
        case .surround:
            s += surroundAudioScore
        case .stereo:
            break   // every format downmixes to two channels alike
        }
        if !isCached, let seeds = seeders {
            if seeds == 0 { s -= 300 } else if seeds >= 20 { s += 20 } else if seeds >= 5 { s += 10 }
        }
        if let size = sizeBytes, let res = resolution {
            let gb = Double(size) / 1_073_741_824
            let range: ClosedRange<Double>
            switch res {
            // 70, not 60: remuxes up to the 65 GB AIOStreams cap are normal.
            case "2160p": range = 8...70
            case "1440p": range = 3...25
            case "1080p": range = 2...15
            case "720p": range = 0.7...6
            default: range = 0.2...3
            }
            if setup.audio == .stereo {
                s += Self.stereoSizeScore(gb: gb, band: range)
            } else if range.contains(gb) { s += 30 } else if gb > range.upperBound { s += 10 } else if gb < range.lowerBound / 2 { s -= 25 }
        }
        return s
    }

    /// Surround: TrueHD and E-AC-3 multichannel above stereo formats, with
    /// no Atmos bonus.
    public var surroundAudioScore: Int {
        if hasTrueHD { return 20 }
        if hasDDP || hasAtmos { return 10 }
        if hasDTS { return Self.dtsScore }
        return 0
    }

    /// Stereo: within a resolution the smaller file starts sooner. 30 at or
    /// under the band's floor down to 10 at its ceiling, nothing above it,
    /// capped at the 30 the band gives today; a file under half the floor is
    /// still suspect.
    static func stereoSizeScore(gb: Double, band: ClosedRange<Double>) -> Int {
        if gb < band.lowerBound / 2 { return -25 }
        if gb > band.upperBound { return 0 }
        let span = band.upperBound - band.lowerBound
        let fraction = span > 0 ? min(max((gb - band.lowerBound) / span, 0), 1) : 0
        return 30 - Int((20 * fraction).rounded())
    }

    /// The audio part of `sourceScore`, in `AudioTrackRank`'s order:
    /// TrueHD Atmos > E-AC-3 Atmos > TrueHD > E-AC-3 > everything else.
    /// DTS sits below E-AC-3: the Arc can't take it, so Glass converts it.
    /// Atmos belongs to TrueHD when the release names TrueHD, else to E-AC-3;
    /// "Atmos" with neither codec named sits between E-AC-3 Atmos and TrueHD.
    public var audioScore: Int {
        if hasAtmos {
            if hasTrueHD { return 40 }
            if hasDDP { return 30 }
            return 25
        }
        if hasTrueHD { return 20 }
        if hasDDP { return 10 }
        return 0
    }

    /// DTS-only audio (DTS, DTS-HD MA, DTS:X): above plain AAC/AC-3, below E-AC-3.
    static let dtsScore = 5
}

extension StreamTraits {
    public static func resolutionValue(_ r: String?) -> Int {
        switch r {
        case "2160p": return 2160
        case "1440p": return 1440
        case "1080p": return 1080
        case "720p": return 720
        case "480p": return 480
        default: return 0
        }
    }

    /// Uncached for failover and the next-episode pick: a torrent with no
    /// debrid cache hit, or any link its add-on marks as still downloading.
    public func isUncached(isTorrent: Bool) -> Bool {
        isMarkedUncached || (isTorrent && !isCached)
    }

    /// Keep untagged releases when a minimum resolution is configured.
    /// `minimumSizeBytes` comes from `LinkSizeFloor` (runtime-scaled); the
    /// default is the old flat 250 MB, which hid real 20–25 minute episodes.
    public func passesLinkFilters(isTorrent: Bool, minimumResolution: String?, hideAV1: Bool,
                                  hdrOnly: Bool, dolbyVisionOnly: Bool, cachedOnly: Bool,
                                  minimumSizeBytes: Int64 = LinkSizeFloor.defaultBytes) -> Bool {
        if let sizeBytes, sizeBytes > 0, sizeBytes < minimumSizeBytes { return false }
        if let minimumResolution, let resolution,
           Self.resolutionValue(resolution) < Self.resolutionValue(minimumResolution) { return false }
        if hideAV1 && isAV1 { return false }
        if hdrOnly && !isHDR { return false }
        if dolbyVisionOnly && !isDolbyVision { return false }
        return !(cachedOnly && isTorrent && !isCached)
    }
}

/// Supply the add-on rank to use provider order instead of Glass's score.
/// Read the selected key once per entry, and break ties by input position.
public struct SourceRanking<Entry> {
    private let key: KeyPath<Entry, Int>
    private let ascending: Bool
    private typealias RankedIndex = (index: Int, value: Int)

    public init(score: KeyPath<Entry, Int>, addonRank: KeyPath<Entry, Int>? = nil) {
        key = addonRank ?? score
        ascending = addonRank != nil
    }

    private func precedes(_ lhs: RankedIndex, _ rhs: RankedIndex) -> Bool {
        if lhs.value == rhs.value { return lhs.index < rhs.index }
        return ascending ? lhs.value < rhs.value : lhs.value > rhs.value
    }

    public func ordered(_ entries: [Entry]) -> [Entry] {
        let keys = entries.indices.map { (index: $0, value: entries[$0][keyPath: key]) }
        return keys.sorted(by: precedes).map { entries[$0.index] }
    }

    public func best(_ entries: [Entry]) -> Entry? {
        let keys = entries.indices.lazy.map { (index: $0, value: entries[$0][keyPath: key]) }
        return keys.min(by: precedes).map { entries[$0.index] }
    }

    /// Keep the Detail preview linear, with room for only three candidates.
    public func preview(_ entries: [Entry]) -> [Entry] {
        var best: [RankedIndex] = []
        for index in entries.indices {
            let candidate = (index: index, value: entries[index][keyPath: key])
            let slot = best.firstIndex { precedes(candidate, $0) } ?? best.count
            guard slot < 3 else { continue }
            if best.count == 3 { best.removeLast() }
            best.insert(candidate, at: slot)
        }
        return best.map { entries[$0.index] }
    }
}

extension SourceRanking where Entry: Identifiable {
    /// Four groups of ready links followed by the same four groups of uncached torrents.
    /// With no known resolution to match, only provider affinity affects the group.
    public func failover(after current: Entry, in entries: [Entry], addon: KeyPath<Entry, String>,
                         resolution: KeyPath<Entry, String?>, isUncachedTorrent: (Entry) -> Bool,
                         excluding: (Entry) -> Bool) -> [Entry] {
        let provider = current[keyPath: addon]
        let quality = current[keyPath: resolution]
        var groups = Array(repeating: [Entry](), count: 8)
        for entry in entries where entry.id != current.id && !excluding(entry) {
            let sameAddon = entry[keyPath: addon] == provider
            let sameResolution = quality != nil && entry[keyPath: resolution] == quality
            let group = (isUncachedTorrent(entry) ? 4 : 0) + (sameAddon ? 0 : 2) + (sameResolution ? 0 : 1)
            groups[group].append(entry)
        }
        return groups.flatMap { ordered($0) }
    }
}

/// The smallest file the link filters keep. A flat 250 MB hid real 20–25
/// minute episodes, and with every link hidden Sources was blank. The floor
/// now follows the runtime: about 2 MB a minute, never under 40 MB, never
/// over the old 250 MB.
public enum LinkSizeFloor {
    public static let defaultBytes: Int64 = 250 * 1_048_576
    static let bytesPerMinute: Int64 = 2 * 1_048_576
    static let lowestBytes: Int64 = 40 * 1_048_576
    /// An episode whose runtime is unknown: short shows are common, and a
    /// sample file is still far smaller.
    static let unknownEpisodeBytes: Int64 = 50 * 1_048_576

    public static func minimumBytes(runtimeMinutes: Int?, isEpisode: Bool) -> Int64 {
        if let runtimeMinutes, runtimeMinutes > 0 {
            return min(defaultBytes, max(lowestBytes, Int64(runtimeMinutes) * bytesPerMinute))
        }
        return isEpisode ? unknownEpisodeBytes : defaultBytes
    }

    /// Minutes from add-on runtime text: "45 min", "2h 10min", "1h", "1 h 5 m", "120".
    public static func runtimeMinutes(_ text: String?) -> Int? {
        guard let text = text?.lowercased(), !text.isEmpty else { return nil }
        var total = 0
        var number = ""
        var sawUnit = false
        var chars = Array(text)
        chars.append(" ")
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isNumber {
                number.append(c)
            } else if c == "h", let n = Int(number) {
                total += n * 60; number = ""; sawUnit = true
            } else if c == "m", let n = Int(number) {
                total += n; number = ""; sawUnit = true
            } else if c != " " && !number.isEmpty {
                number = ""
            }
            i += 1
        }
        if !sawUnit, let n = Int(text.trimmingCharacters(in: .whitespaces)) { total = n }
        return total > 0 ? total : nil
    }
}
