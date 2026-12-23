import Foundation

/// The public Glass scheme survives re-signing. Read earlier install-specific
/// links too, so an existing Top Shelf snapshot can still be opened.
public struct TopShelfLink: Equatable, Sendable {
    public let type: String
    public let metaID: String
    public let videoID: String?
    public let season: Int?
    public let episode: Int?
    public let title: String
    public let episodeTitle: String

    public var progressKey: String { videoID ?? metaID }

    public init(type: String, metaID: String, videoID: String? = nil, season: Int? = nil,
                episode: Int? = nil, title: String = "", episodeTitle: String = "") {
        self.type = type
        self.metaID = metaID
        self.videoID = videoID
        self.season = season
        self.episode = episode
        self.title = title
        self.episodeTitle = episodeTitle
    }

    private static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private var path: String { "\(Self.encode(type))/\(Self.encode(metaID))" }

    /// Glass 2.0's own. `glass` belongs to the current Glass, installed beside it.
    public static let scheme = "glass2"

    public var displayURL: String { "\(Self.scheme)://meta/\(path)" }

    public var playURL: String {
        var fields = [String]()
        if let videoID {
            fields.append("v=\(Self.encode(videoID))")
            if let season { fields.append("s=\(season)") }
            if let episode { fields.append("e=\(episode)") }
            if !episodeTitle.isEmpty { fields.append("t=\(Self.encode(episodeTitle))") }
        }
        if !title.isEmpty { fields.append("n=\(Self.encode(title))") }
        return "\(Self.scheme)://play/\(path)" + (fields.isEmpty ? "" : "?" + fields.joined(separator: "&"))
    }

    public static func accepts(_ url: URL, bundleID: String?) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        return [Self.scheme, "glass", "orivio", "stremio"].contains(scheme) || scheme == bundleID?.lowercased()
    }

    public init?(url: URL, bundleID: String? = nil) {
        guard Self.accepts(url, bundleID: bundleID),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), ["play", "resume", "meta", "detail"].contains(host),
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }

        // Split before decoding. A literal slash or "%2F" inside an ID must
        // survive as one segment and query values must be decoded only once.
        let path = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 3, path[0].isEmpty,
              let type = String(path[1]).removingPercentEncoding, !type.isEmpty,
              let metaID = String(path[2]).removingPercentEncoding, !metaID.isEmpty else { return nil }

        var fields = [String: String]()
        for field in parts.queryItems ?? [] where ["v", "s", "e", "n", "t"].contains(field.name) {
            guard let value = field.value, fields[field.name] == nil else { return nil }
            fields[field.name] = value
        }
        let season = fields["s"].flatMap(Int.init)
        let episode = fields["e"].flatMap(Int.init)
        guard fields["v"] != "",
              fields["s"] == nil || (season ?? -1) >= 0,
              fields["e"] == nil || (episode ?? -1) >= 0,
              fields["v"] != nil || (season == nil && episode == nil) else { return nil }
        self.init(type: type, metaID: metaID, videoID: fields["v"], season: season, episode: episode,
                  title: fields["n"] ?? "", episodeTitle: fields["t"] ?? "")
    }
}
