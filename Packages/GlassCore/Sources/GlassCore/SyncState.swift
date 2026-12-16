import Foundation

// MARK: - Stremio / Glass account

/// Every account pull includes all scopes. Playback defers the whole pull.
public enum AccountSyncScope: String, Equatable, Sendable, CaseIterable {
    case profiles
    case addons
    case collections
    case homeCatalog
    case profileSettings
    case providerCredentials
    case watchProgress
    case watched
    case library
}

public enum AccountSyncPlan {
    public static func scopes(signedIn: Bool, busy: Bool) -> [AccountSyncScope] {
        signedIn && !busy ? AccountSyncScope.allCases : []
    }
}

// MARK: - Continue Watching, watched, watchlist

public enum ContinueWatchingMerge {
    /// A remote row replaces local state when it is newer than both the local
    /// row and a removal tombstone. An equal timestamp keeps the local row.
    public static func shouldAdopt(incomingUpdatedAt: Date, localUpdatedAt: Date?, removedAt: Date?) -> Bool {
        if let removedAt, incomingUpdatedAt <= removedAt { return false }
        if let localUpdatedAt, localUpdatedAt >= incomingUpdatedAt { return false }
        return true
    }
}

/// A tracker's (Trakt's) playback row against this device's own row.
///
/// Glass scrobbles pause/stop right after it saves progress, so Trakt's
/// `paused_at` is always a moment newer than the local row. Taken at face
/// value, every sync replaced the exact local resume point (real file
/// duration) with Trakt's percentage × Trakt's runtime — a 52-minute episode
/// Trakt lists at 45 resumed minutes early — and dropped the local art.
public enum TrackerProgressMerge {
    public struct Point: Equatable, Sendable {
        public var position: Double
        public var duration: Double
        public var updatedAt: Date

        public init(position: Double, duration: Double, updatedAt: Date) {
            self.position = position
            self.duration = duration
            self.updatedAt = updatedAt
        }

        public var fraction: Double {
            guard duration > 0, position.isFinite, duration.isFinite else { return 0 }
            return min(1, max(0, position / duration))
        }
    }

    /// Trakt's percentage within this much of the local fraction is the echo
    /// of our own scrobble (2 % ≈ 1 minute of a 45-minute episode).
    public static let echoTolerance = 0.02

    /// The progress to store, or nil to keep the local row as it is.
    /// - No local row: Trakt's row, unless a removal here is newer.
    /// - A local row: kept unless Trakt's is newer AND at a different point
    ///   (another device). Then Trakt's fraction is applied to the local
    ///   duration, which comes from the real file.
    public static func merge(incoming: Point, local: Point?, removedAt: Date?) -> Point? {
        guard ContinueWatchingMerge.shouldAdopt(incomingUpdatedAt: incoming.updatedAt,
                                                localUpdatedAt: local?.updatedAt,
                                                removedAt: removedAt) else { return nil }
        guard let local, local.duration > 0 else { return incoming }
        let fraction = incoming.fraction
        if abs(fraction - local.fraction) <= echoTolerance { return nil }
        return Point(position: fraction * local.duration, duration: local.duration, updatedAt: incoming.updatedAt)
    }
}

public enum WatchedMerge {
    /// Tracker history fills marks this profile doesn't have, and never
    /// brings back something the viewer removed here.
    public static func shouldAdd(alreadyLocal: Bool, removed: Bool) -> Bool {
        !alreadyLocal && !removed
    }
}

public enum WatchlistMerge {
    public static func shouldAdd(inLibrary: Bool, removed: Bool) -> Bool {
        !inLibrary && !removed
    }
}

// MARK: - Trakt

public struct TrackerFlagsSnapshot: Equatable, Sendable {
    public var history: Bool
    public var continueWatching: Bool
    public var watchlist: Bool
    public var ratings: Bool
    public var scrobble: Bool

    public init(history: Bool, continueWatching: Bool, watchlist: Bool, ratings: Bool, scrobble: Bool) {
        self.history = history
        self.continueWatching = continueWatching
        self.watchlist = watchlist
        self.ratings = ratings
        self.scrobble = scrobble
    }
}

public enum TrackerJob: String, Equatable, Sendable {
    case history
    case continueWatching
    case watchlist
    case ratings
    case dropped
}

public enum TrackerSyncPlan {
    /// Scrobble is playback, not a pull. `dropped` always runs once the
    /// account is allowed to sync, matching the Trakt pass.
    public static func jobs(signedIn: Bool, needsReconnect: Bool, busy: Bool, flags: TrackerFlagsSnapshot) -> [TrackerJob] {
        guard signedIn, !needsReconnect, !busy else { return [] }
        var jobs: [TrackerJob] = []
        if flags.history { jobs.append(.history) }
        if flags.continueWatching { jobs.append(.continueWatching) }
        if flags.watchlist { jobs.append(.watchlist) }
        if flags.ratings { jobs.append(.ratings) }
        jobs.append(.dropped)
        return jobs
    }
}

/// What a failed Trakt token refresh means.
public enum TraktRefreshFailure: Equatable, Sendable {
    /// Network trouble, a timeout, rate limiting or a Trakt outage: try again
    /// later and keep the session.
    case transient
    /// Trakt refused the refresh token (400/401): the viewer has to sign in again.
    case signedOut

    /// `status` is the HTTP status, or nil when no response arrived.
    public static func classify(status: Int?) -> TraktRefreshFailure {
        guard let status else { return .transient }
        return status == 400 || status == 401 ? .signedOut : .transient
    }
}

public enum ScrobblePolicy {
    public static func allows(signedIn: Bool, enabled: Bool, isLive: Bool, isRecording: Bool, duration: Double) -> Bool {
        signedIn && enabled && !isLive && !isRecording && duration > 0
    }

    /// `fraction` is 0...1. Trakt wants 0...100.
    public static func clampedPercent(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return 0 }
        return min(100, max(0, fraction * 100))
    }
}
