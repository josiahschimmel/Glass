import Foundation

// MARK: - Stremio / Glass account

/// What a signed-in account sync pulls. Light sync (during playback) is
/// Continue Watching, watched history, and the library. A full sync adds
/// profiles, the manifest list, and the rest of the account.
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
    public static func scopes(signedIn: Bool, busy: Bool, light: Bool) -> [AccountSyncScope] {
        guard signedIn, !busy else { return [] }
        let playback: [AccountSyncScope] = [.watchProgress, .watched, .library]
        if light { return playback }
        return [.profiles, .addons, .collections, .homeCatalog, .profileSettings, .providerCredentials] + playback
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
