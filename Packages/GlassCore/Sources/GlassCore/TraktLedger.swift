import Foundation

// MARK: - T2: history Glass already sent

/// Every local watched mark Trakt didn't list back was POSTed to
/// `/sync/history` on every pass. Trakt never lists some of them back
/// (season-0 specials are skipped on pull, episodes it numbers differently,
/// shows it only knows by TMDB id), and each POST adds another play there.
///
/// The ledger remembers each mark sent, by id and watch time: a mark is sent
/// once, and again only if it is watched again (a new time).
public enum TraktHistoryLedger {
    public struct Mark: Equatable, Sendable {
        public var id: String
        public var watchedAt: Date

        public init(id: String, watchedAt: Date) {
            self.id = id
            self.watchedAt = watchedAt
        }
    }

    /// Marks to POST: missing from Trakt and not already sent at this time.
    public static func toSend(local: [Mark], remoteIDs: Set<String>, sent: [String: Date]) -> [Mark] {
        local.filter { mark in
            guard !remoteIDs.contains(mark.id) else { return false }
            guard let at = sent[mark.id] else { return true }
            return abs(at.timeIntervalSince(mark.watchedAt)) >= 1
        }
    }

    /// The ledger after a pass. `posted` is what Trakt accepted this pass.
    /// Entries for marks no longer here are dropped, so it stays small and an
    /// unmark-then-rewatch is sent again.
    public static func updated(sent: [String: Date], posted: [Mark], local: [Mark]) -> [String: Date] {
        let localIDs = Set(local.map(\.id))
        var out = sent.filter { localIDs.contains($0.key) }
        for mark in posted { out[mark.id] = mark.watchedAt }
        return out
    }
}

// MARK: - T6: watchlist and ratings changed on trakt.tv

/// Changes made on trakt.tv win. Glass remembers what it last agreed with
/// Trakt; something Trakt had and no longer has was removed there, and a
/// rating that differs while the local one is unchanged was edited there.
public enum TraktWatchlistMerge {
    public struct Plan: Equatable, Sendable {
        /// Library titles added here: POST to the Trakt watchlist.
        public var push: [String]
        /// Library titles removed on trakt.tv: remove here.
        public var removeHere: [String]

        public init(push: [String], removeHere: [String]) {
            self.push = push
            self.removeHere = removeHere
        }
    }

    /// `known` is the watchlist Glass last saw on Trakt (nil before the
    /// first pass, when nothing is treated as removed there).
    public static func plan(local: [String], remote: Set<String>, known: Set<String>?) -> Plan {
        var push: [String] = []
        var removeHere: [String] = []
        for id in local where !remote.contains(id) {
            if known?.contains(id) == true {
                removeHere.append(id)
            } else if id.hasPrefix("tt") {
                push.append(id)
            }
        }
        return Plan(push: push, removeHere: removeHere)
    }

    /// What Glass knows Trakt holds after the pass: Trakt's list, plus what
    /// it accepted from here, minus what was removed from here.
    public static func known(remote: Set<String>, pushed: [String], removedThere: [String]) -> Set<String> {
        remote.union(pushed).subtracting(removedThere)
    }
}

public enum TraktRatingsMerge {
    public struct Result: Equatable, Sendable {
        /// The ratings to keep here.
        public var merged: [String: Int]
        /// Local ratings to POST to Trakt.
        public var push: [String: Int]

        public init(merged: [String: Int], push: [String: Int]) {
            self.merged = merged
            self.push = push
        }

        /// What both sides hold once `push` is accepted: the next pass's
        /// `agreed`. A rating Trakt can't hold (no IMDb id) is never in it,
        /// so it is never taken for a removal there.
        public func agreed(remote: [String: Int]) -> [String: Int] {
            merged.filter { remote[$0.key] == $0.value || push[$0.key] == $0.value }
        }
    }

    /// `agreed` is the set both sides held after the last pass (nil before
    /// the first, when a differing local rating wins as it always did).
    /// - Same on both sides: kept.
    /// - Only Trakt changed it (local still equals the agreed value): Trakt's
    ///   rating, or none if it was removed there.
    /// - Changed here (or never agreed): local wins and is pushed (IMDb ids).
    /// - No local rating: Trakt's fills in.
    public static func reconcile(local: [String: Int], remote: [String: Int], agreed: [String: Int]?) -> Result {
        var merged = remote
        var push: [String: Int] = [:]
        for (id, value) in local {
            guard let theirs = remote[id] else {
                if let agreed, agreed[id] == value {
                    merged[id] = nil            // removed on trakt.tv
                } else {
                    merged[id] = value
                    if id.hasPrefix("tt") { push[id] = value }
                }
                continue
            }
            if theirs == value { continue }
            if let agreed, agreed[id] == value { continue }   // edited on trakt.tv: theirs stays
            merged[id] = value
            if id.hasPrefix("tt") { push[id] = value }
        }
        return Result(merged: merged, push: push)
    }
}
