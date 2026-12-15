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

/// What one search attempt produced. `failed` means no source answered: it is
/// never cached, and the screen offers a retry instead of "No results".
public enum SearchFetchResult: Equatable, Sendable {
    case found([SearchHit])
    case failed
}

public struct SearchDelivery: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case tooShort
        /// A query of 2+ characters is waiting for its debounce or its answer.
        case pending
        case cached
        case fresh
        /// Every source failed or timed out. Not cached.
        case failed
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
/// answered queries (never failed ones) for the rest of the session.
@MainActor
public final class PredictiveSearchSession {
    // Default arguments are type-checked off the main actor. These values do
    // not touch instance state, so they stay nonisolated for that check.
    public nonisolated static let defaultDebounceMilliseconds = 300
    public nonisolated static let minimumCharacters = 2
    public nonisolated static var defaultDebounce: Duration { .milliseconds(defaultDebounceMilliseconds) }

    public typealias Sleeper = (Duration) async -> Bool
    public typealias Fetch = (String) async -> SearchFetchResult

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

    public nonisolated static func wallClock(_ duration: Duration) async -> Bool {
        do {
            try await Task.sleep(for: duration)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    public var cachedQueries: Set<String> { Set(cache.keys) }

    /// Cancels whatever query is in flight. A query that needs the network is
    /// delivered twice: `.pending` at once, then `.fresh` or `.failed`.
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
        deliver(SearchDelivery(query: query, hits: [], source: .pending))
        let delay = debounce
        task = Task { [weak self] in
            guard let self else { return }
            let slept = await self.sleep(delay)
            guard slept, !Task.isCancelled, token == self.generation else { return }
            let result = await self.fetch(query)
            // A newer keystroke owns the screen now: drop this answer.
            guard !Task.isCancelled, token == self.generation else { return }
            switch result {
            case .found(let hits):
                self.cache[query] = hits
                deliver(SearchDelivery(query: query, hits: hits, source: .fresh))
            case .failed:
                deliver(SearchDelivery(query: query, hits: [], source: .failed))
            }
        }
    }

    public nonisolated static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - Sources

public enum SearchSourceName: String, Equatable, Sendable {
    case tmdb
    case cinemeta
}

/// How a search was answered, for the Diagnostics capture.
public struct SearchOutcome: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case answered
        case failed
        case timedOut
        case skipped
    }

    public var result: SearchFetchResult
    /// The source whose answer is shown; nil when every source failed.
    public var source: SearchSourceName?
    public var primary: Step
    public var fallback: Step
    public var milliseconds: Int

    public init(result: SearchFetchResult, source: SearchSourceName?, primary: Step, fallback: Step, milliseconds: Int) {
        self.result = result
        self.source = source
        self.primary = primary
        self.fallback = fallback
        self.milliseconds = milliseconds
    }

    public var logLine: String {
        let hits: String
        switch result {
        case .found(let h): hits = "\(h.count) hits"
        case .failed: hits = "failed"
        }
        return "source=\(source?.rawValue ?? "none") \(hits) ms=\(milliseconds) tmdb=\(primary) cinemeta=\(fallback)"
    }
}

/// TMDB first (when a key is set), Cinemeta only when TMDB is off, fails or
/// takes longer than its timeout. No other add-on catalog is ever asked: the
/// old fan-out waited on every search catalog for up to 15 s each.
public enum SearchSourceChain {
    public typealias Source = @Sendable (String) async throws -> [SearchHit]

    public static let primaryTimeout: Duration = .seconds(6)
    public static let fallbackTimeout: Duration = .seconds(8)

    public static func run(query: String,
                           primary: Source?,
                           fallback: @escaping Source,
                           primaryTimeout: Duration = SearchSourceChain.primaryTimeout,
                           fallbackTimeout: Duration = SearchSourceChain.fallbackTimeout) async -> SearchOutcome {
        let start = ContinuousClock.now
        func elapsed() -> Int {
            let d = ContinuousClock.now - start
            return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
        }
        var primaryStep = SearchOutcome.Step.skipped
        if let primary {
            switch await attempt(primary, query, timeout: primaryTimeout) {
            case .answered(let hits):
                return SearchOutcome(result: .found(hits), source: .tmdb, primary: .answered, fallback: .skipped, milliseconds: elapsed())
            case .failed: primaryStep = .failed
            case .timedOut: primaryStep = .timedOut
            }
        }
        switch await attempt(fallback, query, timeout: fallbackTimeout) {
        case .answered(let hits):
            return SearchOutcome(result: .found(hits), source: .cinemeta, primary: primaryStep, fallback: .answered, milliseconds: elapsed())
        case .failed:
            return SearchOutcome(result: .failed, source: nil, primary: primaryStep, fallback: .failed, milliseconds: elapsed())
        case .timedOut:
            return SearchOutcome(result: .failed, source: nil, primary: primaryStep, fallback: .timedOut, milliseconds: elapsed())
        }
    }

    private enum Attempt: Sendable {
        case answered([SearchHit])
        case failed
        case timedOut
    }

    private static func attempt(_ source: @escaping Source, _ query: String, timeout: Duration) async -> Attempt {
        await withTaskGroup(of: Attempt?.self) { group in
            group.addTask {
                do { return .answered(try await source(query)) } catch { return Task.isCancelled ? nil : .failed }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return Task.isCancelled ? nil : .timedOut
            }
            var outcome = Attempt.failed
            for await next in group {
                guard let next else { continue }
                outcome = next
                break
            }
            group.cancelAll()
            return outcome
        }
    }
}
