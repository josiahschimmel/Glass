import Foundation

/// One initial pass and at most two retries per shared Next Up build.
/// The caller supplies the clock. Nothing here schedules a background refresh.
public struct NextUpRetry {
    public private(set) var failedIDs: Set<String> = []
    public private(set) var retryCount = 0
    private var completedAt: Date?

    public init() {}

    public var isRunning: Bool { completedAt == nil }

    /// Only missing metadata counts as a failure. A show can legitimately
    /// have no unwatched or aired episode.
    public mutating func finish(failedIDs: Set<String>, at now: Date) {
        self.failedIDs = failedIDs
        completedAt = now
    }

    /// Claim the failed IDs before yielding so another tab cannot start the same retry.
    public mutating func beginRetry(at now: Date, explicit: Bool) -> Set<String> {
        guard let completedAt, !failedIDs.isEmpty, retryCount < 2,
              explicit || now.timeIntervalSince(completedAt) >= 45 else { return [] }
        self.completedAt = nil
        retryCount += 1
        return failedIDs
    }
}
