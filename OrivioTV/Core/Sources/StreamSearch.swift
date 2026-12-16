import Foundation
import GlassCore

/// Fans out to every enabled stream-capable add-on concurrently,
/// each bounded by **Source search patience**. Results stream in as add-ons answer.
@MainActor
final class StreamSearch: ObservableObject {
    enum Status: Equatable {
        case searching
        case done(Int)
        case failed(String)
    }

    struct AddonState: Identifiable, Equatable {
        let id: String
        let name: String
        var status: Status
    }

    @Published private(set) var entries: [StreamEntry] = [] {
        didSet { revision &+= 1 }
    }
    @Published private(set) var states: [AddonState] = []
    /// Add-ons skipped for structural reasons (don't serve this type / id).
    @Published private(set) var skipped: [String] = []
    @Published private(set) var isComplete = false

    let meta: MetaItem
    let video: MetaVideo?
    var onEntries: (([StreamEntry]) -> Void)?
    var trace: PlaybackTrace?
    var onProgress: (() -> Void)?
    private var task: Task<Void, Never>?
    private var revision: UInt64 = 0

    typealias Key = StreamSearchKey<InstalledAddon>
    typealias Handoff = StreamSearchHandoff<Key, StreamSearch>
    private var startedKey: Key?
    private(set) var startedAt = ContinuousClock.now
    private var completedAt: ContinuousClock.Instant?
    private var activeKey: Key? { task == nil ? nil : startedKey }

    /// Detach the preview callback before handing ownership to a navigation route.
    func handoff(meta: MetaItem, video: MetaVideo?) -> Handoff? {
        guard let key = activeKey, key == Self.key(meta: meta, video: video) else { return nil }
        onEntries = nil
        return Handoff(key: key, search: self)
    }

    static func key(meta: MetaItem, video: MetaVideo?) -> Key {
        let stores = AppStores.shared
        return Key(titleID: meta.id, type: meta.isSeries ? "series" : meta.type, imdbID: meta.imdbID,
                   videoID: video?.id, season: video?.season, episode: video?.episode,
                   profile: ProfileScope.current, providers: stores.addons.streamAddons,
                   patience: stores.player.value.sourceSearchPatience)
    }

    /// Called lazily by the destination's StateObject, once per presentation.
    static func forSources(_ request: StreamsRequest) -> StreamSearch {
        if let handoff = request.handoff,
           let search = handoff.take(matching: key(meta: request.meta, video: request.video),
                                     activeKey: { $0.activeKey },
                                     completedAge: { $0.completedAt?.duration(to: .now) },
                                     usable: { !$0.entries.isEmpty }) {
            return search
        }
        return StreamSearch(meta: request.meta, video: request.video)
    }

    /// A matching lookup can reuse a finished batch as well as a running search.
    func matches(meta: MetaItem, video: MetaVideo?) -> Bool {
        task != nil && startedKey == Self.key(meta: meta, video: video)
    }

    /// A search adopted while running can finish between init and onAppear.
    func alreadyStarted(for request: StreamsRequest) -> Bool {
        matches(meta: request.meta, video: request.video)
    }

    // Owned by one search. Include every input to the filtered list and avoid
    // publishing the memoized result back into the view that requested it.
    private struct ListKey: Equatable {
        let revision: UInt64
        let settings: PlayerSettings
        let selected: String?
        let addonOrder: [String]
        /// The ranking setup: a route change re-ranks the open list.
        let setup: SetupProfile
    }
    private var cachedList: (key: ListKey, value: SourceList)?

    func sourceList(settings: PlayerSettings, selected: String?, addonOrder: [String]) -> SourceList {
        let key = ListKey(revision: revision, settings: settings, selected: selected, addonOrder: addonOrder,
                          setup: SetupState.current)
        if let cachedList, cachedList.key == key { return cachedList.value }
        let selectedEntries = selected.map { name in entries.filter { $0.addonName == name } } ?? entries
        let list = SourceList(groups: SourceFilters.group(selectedEntries, settings: settings, addonOrder: addonOrder,
                                                          minimumSize: minimumLinkSize),
                              addonNames: Set(entries.map(\.addonName)).sorted(),
                              selectedCount: selectedEntries.count)
        cachedList = (key, list)
        return list
    }

    init(meta: MetaItem, video: MetaVideo?) {
        self.meta = meta
        self.video = video
    }

    /// The link filters' size floor for this title (S1): scaled by the
    /// episode's or the title's runtime instead of a flat 250 MB.
    var minimumLinkSize: Int64 {
        let minutes = video?.runtime ?? LinkSizeFloor.runtimeMinutes(meta.runtime)
        return LinkSizeFloor.minimumBytes(runtimeMinutes: minutes, isEpisode: video != nil)
    }

    var pendingCount: Int { states.filter { $0.status == .searching }.count }
    var answeredCount: Int { states.count - pendingCount }

    func start() {
        task?.cancel()
        entries = []
        states = []
        skipped = []
        completedAt = nil
        isComplete = false
        cachedList = nil
        let key = Self.key(meta: meta, video: video)
        startedKey = key
        startedAt = .now
        let patience = TimeInterval(key.patience)
        task = Task { [weak self] in
            guard let self else { return }
            var meta = self.meta
            if meta.id.hasPrefix("tmdb:") { meta = await TMDBService.canonicalize(meta) }
            guard !Task.isCancelled else { return }
            let type = meta.isSeries ? "series" : "movie"
            let id: String
            if let v = self.video {
                id = await Self.streamID(for: v, imdbID: meta.imdbID)
            } else {
                id = meta.id
            }
            var targets: [InstalledAddon] = []
            for addon in key.providers {
                if addon.manifest.handles("stream", type: type, id: id) { targets.append(addon) } else { self.skipped.append(addon.displayName) }
            }
            self.states = targets.map { AddonState(id: $0.manifestURL, name: $0.displayName, status: .searching) }

            // Entries are built in the child tasks, off the main thread: parsing and
            // scoring thousands of links (a big torrent add-on) on main stalled
            // the Detail page on A8/A10X boxes.
            await withTaskGroup(of: (String, String, String, Result<[StreamEntry], Error>).self) { group in
                for addon in targets {
                    group.addTask {
                        do {
                            let streams = try await withTimeout(patience) {
                                try await AddonClient.streams(addon, type: type, id: id, timeout: patience)
                            }
                            return (addon.manifestURL, addon.displayName, addon.manifest.id,
                                    .success(Self.entries(streams, name: addon.displayName, addonID: addon.manifest.id)))
                        } catch {
                            return (addon.manifestURL, addon.displayName, addon.manifest.id, .failure(error))
                        }
                    }
                }
                for await (key, name, addonID, result) in group {
                    if Task.isCancelled { group.cancelAll(); return }
                    self.apply(key: key, name: name, addonID: addonID, result: result)
                }
            }
            guard !Task.isCancelled else { return }
            self.trace?.mark("search complete")
            self.completedAt = .now
            self.isComplete = true
            self.onProgress?()
        }
    }

    /// Playable links → entries (runs in the fetching task, not on main).
    /// The index only has to be unique within one add-on's list (ids carry the add-on id).
    nonisolated static func entries(_ streams: [Stream], name: String, addonID: String) -> [StreamEntry] {
        streams.filter(\.isPlayable).enumerated().map { i, s in
            StreamEntry(stream: s, addonName: name, addonID: addonID, index: i + 1)
        }
    }

    private func apply(key: String, name: String, addonID: String, result: Result<[StreamEntry], Error>) {
        guard let i = states.firstIndex(where: { $0.id == key }) else { return }
        switch result {
        case .success(let new):
            states[i].status = .done(new.count)
            if !new.isEmpty {
                entries.append(contentsOf: new)
                onEntries?(new)
                onProgress?()
            }
        case .failure(let e):
            states[i].status = .failed(Self.reason(e))
        }
    }

    static func reason(_ e: Error) -> String {
        if let h = e as? HTTPError {
            switch h {
            case .status(let c): return "HTTP \(c)"
            case .timeout: return "timed out"
            case .badURL: return "bad URL"
            case .notJSON: return "unreadable response"
            default: return h.localizedDescription
            }
        }
        return e.localizedDescription
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }
}

// MARK: - Rejected links

/// A link watched < 5 min is rejected for 8 h for that title, so auto-select skips it.
@MainActor
enum RejectedLinks {
    private static let key = Persistence.key("player.rejectedLinks.v1")
    private static var store: [String: [String: Date]] = Persistence.load([String: [String: Date]].self, key: key) ?? [:]

    static func reject(_ rejectionKey: String, title: String) {
        store[title, default: [:]][rejectionKey] = Date().addingTimeInterval(8 * 3600)
        prune()
        Persistence.save(store, key: key)
    }

    static func clear(_ rejectionKey: String, title: String) {
        store[title]?[rejectionKey] = nil
        Persistence.save(store, key: key)
    }

    static func isRejected(_ rejectionKey: String, title: String) -> Bool {
        guard let until = store[title]?[rejectionKey] else { return false }
        return until > Date()
    }

    private static func prune() {
        let now = Date()
        for (t, links) in store {
            let alive = links.filter { $0.value > now }
            store[t] = alive.isEmpty ? nil : alive
        }
    }
}

// MARK: - Grouping and filters

struct SourceList {
    let groups: [SourceGroup]
    let addonNames: [String]
    /// Links in the current add-on selection before the filters ran.
    var selectedCount = 0
    /// The filters hid every link there was.
    var filtersHidAll: Bool { groups.isEmpty && selectedCount > 0 }
}

struct SourceTier: Identifiable {
    var id: String { label }
    let label: String
    let entries: [StreamEntry]
}

struct SourceGroup: Identifiable {
    var id: String { addonName }
    let addonName: String
    let tiers: [SourceTier]
    var count: Int { tiers.reduce(0) { $0 + $1.entries.count } }
}

extension PlayerSettings {
    var sourceRanking: SourceRanking<StreamEntry> {
        SourceRanking(score: \.sourceScore, addonRank: useAIOStreamsOrder ? \.addonRank : nil)
    }
}

enum SourceFilters {
    /// Applies the Settings filters. Untagged resolutions are kept by the minimum-resolution filter.
    static func apply(_ entries: [StreamEntry], settings s: PlayerSettings,
                      minimumSize: Int64 = LinkSizeFloor.defaultBytes) -> [StreamEntry] {
        entries.filter { e in
            e.traits.passesLinkFilters(isTorrent: e.stream.isTorrent, minimumResolution: s.minimumResolution,
                                       hideAV1: s.hideAV1, hdrOnly: s.hdrOnly,
                                       dolbyVisionOnly: s.dolbyVisionOnly, cachedOnly: s.cachedOnly,
                                       minimumSizeBytes: minimumSize)
        }
    }

    static func group(_ entries: [StreamEntry], settings s: PlayerSettings, addonOrder: [String],
                      minimumSize: Int64 = LinkSizeFloor.defaultBytes) -> [SourceGroup] {
        let filtered = s.linkFilters ? apply(entries, settings: s, minimumSize: minimumSize) : entries
        var byAddon: [String: [StreamEntry]] = [:]
        var order: [String] = []
        for e in filtered {
            if byAddon[e.addonName] == nil { order.append(e.addonName) }
            byAddon[e.addonName, default: []].append(e)
        }
        order.sort { a, b in
            let ia = addonOrder.firstIndex(of: a) ?? Int.max, ib = addonOrder.firstIndex(of: b) ?? Int.max
            return ia < ib
        }
        return order.map { name in
            let list = byAddon[name] ?? []
            if !s.linkFilters {
                let sorted = s.useAIOStreamsOrder ? s.sourceRanking.ordered(list)
                    : list.sorted { ($0.isInstant ? 0 : 1) < ($1.isInstant ? 0 : 1) }
                return SourceGroup(addonName: name, tiers: [SourceTier(label: "", entries: Array(sorted.prefix(40)))])
            }
            var tierOrder = StreamScoring.resolutionOrder + ["Other"]
            if PerformanceProfile.isLowPower { tierOrder = ["1080p", "720p", "1440p", "2160p", "480p", "Other"] }
            let buckets = Dictionary(grouping: list) { $0.resolutionLabel ?? "Other" }
            let tiers = tierOrder.compactMap { label -> SourceTier? in
                guard let bucket = buckets[label] else { return nil }
                let inTier = s.sourceRanking.ordered(bucket)
                return SourceTier(label: label == "2160p" ? "4K" : label, entries: Array(inTier.prefix(s.linksPerResolution)))
            }
            return SourceGroup(addonName: name, tiers: tiers)
        }
    }
}

// MARK: - Episode ids for stream requests

extension StreamSearch {
    /// The id stream add-ons are asked for. A TMDB-numbered episode
    /// (`tmdb:<show>:S:E`) is never rewritten as `tt…:S:E` with TMDB's numbers:
    /// it takes the meta add-on's own episode id, matched by air date and
    /// title, or keeps its `tmdb:` id when no certain match exists.
    static func streamID(for video: MetaVideo, imdbID: String?) async -> String {
        guard EpisodeNumbering.isTMDBNumbered(video.id), let imdbID, video.season != nil else { return video.id }
        guard let show = await MetaService.cachedShow(imdbID) else { return video.id }
        let target = EpisodeNumbering.Episode(id: video.id, season: video.season, episode: video.episode,
                                              released: video.released, title: video.title)
        let list = show.videos.map { (v: MetaVideo) -> EpisodeNumbering.Episode in
            EpisodeNumbering.Episode(id: v.id, season: v.season, episode: v.episode, released: v.released, title: v.title)
        }
        return EpisodeNumbering.metaVideoID(for: target, in: list) ?? video.id
    }
}

// MARK: - Auto-selection (§8.2)

@MainActor
enum AutoSelect {
    struct Context {
        var titleKey: String
        var autoLink: AutoLinkPrefs
        var settings: PlayerSettings
        var resumeSignature: StreamSignature?
        /// The link filters' size floor for this title (`StreamSearch.minimumLinkSize`).
        var minimumLinkSize: Int64 = LinkSizeFloor.defaultBytes
    }

    static func eligible(_ e: StreamEntry, ctx: Context) -> Bool {
        !e.stream.isExternal && !RejectedLinks.isRejected(e.rejectionKey, title: ctx.titleKey)
            && !(e.stream.isTorrent && !AppStores.shared.debrid.value.hasAny && !AppStores.shared.torrent.value.enabled)
    }

    /// 1. Auto Link Selector early pick — as soon as a qualifying link arrives.
    static func autoLinkPick(_ entries: [StreamEntry], ctx: Context, final: Bool) -> StreamEntry? {
        let p = ctx.autoLink
        guard p.enabled else { return nil }
        let qualifying = entries.filter { e in
            guard eligible(e, ctx: ctx) else { return false }
            if let min = p.minimumQuality, StreamTraits.resolutionValue(e.resolutionLabel) < StreamTraits.resolutionValue(min) { return false }
            if let max = p.maximumSizeGB, let size = e.sizeBytes, Double(size) / 1_073_741_824 > max { return false }
            if p.cachedOnly && e.stream.isTorrent && !e.isInstant { return false }
            if p.avoidDolbyVision && e.traits.isDolbyVision { return false }
            return true
        }
        if let pref = p.preferredAddon {
            let fromPref = qualifying.filter { $0.sourceAddonName == pref || $0.addonID == pref }
            if let best = ctx.settings.sourceRanking.best(fromPref) { return best }
            // The secondary is used only when the preferred add-on has no match (wait until complete).
            guard final else { return nil }
            if let sec = p.secondaryAddon {
                let fromSec = qualifying.filter { $0.sourceAddonName == sec || $0.addonID == sec }
                if let best = ctx.settings.sourceRanking.best(fromSec) { return best }
            }
            return nil
        }
        guard final else { return nil }
        return ctx.settings.sourceRanking.best(qualifying)
    }

    /// 2. Reuse last link — the stored stream itself, if inside the window.
    static func reuseLastLink(ctx: Context, progress: ProgressStore) -> LastLink? {
        guard ctx.settings.reuseLastLink, let last = progress.lastLink(for: ctx.titleKey),
              last.stream.isPlayable else { return nil }
        guard Date().timeIntervalSince(last.savedAt) < TimeInterval(ctx.settings.reuseWindowHours * 3600) else { return nil }
        guard !RejectedLinks.isRejected(last.rejectionKey, title: ctx.titleKey) else { return nil }
        return last
    }

    /// 3. Resume format match, then 4. Auto-play best source.
    static func finalPick(_ entries: [StreamEntry], ctx: Context) -> [StreamEntry] {
        let pool = entries.filter { eligible($0, ctx: ctx) }
        if let sig = ctx.resumeSignature {
            let matches = ctx.settings.sourceRanking.ordered(pool.filter { sig.matches($0) })
            if !matches.isEmpty {
                let matchedIDs = Set(matches.map(\.id))
                return matches + ranked(pool.filter { !matchedIDs.contains($0.id) }, ctx: ctx)
            }
        }
        guard ctx.settings.autoPlayBestSource else { return [] }
        return ranked(pool, ctx: ctx)
    }

    static func ranked(_ pool: [StreamEntry], ctx: Context) -> [StreamEntry] {
        var list = pool
        if ctx.settings.autoPlayCachedOnly { list = list.filter { !$0.stream.isTorrent || $0.isInstant } }
        if !ctx.settings.autoPlayRegex.isEmpty, let re = try? NSRegularExpression(pattern: ctx.settings.autoPlayRegex, options: [.caseInsensitive]) {
            list = list.filter { e in
                let text = e.stream.allText
                return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            }
        }
        if ctx.settings.linkFilters { list = SourceFilters.apply(list, settings: ctx.settings, minimumSize: ctx.minimumLinkSize) }
        return ctx.settings.sourceRanking.ordered(list)
    }

    /// Prefer the same add-on and resolution, then the same add-on, then matching
    /// resolution elsewhere, then the rest. Skip rejected links and defer uncached torrents.
    static func rankedCandidates(after current: StreamEntry, in all: [StreamEntry], titleKey: String,
                                 ranking: SourceRanking<StreamEntry>) -> [StreamEntry] {
        ranking.failover(after: current, in: all, addon: \.sourceAddonName, resolution: \.resolutionLabel,
                         isUncachedTorrent: { $0.traits.isUncached(isTorrent: $0.stream.isTorrent) },
                         excluding: { $0.stream.isExternal || RejectedLinks.isRejected($0.rejectionKey, title: titleKey) })
    }
}
