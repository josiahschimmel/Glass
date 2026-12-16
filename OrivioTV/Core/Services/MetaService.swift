import Foundation
import Combine
import GlassCore

/// Resolves full metadata for a title: add-on meta first (in the user's add-on
/// order), then TMDB when a key is set.
@MainActor
enum MetaService {
    static func fetch(_ meta: MetaItem) async -> MetaItem {
        var target = meta
        target.id = MetaItem.canonicalShowID(meta.id)
        if target.id.hasPrefix("tmdb:") { target = await TMDBService.canonicalize(target) }
        let addons = AppStores.shared.addons.enabled
        let candidates = addons.filter { $0.manifest.handles("meta", type: target.type, id: target.id) }
        var found: MetaItem?
        for addon in candidates {
            if let m = try? await AddonClient.meta(addon, type: target.type, id: target.id), !m.name.isEmpty {
                found = m
                break
            }
        }
        // Some catalogs label shows "movie" or vice versa — try the other type with Cinemeta.
        if found == nil, target.id.hasPrefix("tt") {
            let alt = target.isSeries ? "movie" : "series"
            for addon in addons where addon.manifest.handles("meta", type: alt, id: target.id) {
                if let m = try? await AddonClient.meta(addon, type: alt, id: target.id), !m.name.isEmpty { found = m; break }
            }
        }
        var result = found.map { $0.merged(with: target) } ?? target
        if result.poster == nil { result.poster = meta.poster }
        if result.isSeries, result.videos.isEmpty, AppStores.shared.tmdb.value.isUsable,
           let (tid, isTV) = await TMDBService.resolve(result), isTV {
            let seasons = await TMDBService.seasonCount(tvID: tid)
            result.videos = await TMDBService.episodes(tvID: tid, seasons: seasons)
            result.tmdbID = tid
        }
        return result
    }

    /// Lightweight cached fetch used for Next Up / CW enrichment.
    private struct ShowKey: Hashable {
        let profile: Int
        let type: String
        let id: String
        let manifests: [String]
        /// The LRU cache's key: every field, so a profile or add-on change misses.
        var cacheKey: String { "\(profile)|\(type)|\(id)|" + manifests.joined(separator: "\n") }
    }

    /// LRU, 1 h (perf item 5): a full cache drops its least recently used show,
    /// not all 120 at once.
    private static let showCache = ResponseCache<MetaItem>(capacity: 120, ttl: 3600)
    private static var loading: [ShowKey: Task<MetaItem, Never>] = [:]

    static func cachedShow(_ id: String, type: String = "series") async -> MetaItem? {
        guard !Task.isCancelled else { return nil }
        let key = ShowKey(profile: ProfileScope.current, type: type, id: id,
                          manifests: AppStores.shared.addons.enabled.map(\.manifestURL))
        if let m = showCache.get(key.cacheKey) { return m }
        // A new history revision may still need the exact same metadata. The
        // producer owns cleanup so a cancelled waiter cannot discard its result.
        let task: Task<MetaItem, Never>
        if let existing = loading[key] {
            task = existing
        } else {
            task = Task {
                let m = await fetch(MetaItem(id: id, type: type, name: ""))
                loading[key] = nil
                if !m.name.isEmpty, key.profile == ProfileScope.current {
                    showCache.set(key.cacheKey, m)
                }
                return m
            }
            loading[key] = task
        }
        let m = await task.value
        guard !Task.isCancelled, key.profile == ProfileScope.current, !m.name.isEmpty else { return nil }
        return m
    }
}

// MARK: - Continue Watching / Next Up

struct ContinueWatchingItem: Identifiable, Hashable {
    var id: String
    var meta: MetaItem
    var video: MetaVideo?
    var progress: WatchProgress?
    var isNextUp: Bool
    /// Episodes aired since the viewer started the show that they haven't watched (derived, never synced).
    var newEpisodes: Int
    var upcoming: String?

    var fraction: Double { progress?.fraction ?? 0 }

    var caption: String {
        if let v = video { return v.episodeLine }
        if let p = progress, let code = p.episodeCode { return "\(code) · \(p.episodeTitle ?? "")" }
        return meta.typeLabel
    }

    var image: String? { meta.background ?? meta.poster }

    // The resolved add-on metadata can have a different ID from the history row.
    var storedShowID: String { id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? meta.id }

    @MainActor
    func allowsActions(watched: WatchedStore, progress: ProgressStore) -> Bool {
        !isNextUp || Self.eligible(video, showID: storedShowID, watched: watched, progress: progress)
    }

    @MainActor
    static func eligible(_ video: MetaVideo?, showID: String, watched: WatchedStore, progress: ProgressStore) -> Bool {
        NextUpEligibility.allowsActions(videoID: video?.id, showID: showID, season: video?.season,
                                        episode: video?.episode, isWatched: { watched.isWatched($0) },
                                        isFinished: { progress.progress(for: $0)?.isFinished == true })
    }

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.fraction == b.fraction && a.newEpisodes == b.newEpisodes &&
            a.video?.id == b.video?.id && a.meta == b.meta && a.caption == b.caption && a.upcoming == b.upcoming
    }
    func hash(into h: inout Hasher) { h.combine(id) }
}

@MainActor
enum ContinueWatchingBuilder {
    // Home, Movies and Shows project the same build. Replayed publisher values
    // and separate debounce deadlines must not start another set of lookups.
    struct Revision: Equatable {
        let profile: Int
        let progress: UInt64
        let removals: Int
        let watched: UInt64
        let dropped: Set<String>
        let sort: ContinueWatchingSort
        let thumbnails: Bool
        let furthest: Bool
        let unaired: Bool
        let recommendations: Bool
        let banners: Bool
        let pinned: Bool
        let addons: [InstalledAddon]
        let tmdb: TMDBSettings

        @MainActor init(_ stores: AppStores) {
            profile = ProfileScope.current
            progress = stores.progress.entriesRevision
            removals = stores.progress.removalRevision
            watched = stores.watched.itemsRevision
            dropped = stores.watched.droppedShows
            let home = stores.home.value
            sort = home.cwSort
            thumbnails = home.episodeThumbnails
            furthest = home.nextUpFromFurthest
            unaired = home.showUnairedNextUp
            recommendations = home.afterWatchingRows
            banners = home.posterBanners
            pinned = stores.profiles.active.pinEnabled
            addons = stores.addons.enabled
            tmdb = stores.tmdb.value
        }
    }

    @MainActor
    final class Build {
        let revision: Revision
        let local: [ContinueWatchingItem]
        let candidates: [String: Date]
        let created = Date()
        private(set) var retry = NextUpRetry()
        @Published private(set) var merged: [ContinueWatchingItem]?

        init(revision: Revision, local: [ContinueWatchingItem], candidates: [String: Date]) {
            self.revision = revision
            self.local = local
            self.candidates = candidates
        }

        func isCurrent(_ stores: AppStores, attempt: Int? = nil) -> Bool {
            ContinueWatchingBuilder.current === self && revision == Revision(stores)
                && (attempt == nil || attempt == retry.retryCount)
        }

        func retryIfNeeded(stores: AppStores, explicit: Bool) {
            guard isCurrent(stores) else { return }
            let ids = retry.beginRetry(at: Date(), explicit: explicit)
            guard !ids.isEmpty else { return }
            lookup(ids.sorted(), stores: stores)
        }

        private func metadata(_ id: String, stores: AppStores) async -> MetaItem? {
            guard isCurrent(stores) else { return nil }
            return await MetaService.cachedShow(id)
        }

        // Each pass updates the same publisher for all mounted scopes. Keep
        // successful cards while missing metadata is being retried.
        func lookup(_ ids: [String], stores: AppStores) {
            Task { @MainActor in
                let fetched = await boundedConcurrentMap(ids, limit: 6) { id in
                    (id, await self.metadata(id, stores: stores))
                }
                guard self.isCurrent(stores) else {
                    if ContinueWatchingBuilder.current === self { ContinueWatchingBuilder.current = nil }
                    return
                }
                let home = stores.home.value
                var suggestions = self.merged?.filter(\.isNextUp) ?? []
                var failures = Set<String>()
                for (show, meta) in fetched {
                    guard let meta else { failures.insert(show); continue }
                    guard let next = ContinueWatchingBuilder.nextEpisode(meta: meta, watched: stores.watched,
                                                                         progress: stores.progress, home: home, nextUpShowID: show),
                          next.hasAired || home.showUnairedNextUp else { continue }
                    var m = meta.preview
                    if home.episodeThumbnails, let t = next.thumbnail { m.background = t }
                    let newCount = ContinueWatchingBuilder.newEpisodeCount(meta: meta, watched: stores.watched)
                    suggestions.append(ContinueWatchingItem(id: "nu:\(show)", meta: m, video: next, progress: nil,
                                                           isNextUp: true, newEpisodes: newCount,
                                                           upcoming: next.hasAired ? nil : next.countdownPill))
                }
                self.retry.finish(failedIDs: failures, at: Date())
                self.merged = ContinueWatchingBuilder.merge(self.local, suggestions, dates: self.candidates, sort: home.cwSort)
            }
        }

        // Keep the focus target during a lookup, including a retryable failure.
        // Only the on-screen row gets these cards. Removed or dismissed shows
        // and successful lookups with no next episode leave the row.
        func visible(retaining previous: [ContinueWatchingItem], merged: [ContinueWatchingItem]? = nil) -> [ContinueWatchingItem] {
            let kept = previous.filter {
                $0.isNextUp && candidates[$0.storedShowID] != nil
                    && (merged == nil || retry.failedIDs.contains($0.storedShowID))
            }
            guard !kept.isEmpty else { return merged ?? local }
            let confirmed = merged?.filter(\.isNextUp) ?? []
            return ContinueWatchingBuilder.merge(local, confirmed + kept, dates: candidates, sort: revision.sort)
        }
    }

    private static var current: Build?

    static func build(stores: AppStores, explicitRetry: Bool = false) -> Build {
        let revision = Revision(stores)
        if let current, current.revision == revision,
           current.retry.isRunning || Date().timeIntervalSince(current.created) < 3600 {
            current.retryIfNeeded(stores: stores, explicit: explicitRetry)
            return current
        }
        let progress = stores.progress
        let watched = stores.watched
        let home = stores.home.value
        var items: [ContinueWatchingItem] = []
        var seenShows = Set<String>()
        // 1. In-progress rows.
        for p in progress.inProgress {
            seenShows.insert(p.metaID)
            var meta = p.meta
            var video: MetaVideo?
            if let s = p.season, let e = p.episode {
                video = MetaVideo(id: p.videoID ?? p.id, title: p.episodeTitle ?? "", season: s, episode: e,
                                  thumbnail: p.episodeThumbnail)
            }
            if home.episodeThumbnails, let thumb = p.episodeThumbnail { meta.background = thumb }
            items.append(ContinueWatchingItem(id: "cw:\(p.metaID)", meta: meta, video: video, progress: p,
                                              isNextUp: false, newEpisodes: 0, upcoming: nil))
        }
        // 2. Next Up for shows whose last episode was finished.
        var candidates: [(String, Date)] = []
        var byShow: [String: Date] = [:]
        for w in watched.items.values where w.season != nil && MetaItem.isOnDemandType(w.type) {
            if let cur = byShow[w.metaID], cur >= w.watchedAt { continue }
            byShow[w.metaID] = w.watchedAt
        }
        for p in progress.entries.values where p.isFinished && p.isEpisode && MetaItem.isOnDemandType(p.type) {
            if let cur = byShow[p.metaID], cur >= p.updatedAt { continue }
            byShow[p.metaID] = p.updatedAt
        }
        for (show, date) in byShow where !seenShows.contains(show) && !watched.droppedShows.contains(show) {
            if let dismissed = progress.dismissedNextUp[show], dismissed >= date { continue }
            if let at = progress.removed.ids[show], at >= date { continue }
            candidates.append((show, date))
        }
        candidates.sort { $0.1 > $1.1 }
        let limited = Array(candidates.prefix(32))
        let dates = Dictionary(uniqueKeysWithValues: limited)
        let build = Build(revision: revision, local: items, candidates: dates)
        current = build
        build.lookup(limited.map { $0.0 }, stores: stores)
        return build
    }

    private static func merge(_ local: [ContinueWatchingItem], _ nextUp: [ContinueWatchingItem],
                              dates: [String: Date], sort: ContinueWatchingSort) -> [ContinueWatchingItem] {
        ContinueWatchingOrder.merge(local: local, nextUp: nextUp, streaming: sort == .streaming,
                                    titleID: { $0.meta.id },
                                    date: { $0.progress?.updatedAt ?? dates[$0.storedShowID] ?? .distantPast })
    }

    /// The next episode after the last finished one (or after the furthest, when enabled).
    static func nextEpisode(meta: MetaItem, watched: WatchedStore, progress: ProgressStore, home: HomeSettings,
                            nextUpShowID: String? = nil) -> MetaVideo? {
        let eps = meta.orderedEpisodes
        guard !eps.isEmpty else { return nil }
        var anchor: (Int, Int)?
        if home.nextUpFromFurthest {
            anchor = watched.furthestEpisode(of: meta.id)
        } else if let recent = watched.mostRecentEpisode(of: meta.id), let s = recent.season, let e = recent.episode {
            anchor = (s, e)
        }
        let finished = progress.showEntries(meta.id).filter(\.isFinished).max { $0.updatedAt < $1.updatedAt }
        if let f = finished, let s = f.season, let e = f.episode {
            if anchor == nil || (!home.nextUpFromFurthest && (watched.mostRecentEpisode(of: meta.id)?.watchedAt ?? .distantPast) < f.updatedAt) {
                anchor = (s, e)
            }
        }
        guard let (s, e) = anchor, let idx = eps.firstIndex(where: { $0.season == s && $0.episode == e }) else { return nil }
        for v in eps[(idx + 1)...] where !watched.isWatched(v.id) {
            if let nextUpShowID, !ContinueWatchingItem.eligible(v, showID: nextUpShowID, watched: watched, progress: progress) {
                continue
            }
            return v
        }
        return nil
    }

    /// Count of episodes aired since the viewer started the show that they haven't watched.
    static func newEpisodeCount(meta: MetaItem, watched: WatchedStore) -> Int {
        let marks = watched.watchedEpisodes(of: meta.id)
        guard let started = marks.map(\.watchedAt).min() else { return 0 }
        return meta.orderedEpisodes.filter { v in
            guard let r = v.released else { return false }
            return r > started && r <= Date() && !watched.isWatched(v.id)
        }.count
    }

    /// Detail's series Play target: the most recently updated in-progress
    /// episode (unless a later one was since marked watched) → next after
    /// furthest watched (if enabled) → first unwatched aired → first episode.
    static func playTarget(meta: MetaItem, watched: WatchedStore, progress: ProgressStore, home: HomeSettings) -> (MetaVideo, WatchProgress?)? {
        let eps = meta.orderedEpisodes
        guard !eps.isEmpty else { return nil }
        if let p = progress.showEntries(meta.id).first(where: { $0.isResumable }),
           let v = eps.first(where: { $0.id == p.id || ($0.season == p.season && $0.episode == p.episode) }) {
            let laterWatched = watched.watchedEpisodes(of: meta.id).contains { w in
                guard let s = w.season, let e = w.episode, let ps = p.season, let pe = p.episode else { return false }
                return (s, e) > (ps, pe) && w.watchedAt > p.updatedAt
            }
            if !laterWatched { return (v, p) }
        }
        if let next = nextEpisode(meta: meta, watched: watched, progress: progress, home: home), next.hasAired {
            return (next, progress.progress(for: next.id))
        }
        if let first = eps.first(where: { $0.hasAired && !watched.isWatched($0.id) }) {
            return (first, progress.progress(for: first.id))
        }
        return (eps[0], progress.progress(for: eps[0].id))
    }
}
