import Foundation
import GlassCore

// MARK: - Trakt (§9.2)

/// Two-way watched history, playback progress → Continue Watching,
/// watchlist ↔ Library, ratings, dropped shows. Per profile, skipped during playback.
@MainActor
enum TraktSync {
    private static var running = false

    static func sync() async {
        guard !PlayerPresenter.shared.hasPlayback else { return }
        let stores = AppStores.shared
        let flags = stores.traktFlags.value
        let jobs = TrackerSyncPlan.jobs(
            signedIn: stores.trakt.isSignedIn,
            needsReconnect: stores.trakt.needsReconnect,
            busy: running,
            flags: TrackerFlagsSnapshot(
                history: flags.syncHistory,
                continueWatching: flags.syncContinueWatching,
                watchlist: flags.syncWatchlist,
                ratings: flags.syncRatings,
                scrobble: flags.scrobble
            )
        )
        guard !jobs.isEmpty else { return }
        running = true
        defer { running = false }
        do {
            if jobs.contains(.history) { try await history() }
            if jobs.contains(.continueWatching) { try await playback() }
            if jobs.contains(.watchlist) { try await watchlist() }
            if jobs.contains(.ratings) { try await ratings() }
            if jobs.contains(.dropped) { try await dropped() }
            guard !PlayerPresenter.shared.hasPlayback else { return }
            stores.trakt.lastSync = Date()
            stores.trakt.lastError = nil
        } catch {
            stores.trakt.lastError = error.localizedDescription
        }
    }

    private static func ids(_ item: [String: Any]?) -> String? {
        guard let ids = item?["ids"] as? [String: Any] else { return nil }
        return ids["imdb"] as? String ?? (ids["tmdb"] as? Int).map { "tmdb:\($0)" }
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func date(_ s: Any?) -> Date {
        guard let s = s as? String else { return Date() }
        return iso.date(from: s) ?? DateParsing.isoNoFraction.date(from: s) ?? Date()
    }

    // MARK: Watched history

    private static func history() async throws {
        let stores = AppStores.shared
        let watched = stores.watched
        // Pull.
        var remote: [WatchedItem] = []
        guard !PlayerPresenter.shared.hasPlayback else { return }
        let (movies, _) = try await TraktService.request("/sync/watched/movies")
        for m in movies as? [[String: Any]] ?? [] {
            guard let id = ids(m["movie"] as? [String: Any]) else { continue }
            remote.append(WatchedItem(id: id, metaID: id, type: "movie", watchedAt: date(m["last_watched_at"]),
                                      name: (m["movie"] as? [String: Any])?["title"] as? String))
        }
        guard !PlayerPresenter.shared.hasPlayback else { return }
        let (shows, _) = try await TraktService.request("/sync/watched/shows")
        for s in shows as? [[String: Any]] ?? [] {
            let show = s["show"] as? [String: Any]
            guard let id = ids(show) else { continue }
            for season in s["seasons"] as? [[String: Any]] ?? [] {
                guard let sn = season["number"] as? Int, sn > 0 else { continue }
                for ep in season["episodes"] as? [[String: Any]] ?? [] {
                    guard let en = ep["number"] as? Int else { continue }
                    remote.append(WatchedItem(id: "\(id):\(sn):\(en)", metaID: id, type: "series", season: sn, episode: en,
                                              watchedAt: date(ep["last_watched_at"]), name: show?["title"] as? String))
                }
            }
        }
        let remoteIDs = Set(remote.map(\.id))
        watched.mergeFromTracker(remote)

        // Push local marks Trakt doesn't have (imdb ids only), each once (T2):
        // Trakt never lists some back (specials, renumbered episodes, shows it
        // only knows by TMDB id) and every POST adds another play there.
        let profile = ProfileScope.current
        let sent = TraktLedgers.load([String: Date].self, TraktLedgers.history, profile: profile) ?? [:]
        let localMarks = watched.items.values.map { TraktHistoryLedger.Mark(id: $0.id, watchedAt: $0.watchedAt) }
        let candidates = watched.items.values.filter { $0.metaID.hasPrefix("tt") }
        let due = Set(TraktHistoryLedger.toSend(local: candidates.map { TraktHistoryLedger.Mark(id: $0.id, watchedAt: $0.watchedAt) },
                                                remoteIDs: remoteIDs, sent: sent).map(\.id))
        let missing = candidates.filter { due.contains($0.id) }
        var posted: [TraktHistoryLedger.Mark] = []
        defer {
            // Only what Trakt accepted is remembered: a failed POST throws
            // before `posted` is filled, so those marks go again next pass.
            let next = TraktHistoryLedger.updated(sent: sent, posted: posted, local: localMarks)
            if next != sent, ProfileScope.current == profile {
                TraktLedgers.save(next, TraktLedgers.history, profile: profile)
            }
        }
        if !missing.isEmpty {
            var movieBody: [[String: Any]] = []
            var showMap: [String: [Int: [[String: Any]]]] = [:]
            for w in missing {
                let at = iso.string(from: w.watchedAt)
                if let s = w.season, let e = w.episode {
                    showMap[w.metaID, default: [:]][s, default: []].append(["number": e, "watched_at": at])
                } else {
                    movieBody.append(["ids": ["imdb": w.metaID], "watched_at": at])
                }
            }
            let showBody: [[String: Any]] = showMap.map { id, seasons in
                ["ids": ["imdb": id], "seasons": seasons.map { ["number": $0.key, "episodes": $0.value] }]
            }
            try await TraktService.request("/sync/history", method: "POST", body: ["movies": movieBody, "shows": showBody])
            posted = missing.map { TraktHistoryLedger.Mark(id: $0.id, watchedAt: $0.watchedAt) }
        }
        // Removals made here.
        let removed = watched.removed.ids.keys.filter { remoteIDs.contains($0) }
        if !removed.isEmpty {
            var movies: [[String: Any]] = []
            var showMap: [String: [Int: [[String: Any]]]] = [:]
            for id in removed {
                let parts = id.split(separator: ":").map(String.init)
                if parts.count >= 3, let s = Int(parts[parts.count - 2]), let e = Int(parts[parts.count - 1]) {
                    showMap[parts.dropLast(2).joined(separator: ":"), default: [:]][s, default: []].append(["number": e])
                } else {
                    movies.append(["ids": ["imdb": id]])
                }
            }
            let shows: [[String: Any]] = showMap.map { id, seasons in
                ["ids": ["imdb": id], "seasons": seasons.map { ["number": $0.key, "episodes": $0.value] }]
            }
            try await TraktService.request("/sync/history/remove", method: "POST", body: ["movies": movies, "shows": shows])
        }
    }

    // MARK: Playback progress → Continue Watching

    private static func playback() async throws {
        guard !PlayerPresenter.shared.hasPlayback else { return }
        let (obj, _) = try await TraktService.request("/sync/playback?extended=full")
        var rows: [WatchProgress] = []
        for item in obj as? [[String: Any]] ?? [] {
            let pct = (item["progress"] as? Double ?? 0) / 100
            let at = date(item["paused_at"])
            if item["type"] as? String == "movie" {
                let m = item["movie"] as? [String: Any]
                guard let id = ids(m) else { continue }
                let dur = Double((m?["runtime"] as? Int ?? 120) * 60)
                rows.append(WatchProgress(id: id, metaID: id, type: "movie", position: dur * pct, duration: dur, updatedAt: at,
                                          name: m?["title"] as? String ?? "", poster: id.hasPrefix("tt") ? TraktService.posterURL(imdb: id) : nil,
                                          background: id.hasPrefix("tt") ? TraktService.backdropURL(imdb: id) : nil))
            } else {
                let show = item["show"] as? [String: Any], ep = item["episode"] as? [String: Any]
                guard let id = ids(show), let s = ep?["season"] as? Int, let e = ep?["number"] as? Int else { continue }
                let dur = Double((ep?["runtime"] as? Int ?? show?["runtime"] as? Int ?? 45) * 60)
                rows.append(WatchProgress(id: "\(id):\(s):\(e)", metaID: id, type: "series", videoID: "\(id):\(s):\(e)", season: s, episode: e,
                                          position: dur * pct, duration: dur, updatedAt: at, name: show?["title"] as? String ?? "",
                                          poster: id.hasPrefix("tt") ? TraktService.posterURL(imdb: id) : nil,
                                          background: id.hasPrefix("tt") ? TraktService.backdropURL(imdb: id) : nil,
                                          episodeTitle: ep?["title"] as? String))
            }
        }
        AppStores.shared.progress.mergeFromTracker(rows)
    }

    /// "Clear Trakt Continue Watching": removes every playback entry on Trakt.
    static func clearPlayback() async {
        guard let (obj, _) = try? await TraktService.request("/sync/playback") else { return }
        for item in obj as? [[String: Any]] ?? [] {
            if let id = item["id"] as? Int { _ = try? await TraktService.request("/sync/playback/\(id)", method: "DELETE") }
        }
    }

    // MARK: Watchlist ↔ Library

    private static func watchlist() async throws {
        let library = AppStores.shared.library
        var remote: [(MetaItem, Date)] = []
        for (path, type) in [("/sync/watchlist/movies", "movie"), ("/sync/watchlist/shows", "series")] {
            guard !PlayerPresenter.shared.hasPlayback else { return }
            let (obj, _) = try await TraktService.request(path)
            for item in obj as? [[String: Any]] ?? [] {
                let key = type == "movie" ? "movie" : "show"
                if let meta = TraktService.meta(fromTraktItem: item[key] as? [String: Any] ?? [:], type: type) {
                    remote.append((meta, date(item["listed_at"])))
                }
            }
        }
        let remoteIDs = Set(remote.map(\.0.id))
        // T6: a title Glass saw on the Trakt watchlist that is gone now was
        // removed on trakt.tv. Remove it here (a normal removal, so the
        // account hears too) instead of POSTing it back. Before the first
        // pass nothing is taken for a removal.
        let profile = ProfileScope.current
        let known = TraktLedgers.load([String].self, TraktLedgers.watchlist, profile: profile).map(Set.init)
        let plan = TraktWatchlistMerge.plan(local: library.items.map(\.meta.id), remote: remoteIDs, known: known)
        for id in plan.removeHere { library.remove(id) }
        library.mergeFromTracker(remote)
        // Push additions made here.
        let pushSet = Set(plan.push)
        let missing = library.items.filter { pushSet.contains($0.meta.id) }
        if !missing.isEmpty {
            let movies = missing.filter { $0.meta.type == "movie" }.map { ["ids": ["imdb": $0.meta.id]] }
            let shows = missing.filter { $0.meta.type != "movie" }.map { ["ids": ["imdb": $0.meta.id]] }
            try await TraktService.request("/sync/watchlist", method: "POST", body: ["movies": movies, "shows": shows])
        }
        let removed = library.removed.ids.keys.filter { remoteIDs.contains($0) }
        if !removed.isEmpty {
            let list = removed.map { ["ids": ["imdb": $0]] }
            try await TraktService.request("/sync/watchlist/remove", method: "POST", body: ["movies": list, "shows": list])
        }
        guard ProfileScope.current == profile else { return }
        let next = TraktWatchlistMerge.known(remote: remoteIDs, pushed: missing.map(\.meta.id), removedThere: Array(removed))
        TraktLedgers.save(next.sorted(), TraktLedgers.watchlist, profile: profile)
    }

    // MARK: Ratings

    private static func ratings() async throws {
        let store = AppStores.shared.ratings
        var remote: [String: Int] = [:]
        for (path, key) in [("/sync/ratings/movies", "movie"), ("/sync/ratings/shows", "show")] {
            guard !PlayerPresenter.shared.hasPlayback else { return }
            let (obj, _) = try await TraktService.request(path)
            for item in obj as? [[String: Any]] ?? [] {
                if let id = ids(item[key] as? [String: Any]), let r = item["rating"] as? Int { remote[id] = r }
            }
        }
        // T6: a rating changed or removed on trakt.tv (the local one still
        // equals what both sides last agreed) is taken from Trakt; one
        // changed here goes up; Trakt's fill in the rest.
        let profile = ProfileScope.current
        let agreed = TraktLedgers.load([String: Int].self, TraktLedgers.ratings, profile: profile)
        let result = TraktRatingsMerge.reconcile(local: store.ratings, remote: remote, agreed: agreed)
        if !result.push.isEmpty {
            let list = result.push.map { ["ids": ["imdb": $0.key], "rating": $0.value] as [String: Any] }
            try await TraktService.request("/sync/ratings", method: "POST", body: ["movies": list, "shows": list])
        }
        guard ProfileScope.current == profile else { return }
        store.applyRemote(result.merged)
        TraktLedgers.save(result.agreed(remote: remote), TraktLedgers.ratings, profile: profile)
    }

    private static func dropped() async throws {
        guard !PlayerPresenter.shared.hasPlayback else { return }
        let (obj, _) = try await TraktService.request("/users/hidden/dropped?type=show&limit=200")
        let dropped = Set((obj as? [[String: Any]] ?? []).compactMap { ids($0["show"] as? [String: Any]) })
        AppStores.shared.watched.droppedShows = dropped
    }
}

/// Per-profile memory of what Glass last agreed with Trakt (T2, T6).
/// Cleared when the profile's Trakt account changes or the profile is deleted.
@MainActor
enum TraktLedgers {
    static let history = "trakt.historySent.v1"
    static let watchlist = "trakt.watchlistKnown.v1"
    static let ratings = "trakt.ratingsAgreed.v1"

    static func load<T: Decodable>(_ type: T.Type, _ base: String, profile: Int) -> T? {
        Persistence.load(type, key: Persistence.key(base, profile: profile))
    }

    static func save<T: Encodable>(_ value: T, _ base: String, profile: Int) {
        Persistence.saveScoped(value, base: base, profile: profile)
    }

    static func clear(profile: Int) {
        for base in [history, watchlist, ratings] {
            Persistence.set(nil, forKey: Persistence.key(base, profile: profile))
        }
    }
}
