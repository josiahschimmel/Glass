import SwiftUI
import Combine
import GlassCore

struct HomeRowDescriptor: Hashable, Codable {
    enum Kind: Hashable, Codable {
        case catalog(addonURL: String, type: String, catalogID: String)
        /// A ROWS-mode collection: its own row of folder tiles.
        case collection(String)
        /// Every non-ROWS collection shares one "Collections" row.
        case collectionsShared
        /// "Comedies to Watch After Ted Lasso": picks based on a finished title.
        case recommendation(basedOn: String)
    }
    var key: String
    var title: String
    var kind: Kind
    var addonName: String?
    var addonLogo: String?
    var numbered: Bool
    var supportsSkip: Bool
}

struct HomeRow: Identifiable, Equatable, Codable {
    var id: String { descriptor.key }
    var descriptor: HomeRowDescriptor
    var items: [MetaItem]
}

/// The focused title — what the backdrop and pinned header show. Its own
/// object, observed only by them: as part of `HomeFocusModel` (which the whole
/// page observes) every Left/Right rebuilt every row on Home.
@MainActor
final class HomeSpotlight: ObservableObject {
    @Published var item: MetaItem?
}

/// Home's layout focus: on the hero or in the rows, and which row. The page
/// observes this, so it publishes only on a real change — rows re-assign the
/// same row key on every focus move, and @Published fires even for equal
/// values (each one a full Home rebuild on an A8/A10X).
@MainActor
final class HomeFocusModel: ObservableObject {
    let spotlight = HomeSpotlight()

    /// Forwarded to the spotlight (deliberately not published here).
    var focusedItem: MetaItem? {
        get { spotlight.item }
        set { if newValue?.id != spotlight.item?.id { spotlight.item = newValue } }
    }

    private var _inRows = false
    var inRows: Bool {
        get { _inRows }
        set { guard newValue != _inRows else { return }; objectWillChange.send(); _inRows = newValue }
    }

    private var _focusedRowKey: String?
    /// The row that holds focus (set by the rows themselves).
    var focusedRowKey: String? {
        get { _focusedRowKey }
        set {
            guard newValue != _focusedRowKey else { return }
            objectWillChange.send()
            _focusedRowKey = newValue
            if newValue == _pendingRowKey { _pendingRowKey = nil }
        }
    }

    private var _pendingRowKey: String?
    /// A row we're moving to: positioned and enabled before focus lands there.
    var pendingRowKey: String? {
        get { _pendingRowKey }
        set { guard newValue != _pendingRowKey else { return }; objectWillChange.send(); _pendingRowKey = newValue }
    }

    /// The row the layout follows.
    var activeRowKey: String? { pendingRowKey ?? focusedRowKey }
}

/// Home shows everything; the Movies and TV Shows tabs are the same page
/// limited to one type.
enum HomeScope: String {
    case all, movies, shows

    func includes(type: String) -> Bool {
        switch self {
        case .all: return MetaItem.isOnDemandType(type)
        case .movies: return type == "movie"
        case .shows: return type == "series" || type == "anime"
        }
    }
}

@MainActor
final class HomeModel: ObservableObject {
    enum LoadState: Equatable { case idle, loading(String), loaded, failed }

    let scope: HomeScope

    init(scope: HomeScope = .all) {
        self.scope = scope
    }

    @Published private(set) var rows: [HomeRow] = []
    @Published private(set) var continueWatching: [ContinueWatchingItem] = []
    @Published private(set) var heroItems: [MetaItem] = []
    @Published private(set) var featured: [MetaItem] = []
    @Published private(set) var state: LoadState = .idle
    @Published private(set) var heroSourceKey: String?

    private var fingerprint = ""
    private var loadTask: Task<Void, Never>?
    private var cwBuild: ContinueWatchingBuilder.Build?
    private var cwSubscription: AnyCancellable?
    private var refreshTimer: Timer?

    private var cacheURL: URL {
        Persistence.cachesURL.appendingPathComponent("orivio-home-catalogs\(scope == .all ? "" : "-" + scope.rawValue).p\(ProfileScope.current).json")
    }

    // MARK: Descriptors

    func descriptors(stores: AppStores) -> [HomeRowDescriptor] {
        let home = stores.home
        var catalogRows: [HomeRowDescriptor] = []
        for addon in stores.addons.enabled {
            for cat in addon.manifest.catalogs where !cat.requiresExtra && !cat.isSearchOnly && scope.includes(type: cat.type) {
                let key = "\(addon.manifest.id)|\(cat.type)|\(cat.id)"
                let cfg = home.config(for: key)
                if cfg?.hidden == true { continue }
                let typeName = cat.type == "movie" ? "Movies" : (cat.type == "series" ? "Shows" : cat.type.capitalized)
                let base = cat.name.isEmpty ? cat.id : cat.name
                let title = cfg?.customTitle ?? (base.localizedCaseInsensitiveContains(typeName) ? base : "\(base) \(typeName)")
                let numberedDefault = false
                catalogRows.append(HomeRowDescriptor(
                    key: key, title: title, kind: .catalog(addonURL: addon.manifestURL, type: cat.type, catalogID: cat.id),
                    addonName: addon.displayName, addonLogo: addon.manifest.logo,
                    numbered: cfg?.numbered ?? numberedDefault, supportsSkip: cat.supportsSkip))
            }
        }
        let ordered = home.ordered(catalogRows.map(\.key))
        catalogRows = ordered.compactMap { k in catalogRows.first { $0.key == k } }
        catalogRows = Array(catalogRows.prefix(home.value.maxHomeRows))

        // Collections are always kept; "Pin to top" ones first.
        // Collections live on Home only.
        let collections = scope == .all ? stores.collections.visible(for: stores.profiles.active) : []
        var pinned: [HomeRowDescriptor] = []
        var unpinned: [HomeRowDescriptor] = []
        var hasShared = false
        for c in collections where !c.folders.isEmpty {
            if c.isRows {
                let d = HomeRowDescriptor(key: "collection:\(c.id)", title: c.title, kind: .collection(c.id), numbered: false, supportsSkip: false)
                if c.pinToTop { pinned.append(d) } else { unpinned.append(d) }
            } else {
                hasShared = true
            }
        }
        var result = pinned
        if hasShared {
            result.append(HomeRowDescriptor(key: "collections:shared", title: "Collections", kind: .collectionsShared, numbered: false, supportsSkip: false))
        }
        // Collection rows keep their saved position among catalog rows.
        let allKeys = home.ordered((catalogRows + unpinned).map(\.key))
        let byKey = Dictionary((catalogRows + unpinned).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        result += allKeys.compactMap { byKey[$0] }
        return result
    }

    private func makeFingerprint(stores: AppStores) -> String {
        let h = stores.home.value
        var parts: [String] = []
        for addon in stores.addons.enabled {
            parts.append(addon.manifestURL)
            for catalog in addon.manifest.catalogs {
                // Length prefixes keep punctuation in provider-supplied names unambiguous.
                parts.append([catalog.type, catalog.id, catalog.name].map { "\($0.utf8.count):\($0)" }.joined())
            }
        }
        parts.append(h.rows.map { "\($0.key)\($0.hidden)\($0.customTitle ?? "")\($0.numbered.map(String.init) ?? "")" }.joined())
        parts.append("\(h.hideUnreleased)\(h.posterBanners)\(h.heroSource ?? "")\(h.maxHomeRows)")
        parts.append(stores.collections.visible(for: stores.profiles.active).map { "\($0.id)\($0.folders.count)\($0.viewMode)\($0.pinToTop)" }.joined())
        parts.append("\(stores.tmdb.value.isUsable)\(stores.trakt.isSignedIn)\(ProfileScope.current)")
        return parts.joined(separator: "|")
    }

    // MARK: Loading

    func loadIfNeeded(stores: AppStores) {
        let fp = makeFingerprint(stores: stores)
        if fp == fingerprint, state == .loaded || isLoading {
            refreshContinueWatching(stores: stores)
            return
        }
        fingerprint = fp
        load(stores: stores)
    }

    private var isLoading: Bool { if case .loading = state { return true }; return false }

    private func load(stores: AppStores, retryNextUp: Bool = false) {
        loadTask?.cancel()
        let descriptors = descriptors(stores: stores)
        // Paint from the disk cache first (stale-while-revalidate). The decode runs
        // off the main thread: ~30 rows of metadata held launch up on an A8.
        let url = cacheURL
        let fromCache = rows.isEmpty && FileManager.default.fileExists(atPath: url.path)
        if rows.isEmpty, !fromCache { state = .loading("Loading catalogs…") }
        let home = stores.home.value
        loadTask = Task { [weak self] in
            var cached: [HomeRow]?
            if fromCache {
                cached = await Task.detached(priority: .userInitiated) { Persistence.loadFile([HomeRow].self, url: url) }.value
            }
            guard let self, !Task.isCancelled else { return }
            func prepare(_ raw: [MetaItem]) -> [MetaItem] {
                HomeCatalogBatch.firstUnique(raw, limit: 30, id: \.id) { item in
                    guard item.isOnDemand else { return nil } // Includes pre-update disk snapshots.
                    if home.hideUnreleased && item.isUnreleased { return nil }
                    return item.withPoster(banners: home.posterBanners)
                }
            }
            let catalogDescriptors = descriptors.filter { if case .catalog = $0.kind { return true }; return false }
            let valid = Set(catalogDescriptors.map(\.kind))
            var prepared: [String: [MetaItem]] = [:]
            for row in cached ?? self.rows where valid.contains(row.descriptor.kind) {
                prepared[row.id] = prepare(row.items)
            }
            let hasCachedItems = prepared.values.contains { !$0.isEmpty }
            if fromCache {
                if hasCachedItems {
                    self.apply(descriptors: descriptors, prepared: prepared, home: home, final: false)
                } else {
                    self.state = .loading("Loading catalogs…")
                }
            }
            var batch = HomeCatalogBatch(hasVisibleCatalog: hasCachedItems, now: ProcessInfo.processInfo.systemUptime)
            // Retain a visible fallback until final publication if a catalog returns empty.
            // A failed request leaves the cached row in place even at completion.
            var emptyKeys = Set<String>()
            let addonsByURL = Dictionary(stores.addons.addons.map { ($0.manifestURL, $0) }, uniquingKeysWith: { a, _ in a })
            await withTaskGroup(of: (String, [MetaItem]?).self) { group in
                var iterator = catalogDescriptors.makeIterator()
                let limit = PerformanceProfile.homeFetchConcurrency
                func addNext() {
                    guard let d = iterator.next(), case .catalog(let url, let type, let catID) = d.kind,
                          let addon = addonsByURL[url] else { return }
                    group.addTask {
                        let items = try? await AddonClient.catalog(addon, type: type, id: catID)
                        return (d.key, items)
                    }
                }
                for _ in 0..<limit { addNext() }
                while let (key, items) = await group.next() {
                    if Task.isCancelled { group.cancelAll(); return }
                    addNext()
                    guard let items else { continue }
                    let row = prepare(items)
                    if row.isEmpty {
                        emptyKeys.insert(key)
                    } else {
                        prepared[key] = row
                        emptyKeys.remove(key)
                    }
                    if batch.shouldFlush(hasItems: !row.isEmpty, now: ProcessInfo.processInfo.systemUptime) {
                        self.apply(descriptors: descriptors, prepared: prepared, home: home, final: false)
                        if self.state != .loading("Loading artwork…") { self.state = .loading("Loading artwork…") }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            for key in emptyKeys { prepared[key] = nil }
            self.apply(descriptors: descriptors, prepared: prepared, home: home, final: true)
            self.state = (self.rows.isEmpty && self.continueWatching.isEmpty) ? .failed : .loaded
            let toSave = self.rows.filter { if case .catalog = $0.descriptor.kind { return true }; return false }
            Task.detached(priority: .utility) { Persistence.saveFile(toSave, url: url) }
        }
        refreshContinueWatching(stores: stores, explicitRetry: retryNextUp)
        scheduleAutoRefresh(stores: stores)
    }

    private func apply(descriptors: [HomeRowDescriptor], prepared: [String: [MetaItem]], home: HomeSettings, final: Bool) {
        var out: [HomeRow] = []
        for d in descriptors {
            switch d.kind {
            case .catalog:
                guard let items = prepared[d.key], !items.isEmpty else { continue }
                out.append(HomeRow(descriptor: d, items: items))
            case .collection, .collectionsShared, .recommendation:
                out.append(HomeRow(descriptor: d, items: []))
            }
        }
        if out != rows { rows = out }
        recomputeHero(home: home, final: final)
    }

    private func recomputeHero(home: HomeSettings, final: Bool) {
        let catalogRows = rows.filter { if case .catalog = $0.descriptor.kind { return !$0.items.isEmpty }; return false }
        let key = HomeCatalogBatch.heroKey(available: catalogRows.map(\.id), preferred: home.heroSource,
                                           current: heroSourceKey, final: final)
        let source = catalogRows.first { $0.id == key }
        if heroSourceKey != key { heroSourceKey = key }
        let newHero = Array((source?.items ?? []).filter { $0.background != nil || $0.poster != nil }.prefix(10))
        if newHero.map(\.id) != heroItems.map(\.id) {
            heroItems = newHero
            ImagePipeline.shared.prefetch(newHero.prefix(3).compactMap { ($0.background ?? $0.poster).flatMap(URL.init(string:)) },
                                          maxPixel: ImageSize.backdrop)
        }
        let featuredSource = catalogRows.first { $0.id != source?.id }
        let f = home.featuredSection ? Array((featuredSource?.items ?? []).prefix(6)) : []
        let newFeatured = f.count >= 2 ? f : []
        if newFeatured.map(\.id) != featured.map(\.id) { featured = newFeatured }
    }

    func refreshContinueWatching(stores: AppStores, explicitRetry: Bool = false) {
        // Recommendation rows switched off: drop them now rather than after the next merge.
        if !stores.home.value.afterWatchingRows, !recommendationRows.isEmpty { recommendationRows = [] }
        let build = ContinueWatchingBuilder.build(stores: stores, explicitRetry: explicitRetry)
        guard cwBuild !== build else { return }
        let sameProfile = cwBuild?.revision.profile == build.revision.profile
        cwBuild = build
        if !sameProfile {
            recommendationCache.removeAll()
            if !recommendationRows.isEmpty { recommendationRows = [] }
        }
        publishContinueWatching(build.visible(retaining: sameProfile ? continueWatching : []))

        // The build only publishes on the main actor. A retry from any tab
        // updates every scope already observing this revision.
        cwSubscription = build.$merged.sink { [weak self, weak build] merged in
            guard let merged, let self, let build, self.cwBuild === build, build.isCurrent(stores) else { return }
            self.publishContinueWatching(build.visible(retaining: self.continueWatching, merged: merged))
            guard !build.retry.isRunning else { return }
            if self.scope == .all { TopShelfExporter.export(items: merged, stores: stores) }
            self.refreshAfterMerge(merged, stores: stores, build: build)
        }
    }

    private func refreshAfterMerge(_ merged: [ContinueWatchingItem], stores: AppStores, build: ContinueWatchingBuilder.Build) {
        let attempt = build.retry.retryCount
        Task { [weak self] in
            guard let self, build.isCurrent(stores, attempt: attempt) else { return }
            await self.refreshRecommendations(stores: stores, build: build, attempt: attempt, merged: merged)

            // Enrichment writes to the shared progress store. Let Home alone do
            // this once and apply the batch together after validating the inputs.
            guard self.scope == .all, build.isCurrent(stores, attempt: attempt), build.revision.tmdb.enrichContinueWatching else { return }
            var updates: [(String, MetaItem)] = []
            for item in merged where item.meta.poster == nil && item.meta.background == nil {
                guard let progress = item.progress else { continue }
                if let full = await MetaService.cachedShow(item.meta.id, type: item.meta.type) {
                    updates.append((progress.id, full))
                }
                guard build.isCurrent(stores, attempt: attempt) else { return }
            }
            for (id, meta) in updates { stores.progress.enrich(id: id, with: meta) }
        }
    }

    private func scoped(_ all: [ContinueWatchingItem]) -> [ContinueWatchingItem] {
        all.filter { scope == .all || (scope == .shows) == ($0.meta.isSeries || $0.video != nil) }
    }

    private func publishContinueWatching(_ all: [ContinueWatchingItem]) {
        let items = scoped(all)
        if items != continueWatching { continueWatching = items }
        if state == .failed, !items.isEmpty { state = .loaded }
    }

    // MARK: Picks after a finished title

    @Published private(set) var recommendationRows: [HomeRow] = []
    private var recommendationCache: [String: (title: String, items: [MetaItem])] = [:]

    /// Up to two rows built from the most recently finished titles.
    private func refreshRecommendations(stores: AppStores, build: ContinueWatchingBuilder.Build, attempt: Int,
                                        merged: [ContinueWatchingItem]) async {
        // Settings › Appearance › Home › Recommendation rows switches these off
        // ("… to Watch After …"); the lookup below is a TMDB round-trip per
        // finished title, so it is not worth starting when the rows would not be shown.
        guard stores.home.value.afterWatchingRows else {
            if !recommendationRows.isEmpty { recommendationRows = [] }
            return
        }
        var finished: [String: (type: String, date: Date)] = [:]
        func note(_ id: String, _ type: String, _ date: Date) {
            if let cur = finished[id], cur.date >= date { return }
            finished[id] = (type, date)
        }
        for w in stores.watched.items.values { note(w.metaID, w.type, w.watchedAt) }
        for p in stores.progress.entries.values where p.isFinished { note(p.metaID, p.type, p.updatedAt) }
        let recent = finished.sorted { $0.value.date > $1.value.date }
            .filter { scope.includes(type: $0.value.type) }
            .prefix(2)
        let seen = Set(finished.keys).union(scoped(merged).map(\.meta.id))
        var rows: [HomeRow] = []
        for (id, info) in recent {
            if recommendationCache[id] == nil {
                // Don't bypass Next Up's backoff for the same missing show.
                guard !build.retry.failedIDs.contains(id) else { continue }
                let metadata = await MetaService.cachedShow(id, type: info.type)
                guard build.isCurrent(stores, attempt: attempt) else { return }
                guard let meta = metadata else { continue }
                let items = await Self.picks(after: meta, stores: stores)
                guard build.isCurrent(stores, attempt: attempt) else { return }
                recommendationCache[id] = (Self.rowTitle(after: meta), items)
            }
            guard let (title, items) = recommendationCache[id] else { continue }
            let fresh = items.filter { !seen.contains($0.id) && $0.id != id }.prefix(20)
            guard fresh.count >= 4 else { continue }
            let d = HomeRowDescriptor(key: "because:\(id)", title: title, kind: .recommendation(basedOn: id),
                                      numbered: false, supportsSkip: false)
            rows.append(HomeRow(descriptor: d, items: Array(fresh).map { $0.withPoster(banners: stores.home.value.posterBanners) }))
        }
        guard build.isCurrent(stores, attempt: attempt) else { return }
        if rows.map(\.id) != recommendationRows.map(\.id) || rows.map(\.items.count) != recommendationRows.map(\.items.count) {
            recommendationRows = rows
        }
    }

    /// TMDB recommendations when a key is set, else the add-on's top titles in the same genre.
    private static func picks(after meta: MetaItem, stores: AppStores) async -> [MetaItem] {
        if stores.tmdb.value.isUsable, let e = await TMDBService.enrichment(for: meta), !e.recommendations.isEmpty {
            return e.recommendations
        }
        let type = meta.isSeries ? "series" : "movie"
        for genre in meta.genres.prefix(2) {
            for addon in stores.addons.enabled {
                guard let cat = addon.manifest.catalogs.first(where: { $0.type == type && $0.genreOptions.contains(genre) && !$0.isSearchOnly })
                else { continue }
                if let items = try? await AddonClient.catalog(addon, type: type, id: cat.id, extras: ["genre": genre]), !items.isEmpty {
                    return items
                }
            }
        }
        return []
    }

    static func rowTitle(after meta: MetaItem) -> String {
        guard let genre = meta.genres.first else { return "Because You Watched \(meta.name)" }
        let plural: [String: String] = [
            "Comedy": "Comedies", "Drama": "Dramas", "Thriller": "Thrillers", "Documentary": "Documentaries",
            "Romance": "Romances", "Mystery": "Mysteries", "Western": "Westerns", "Musical": "Musicals",
            "Biography": "Biopics", "Horror": "Horror Picks", "Animation": "Animated Picks", "Crime": "Crime Stories",
        ]
        let kind = plural[genre] ?? "\(genre) \(meta.isSeries ? "Shows" : "Movies")"
        return "\(kind) to Watch After \(meta.name)"
    }

    private func scheduleAutoRefresh(stores: AppStores) {
        refreshTimer?.invalidate()
        let minutes = stores.home.value.autoRefreshMinutes
        guard minutes > 0 else { return }
        let t = Timer(timeInterval: TimeInterval(minutes * 60), repeats: true) { [weak self] _ in
            Task { @MainActor in
                AddonClient.catalogCache.removeAll()
                self?.load(stores: stores)
            }
        }
        RunLoop.main.add(t, forMode: .default)
        refreshTimer = t
    }

    func retry(stores: AppStores, retryNextUp: Bool = false) {
        AddonClient.catalogCache.removeAll()
        fingerprint = makeFingerprint(stores: stores)
        load(stores: stores, retryNextUp: retryNextUp)
    }

    /// The hero source row is numbered by default when it's a "Top"/"Popular" catalog.
    func isNumbered(_ row: HomeRow) -> Bool {
        if row.descriptor.numbered { return true }
        guard row.id == heroSourceKey else { return false }
        let t = row.descriptor.title.lowercased()
        return (t.contains("top") || t.contains("popular")) && AppStores.shared.home.config(for: row.id)?.numbered != false
    }
}

/// Writes the Continue Watching snapshot for the Top Shelf (PIN-locked profiles excluded).
@MainActor
enum TopShelfExporter {
    private static var state = TopShelfExportState<TopShelfSnapshot.Item>()

    static func export(items: [ContinueWatchingItem], stores: AppStores) {
        let profile = stores.profiles.active
        let entries = items.prefix(20).map { item -> TopShelfSnapshot.Item in
            let link = TopShelfLink(type: item.meta.type, metaID: item.meta.id, videoID: item.video?.id,
                                    season: item.video?.season, episode: item.video?.episode,
                                    title: item.meta.name, episodeTitle: item.video?.title ?? "")
            return TopShelfSnapshot.Item(
                id: item.id, title: item.meta.name,
                subtitle: item.video.map { $0.seasonEpisodeCode },
                imageURL: item.video?.thumbnail ?? item.meta.background ?? item.meta.poster,
                progress: item.fraction,
                playURL: link.playURL, displayURL: link.displayURL)
        }
        let changed = state.writeIfChanged(profileID: profile.id, pinEnabled: profile.pinEnabled, items: entries) {
            TopShelfSnapshot(items: $0, updatedAt: Date()).save()
        }
        if changed { TopShelfNotifier.contentChanged() }
    }
}

import TVServices

enum TopShelfNotifier {
    static func contentChanged() {
        TVTopShelfContentProvider.topShelfContentDidChange()
    }
}
