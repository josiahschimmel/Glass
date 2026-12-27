import Foundation

// Decisions the hybrid disk cache (`MediaCacheServer`) makes, kept here so they
// can be tested without a player, a network or a disk.

// MARK: - Is the download dead?

/// Times UNMET DEMAND: a reader waiting on bytes nobody has delivered.
///
/// The cache used to ask how long ago anything was written. That also reads as
/// "dead" when the download went quiet because it had nothing to do (the lead
/// was full, the viewer paused), so the first skip to an uncached spot failed
/// the whole session before the new request could answer.
///
/// Kept per session, not per connection: an engine that waits closes and
/// reopens its reader, and each reopen must not restart the clock.
public struct CacheDemandClock: Equatable, Sendable {
    /// Waits further apart than this are separate waits, not one long one. A
    /// waiting reader reports every 80 ms; an engine's reconnect takes a
    /// second or two. A suspension or a change of mind takes longer.
    public static let continuityGap: TimeInterval = 5

    public private(set) var unmetSince: Date?
    private var lastWaitAt: Date?

    public init() {}

    /// A reader is waiting for bytes that aren't on disk. With no network the
    /// clock holds at zero: that is not the source's fault.
    public mutating func readerWaiting(at now: Date, networkUp: Bool) {
        let continues = lastWaitAt.map { now.timeIntervalSince($0) <= Self.continuityGap } ?? false
        if !networkUp || unmetSince == nil || !continues { unmetSince = now }
        lastWaitAt = now
    }

    /// Bytes landed: the source is alive.
    public mutating func bytesArrived() { unmetSince = nil }

    public func isDead(at now: Date, timeout: TimeInterval) -> Bool {
        guard let unmetSince else { return false }
        return now.timeIntervalSince(unmetSince) > timeout
    }
}

// MARK: - How much may the cache hold?

public enum CacheBudget {
    private static let gib: Int64 = 1 << 30

    /// Free space the Apple TV always keeps.
    public static let floorBytes: Int64 = 4 * gib
    /// Below this the cache is given back at once rather than trimmed.
    public static let criticalBytes: Int64 = 1 * gib
    /// A window smaller than this isn't worth starting.
    public static let minWindowBytes: Int64 = 2 * gib
    /// A window already running may be trimmed down to this.
    public static let minLiveWindowBytes: Int64 = 1 * gib

    /// What AetherEngine may write for its own segments while the film plays:
    /// up to 2 GiB, or a quarter of the free space (7.83.1,
    /// `HLSVideoEngine.sessionRetentionBudgetBytes`). Leaving it out put a full
    /// window plus the engine's share through the floor on every long film.
    public static func engineReserve(free: Int64) -> Int64 {
        min(2 * gib, max(0, free) / 4)
    }

    public enum Plan: Equatable, Sendable {
        /// The film fits: keep all of it.
        case wholeFile
        /// Keep this many bytes and slide.
        case window(Int64)
        /// Too big to keep whole, and the origin can't seek.
        case needsRanges
        case noRoom
    }

    public static func plan(total: Int64, free: Int64, rangeCapable: Bool) -> Plan {
        let available = max(0, free - floorBytes - engineReserve(free: free))
        if total <= available { return .wholeFile }
        guard rangeCapable else { return .needsRanges }
        return available >= minWindowBytes ? .window(available) : .noRoom
    }

    /// The budget that gives `shortfall` back plus some room to work in, or
    /// nil when what is left isn't worth running.
    public static func trimmed(used: Int64, budget: Int64, shortfall: Int64, headroom: Int64) -> Int64? {
        let target = min(budget, used - shortfall - headroom)
        return target >= minLiveWindowBytes ? target : nil
    }
}

// MARK: - Is this response the bytes that were asked for?

/// `bytes X-Y/TOTAL` on a 206.
public struct ContentRange: Equatable, Sendable {
    public var start: Int64
    public var end: Int64
    /// nil for `*`.
    public var total: Int64?

    public init(start: Int64, end: Int64, total: Int64?) {
        self.start = start
        self.end = end
        self.total = total
    }

    public static func parse(_ header: String?) -> ContentRange? {
        guard let header else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes") else { return nil }
        let halves = trimmed.dropFirst(5).split(separator: "/", maxSplits: 1)
        guard halves.count == 2 else { return nil }
        let bounds = halves[0].split(separator: "-", maxSplits: 1)
        guard bounds.count == 2,
              let start = Int64(bounds[0].trimmingCharacters(in: .whitespaces)),
              let end = Int64(bounds[1].trimmingCharacters(in: .whitespaces)),
              start >= 0, end >= start else { return nil }
        return ContentRange(start: start, end: end,
                            total: Int64(halves[1].trimmingCharacters(in: .whitespaces)))
    }
}

public enum CacheResponseCheck: Equatable, Sendable {
    case accept
    /// The link now leads to a file of another length (an expired debrid link
    /// re-resolved to a notice clip, or to another release).
    case otherFile
    /// The right file, the wrong place in it.
    case wrongStart

    /// `knownTotal` is 0 or less until the length has been learned. A 206 with
    /// no readable Content-Range can't be checked and is accepted, as before.
    public static func check(contentRange header: String?, requestedStart: Int64,
                             knownTotal: Int64) -> CacheResponseCheck {
        guard let range = ContentRange.parse(header) else { return .accept }
        if knownTotal > 0, let total = range.total, total != knownTotal { return .otherFile }
        return range.start == requestedStart ? .accept : .wrongStart
    }
}

// MARK: - Coming back after a failure

public enum CacheRecovery {
    public static let maxAttempts = 3
    /// A cache that has run this long since coming back has recovered, and the
    /// next failure starts from the first attempt again.
    public static let healthyAfter: TimeInterval = 60

    /// 5, 15, then 45 s. Short, because the player is being fed through the
    /// proxy meanwhile and only returns to the cache once it is back.
    public static func delay(attempt: Int) -> TimeInterval {
        let steps: [TimeInterval] = [5, 15, 45]
        return steps[min(max(attempt, 1), steps.count) - 1]
    }
}
