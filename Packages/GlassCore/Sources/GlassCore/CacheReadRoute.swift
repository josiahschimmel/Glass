import Foundation

/// Where the hybrid cache sends one engine read. Never a 307: AetherEngine
/// pins any redirect target it follows for the rest of the session (its
/// AVIOReader records the resolved URL), so a single mid-session redirect
/// silently took every later read off the cache. A 307 is left only for a
/// whole-session fail-open (`failSession` / `redirectAll`), decided elsewhere.
public enum CacheReadRoute: Equatable, Sendable {
    /// On disk, or inside a segment a worker is fetching: serve from the file.
    case serve
    /// A small uncovered read (container metadata): its own ranged fetch.
    case sideFetch
    /// A playback read where the cache isn't: move a worker there and serve
    /// from it (during the startup hold, the single worker). Also for film
    /// before the sliding window: eviction takes the longest-held film first,
    /// wherever it is, so the window can go back. That read used to be relayed
    /// uncached, and after a mid-film resume it caught film that had never
    /// been fetched at all.
    case repositionAndServe

    public struct Read: Sendable {
        public var start: Int64
        public var endExclusive: Int64
        public var total: Int64
        /// Bytes at `start` are on disk.
        public var covered: Bool
        public var cacheOnly: Bool
        public var rangeCapable: Bool

        public init(start: Int64, endExclusive: Int64, total: Int64, covered: Bool,
                    cacheOnly: Bool, rangeCapable: Bool) {
            self.start = start
            self.endExclusive = endExclusive
            self.total = total
            self.covered = covered
            self.cacheOnly = cacheOnly
            self.rangeCapable = rangeCapable
        }
    }

    public static func decide(_ read: Read, sideFetchMaxBytes: Int64) -> CacheReadRoute {
        guard !read.cacheOnly, read.rangeCapable, read.start < read.total, !read.covered else { return .serve }
        if read.endExclusive - read.start <= sideFetchMaxBytes { return .sideFetch }
        return .repositionAndServe
    }

    /// Where a small read's bytes run out before its end. Only its first byte
    /// is routed, and small readers don't steer the pool, so without a fetch
    /// of its own the rest could wait until the stall timeout.
    public static func missingTail(_ read: Read, coveredTo: Int64, sideFetchMaxBytes: Int64) -> Int64? {
        guard !read.cacheOnly, read.rangeCapable, read.covered,
              read.endExclusive - read.start <= sideFetchMaxBytes,
              coveredTo > read.start, coveredTo < read.endExclusive else { return nil }
        return coveredTo
    }
}

/// While a failed cache is coming back, its reads are relayed from the origin
/// through the proxy: a few chunks in flight, sent in order (bounded memory,
/// natural back-pressure).
public enum PassThroughPlan {
    public static let chunkBytes: Int64 = 4 * 1_048_576
    /// Small, so a waiting reader gets its first bytes sooner.
    public static let firstChunkBytes: Int64 = 1_048_576
    public static let chunksAhead = 3

    /// The next range to fetch, or nil when everything up to `endExclusive`
    /// has been asked for.
    public static func nextChunk(from next: Int64, endExclusive: Int64,
                                 chunk: Int64 = chunkBytes) -> (start: Int64, endExclusive: Int64)? {
        guard next < endExclusive, chunk > 0 else { return nil }
        return (next, min(next + chunk, endExclusive))
    }
}
