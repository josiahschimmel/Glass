import CryptoKit
import Foundation
import GlassCore

struct StreamProxyHeaders: Codable, Hashable {
    var request: [String: String]?
    var response: [String: String]?
}

struct StreamBehaviorHints: Codable, Hashable {
    var bingeGroup: String?
    var notWebReady: Bool?
    var videoSize: Int64?
    var filename: String?
    var proxyHeaders: StreamProxyHeaders?
    var videoHash: String?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        bingeGroup = c.string(AnyKey("bingeGroup"))
        notWebReady = c.bool(AnyKey("notWebReady"))
        videoSize = c.double(AnyKey("videoSize")).flatMap(StreamTraits.byteCount)
        filename = c.string(AnyKey("filename"))
        proxyHeaders = try? c.decodeIfPresent(StreamProxyHeaders.self, forKey: AnyKey("proxyHeaders"))
        videoHash = c.string(AnyKey("videoHash"))
    }
}

struct Stream: Codable, Hashable {
    var name: String?
    var title: String?
    var description: String?
    var url: String?
    var ytId: String?
    var infoHash: String?
    var fileIdx: Int?
    var externalUrl: String?
    var sources: [String]
    var behaviorHints: StreamBehaviorHints?
    var subtitles: [AddonSubtitle]

    init(name: String? = nil, title: String? = nil, description: String? = nil, url: String? = nil,
         infoHash: String? = nil, fileIdx: Int? = nil, externalUrl: String? = nil, sources: [String] = [],
         behaviorHints: StreamBehaviorHints? = nil) {
        self.name = name
        self.title = title
        self.description = description
        self.url = url
        self.infoHash = infoHash
        self.fileIdx = fileIdx
        self.externalUrl = externalUrl
        self.sources = sources
        self.behaviorHints = behaviorHints
        self.subtitles = []
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        name = c.string(AnyKey("name"))
        title = c.string(AnyKey("title"))
        description = c.string(AnyKey("description"))
        url = c.string(AnyKey("url"))
        ytId = c.string(AnyKey("ytId"))
        infoHash = c.string(AnyKey("infoHash"))?.lowercased()
        fileIdx = c.int(AnyKey("fileIdx"))
        externalUrl = c.string(AnyKey("externalUrl"))
        sources = c.stringList(AnyKey("sources"))
        behaviorHints = try? c.decodeIfPresent(StreamBehaviorHints.self, forKey: AnyKey("behaviorHints"))
        subtitles = c.lossyArray(AddonSubtitle.self, AnyKey("subtitles"))
    }

    // MARK: Derived

    /// All human-readable text the add-on attached (name + title + description + filename).
    var allText: String {
        [name, title, description, behaviorHints?.filename].compactMap { $0 }.joined(separator: "\n")
    }

    var isTorrent: Bool { infoHash != nil && (url ?? "").isEmpty }
    var isExternal: Bool { externalUrl != nil && !isPlayable }
    var isPlayable: Bool { StreamTraits.hasPlaybackTarget(url: url, infoHash: infoHash, ytId: ytId) }

    var proxyRequestHeaders: [String: String] { behaviorHints?.proxyHeaders?.request ?? [:] }

    var magnetURI: String? {
        guard let infoHash else { return nil }
        var s = "magnet:?xt=urn:btih:\(infoHash)"
        for tr in sources where tr.hasPrefix("tracker:") {
            s += "&tr=" + HTTP.encodeComponent(String(tr.dropFirst("tracker:".count)))
        }
        return s
    }
}

/// A stream with its add-on and everything rows need, precomputed (computing
/// these in row bodies was the Sources page's main scroll cost).
struct StreamEntry: Identifiable, Hashable {
    let id: String
    let stream: Stream
    let addonName: String
    let addonID: String
    let traits: StreamTraits
    let displayName: String
    let displayDetail: String
    /// The complete release name (Settings → Full stream names).
    let fullName: String
    let addonRank: Int
    private let directKey: String?
    /// Ranked for the current setup (Settings → Audio system, the audio route
    /// and the display): plain arithmetic on the parsed traits, read once per
    /// entry by `SourceRanking`.
    var sourceScore: Int { traits.sourceScore(isLowPower: PerformanceProfile.isLowPower, setup: SetupState.current) }

    var resolutionLabel: String? { traits.resolution }
    var sizeBytes: Int64? { traits.sizeBytes }
    var isInstant: Bool { traits.isCached }
    var fileSizeLabel: String? { sizeBytes.map(Self.formatBytes) }

    init(stream: Stream, addonName: String, addonID: String, index: Int) {
        self.stream = stream
        self.addonName = addonName
        self.addonID = addonID
        self.addonRank = index
        directKey = Self.directKey(for: stream)
        let traits = StreamTraits(allText: stream.allText, name: stream.name, videoSize: stream.behaviorHints?.videoSize)
        self.traits = traits
        let title = StreamTraits.unwrapped(stream.title ?? stream.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = title.split(separator: "\n").map(String.init)
        let firstLine = lines.first ?? ""
        let name = (stream.name ?? "").replacingOccurrences(of: "\n", with: " ")
        displayName = firstLine.isEmpty ? (stream.behaviorHints?.filename ?? name) : firstLine
        let rest = lines.dropFirst().joined(separator: " · ")
        displayDetail = rest.isEmpty ? name : rest
        // The whole release name: the file name when the add-on gives one,
        // else every line of the title that isn't add-on decoration.
        let release = lines.filter { l in !l.contains("💾") && !l.contains("👤") && !l.contains("⚙️") && !l.contains("🎬") }
        fullName = stream.behaviorHints?.filename ?? (release.isEmpty ? displayName : release.joined(separator: " "))
        id = "\(addonID)#\(index)#\(stream.url ?? stream.infoHash ?? stream.externalUrl ?? displayName)"
    }

    static func formatBytes(_ b: Int64) -> String {
        let gb = Double(b) / 1_073_741_824
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(b) / 1_048_576)
    }

    /// Add-on name with any resolver prefix stripped ("RD · Torrentio" → "Torrentio").
    /// Every "same add-on" comparison uses this.
    var sourceAddonName: String { Self.stripResolverPrefix(addonName) }

    static func stripResolverPrefix(_ name: String) -> String {
        for sep in [" · ", " | ", " - "] {
            if let r = name.range(of: sep) {
                let head = name[..<r.lowerBound].trimmingCharacters(in: .whitespaces).uppercased()
                if ["RD", "PM", "TB", "AD", "REAL-DEBRID", "PREMIUMIZE", "TORBOX", "ALLDEBRID", "TORRSERVER"].contains(head) {
                    return String(name[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return name
    }

    /// Persist only a digest for direct links. A different signed URL or
    /// different request headers can work even for the same release.
    private static func directKey(for stream: Stream) -> String? {
        guard let url = stream.url, !url.isEmpty else { return nil }
        var digest = SHA256()
        digest.update(data: Data(url.utf8))
        for (name, value) in stream.proxyRequestHeaders.sorted(by: { $0.key < $1.key }) {
            digest.update(data: Data("\0\(name)\0\(value)".utf8))
        }
        return "direct:" + Data(digest.finalize()).base64EncodedString()
    }

    var rejectionKey: String {
        if let directKey { return directKey }
        if let id = stream.ytId, !id.isEmpty { return "yt:\(id)" }
        if let hash = stream.infoHash { return "hash:\(hash)#\(stream.fileIdx ?? -1)" }
        if let file = stream.behaviorHints?.filename, !file.isEmpty { return "file:\(sourceAddonName)|\(file)" }
        return "name:\(sourceAddonName)|\(displayName)|\(displayDetail)"
    }

    var signature: StreamSignature {
        StreamSignature(resolution: traits.resolution, dolbyVision: traits.isDolbyVision, hdr: traits.isHDR,
                        atmos: traits.hasAtmos, addonName: sourceAddonName)
    }

    var badges: [String] {
        var b: [String] = []
        if traits.isDolbyVision { b.append("DV") } else if traits.isHDR10Plus { b.append("HDR10+") } else if traits.isHDR { b.append("HDR") }
        if traits.hasAtmos { b.append("Atmos") }
        if traits.isAV1 { b.append("AV1") }
        return b
    }

    static func == (a: StreamEntry, b: StreamEntry) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// Saved with progress so a resume can pick a fresh link with the same "look".
struct StreamSignature: Codable, Hashable {
    var resolution: String?
    var dolbyVision: Bool
    var hdr: Bool
    var atmos: Bool
    var addonName: String

    func matches(_ e: StreamEntry) -> Bool {
        e.traits.resolution == resolution && e.traits.isDolbyVision == dolbyVision && e.traits.isHDR == hdr
            && e.traits.hasAtmos == atmos && e.sourceAddonName == addonName
    }
}

enum StreamScoring {
    static let resolutionOrder: [String] = ["2160p", "1440p", "1080p", "720p", "480p"]
}

struct StreamsResponse: Decodable {
    var streams: [Stream]
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        streams = c.lossyArray(Stream.self, AnyKey("streams"))
    }
}
