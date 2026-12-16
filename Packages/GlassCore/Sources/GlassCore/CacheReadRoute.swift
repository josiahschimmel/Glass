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
    /// from it (during the startup hold, the single worker).
    case repositionAndServe
    /// Behind the sliding window (evicted, and the window won't go back):
    /// relay the origin's bytes to this one reader without caching them.
    case passThrough

    public struct Read: Sendable {
        public var start: Int64
        public var endExclusive: Int64
        public var total: Int64
        /// Bytes at `start` are on disk.
        public var covered: Bool
        public var cacheOnly: Bool
        public var rangeCapable: Bool
        /// `start` is before the sliding window's first kept range.
        public var behindWindow: Bool

        public init(start: Int64, endExclusive: Int64, total: Int64, covered: Bool,
                    cacheOnly: Bool, rangeCapable: Bool, behindWindow: Bool) {
            self.start = start
            self.endExclusive = endExclusive
            self.total = total
            self.covered = covered
            self.cacheOnly = cacheOnly
            self.rangeCapable = rangeCapable
            self.behindWindow = behindWindow
        }
    }

    public static func decide(_ read: Read, sideFetchMaxBytes: Int64) -> CacheReadRoute {
        guard !read.cacheOnly, read.rangeCapable, read.start < read.total, !read.covered else { return .serve }
        if read.endExclusive - read.start <= sideFetchMaxBytes { return .sideFetch }
        return read.behindWindow ? .passThrough : .repositionAndServe
    }
}

/// The pass-through relay asks the origin for the reader's range a chunk at a
/// time (bounded memory, natural back-pressure), one chunk ahead of the send.
public enum PassThroughPlan {
    public static let chunkBytes: Int64 = 4 * 1_048_576
    public static let chunksAhead = 2

    /// The next range to fetch, or nil when everything up to `endExclusive`
    /// has been asked for.
    public static func nextChunk(from next: Int64, endExclusive: Int64,
                                 chunk: Int64 = chunkBytes) -> (start: Int64, endExclusive: Int64)? {
        guard next < endExclusive, chunk > 0 else { return nil }
        return (next, min(next + chunk, endExclusive))
    }
}
