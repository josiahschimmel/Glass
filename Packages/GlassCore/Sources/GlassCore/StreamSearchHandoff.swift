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

/// Keep the producer alive across navigation, including after it finishes.
/// Claiming the route consumes it even if the lookup or freshness check fails.
public final class StreamSearchHandoff<Key: Equatable, Search: AnyObject>: Hashable {
    private var search: Search?
    private let key: Key

    public init(key: Key, search: Search) {
        self.key = key
        self.search = search
    }

    @MainActor
    public func take(matching requested: Key, activeKey: (Search) -> Key?,
                     completedAge: (Search) -> Duration? = { _ in nil },
                     usable: (Search) -> Bool = { _ in true }) -> Search? {
        defer { self.search = nil }
        guard requested == key, let search, activeKey(search) == key else { return nil }
        if let age = completedAge(search) {
            guard UpNextPrefetch.canReuse(age: age, complete: true, usable: usable(search)) else { return nil }
        }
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
