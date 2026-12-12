import Foundation

public struct SearchHit: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var kind: String
    public var poster: String?
    public var background: String?

    public init(id: String, title: String, kind: String, poster: String? = nil, background: String? = nil) {
        self.id = id
        self.title = title
        self.kind = kind
        self.poster = poster
        self.background = background
    }
}

public struct SearchDelivery: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case tooShort
        case cached
        case fresh
    }

    public var query: String
    public var hits: [SearchHit]
    public var source: Source

    public init(query: String, hits: [SearchHit], source: Source) {
        self.query = query
        self.hits = hits
        self.source = source
    }
}

/// Live search for the tvOS keyboard. Waits 300 ms, ignores queries shorter
/// than 2 characters, drops a response that lost the race, and remembers
/// results for the rest of the session.
@MainActor
public final class PredictiveSearchSession {
    public static let defaultDebounceMilliseconds = 300
    public static let minimumCharacters = 2
    public static var defaultDebounce: Duration { .milliseconds(defaultDebounceMilliseconds) }

    public typealias Sleeper = (Duration) async -> Bool
    public typealias Fetch = (String) async -> [SearchHit]

    public let debounce: Duration
    private let sleep: Sleeper
    private let fetch: Fetch
    private var cache: [String: [SearchHit]] = [:]
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?

    public init(debounce: Duration = PredictiveSearchSession.defaultDebounce,
                sleep: @escaping Sleeper = PredictiveSearchSession.wallClock,
                fetch: @escaping Fetch) {
        self.debounce = debounce
        self.sleep = sleep
        self.fetch = fetch
    }

    public static func wallClock(_ duration: Duration) async -> Bool {
        do {
            try await Task.sleep(for: duration)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    public var cachedQueries: Set<String> { Set(cache.keys) }

    /// Cancels whatever query is in flight, then delivers one result for `raw`.
    public func submit(_ raw: String, deliver: @escaping (SearchDelivery) -> Void) {
        task?.cancel()
        generation &+= 1
        let token = generation
        let query = Self.normalize(raw)
        guard query.count >= Self.minimumCharacters else {
            deliver(SearchDelivery(query: query, hits: [], source: .tooShort))
            return
        }
        if let hits = cache[query] {
            deliver(SearchDelivery(query: query, hits: hits, source: .cached))
            return
        }
        let delay = debounce
        task = Task { [weak self] in
            guard let self else { return }
            let slept = await self.sleep(delay)
            guard slept, !Task.isCancelled, token == self.generation else { return }
            let hits = await self.fetch(query)
            guard !Task.isCancelled, token == self.generation else { return }
            self.cache[query] = hits
            deliver(SearchDelivery(query: query, hits: hits, source: .fresh))
        }
    }

    public static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
