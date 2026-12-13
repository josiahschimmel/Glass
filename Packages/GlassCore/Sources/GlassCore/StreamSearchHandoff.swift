/// Match the exact lookup, including the configured providers in request order.
/// An episode ID alone isn't enough for sources that reuse IDs across shows.
public struct StreamSearchKey<Provider: Equatable>: Equatable {
    private let titleID: String
    private let type: String
    private let imdbID: String?
    private let videoID: String?
    private let season: Int?
    private let episode: Int?
    private let profile: Int
    public let providers: [Provider]
    public let patience: Int

    public init(titleID: String, type: String, imdbID: String?, videoID: String?,
                season: Int?, episode: Int?, profile: Int, providers: [Provider], patience: Int) {
        self.titleID = titleID
        self.type = type
        self.imdbID = imdbID
        self.videoID = videoID
        self.season = season
        self.episode = episode
        self.profile = profile
        self.providers = providers
        self.patience = patience
    }
}

/// A navigation route can claim a running producer once. The route never
/// keeps the producer or its completed links alive. Identity stays stable
/// when SwiftUI copies the route or hashes it after a claim.
public final class StreamSearchHandoff<Key: Equatable, Search: AnyObject>: Hashable {
    private weak var search: Search?
    private let key: Key

    public init(key: Key, search: Search) {
        self.key = key
        self.search = search
    }

    @MainActor
    public func take(matching requested: Key, activeKey: (Search) -> Key?) -> Search? {
        defer { self.search = nil }
        guard requested == key, let search, activeKey(search) == key else { return nil }
        return search
    }

    public static func == (lhs: StreamSearchHandoff, rhs: StreamSearchHandoff) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// In-flight searches can still deliver useful links. Completed searches must
/// already contain a candidate, and signed links can expire during a long pause.
public enum UpNextPrefetch {
    public static let maxAge: Duration = .seconds(30 * 60)

    public static func canReuse(age: Duration, complete: Bool, usable: @autoclosure () -> Bool) -> Bool {
        age < maxAge && (!complete || usable())
    }
}
