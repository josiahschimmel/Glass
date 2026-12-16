import SwiftUI
import GlassCore

// MARK: - Next episode, Up Next, Still watching, Post-play

extension PlayerViewModel {
    static func makeShuffle(meta: MetaItem, current: MetaVideo?) -> [String] {
        let watched = AppStores.shared.watched
        let pool = meta.orderedEpisodes.filter { $0.hasAired && $0.id != current?.id }
        let unplayed = pool.filter { !watched.isWatched($0.id) }
        return (unplayed.isEmpty ? pool : unplayed).map(\.id).shuffled()
    }

    func computeNextEpisode() {
        guard meta.isSeries, let v = video else { nextVideo = nil; return }
        if request.shuffle {
            nextVideo = shuffleOrder.first.flatMap { meta.video(id: $0) }
        } else {
            nextVideo = meta.episode(after: v, allowUnaired: false)
        }
        upNextCancelled = false
    }

    func loadEpisodeList() {
        guard meta.isSeries else { episodeList = []; return }
        if let s = video?.season { episodeList = meta.episodes(season: s) } else { episodeList = meta.orderedEpisodes }
        if meta.videos.isEmpty {
            episodeListTask = Task { [weak self, meta] in
                let full = await MetaService.fetch(meta)
                guard let self, !Task.isCancelled, self.isActive, !full.videos.isEmpty else { return }
                self.meta = full
                if !self.isSwitchingSource { self.computeNextEpisode() }
                if let s = self.video?.season { self.episodeList = full.episodes(season: s) }
            }
        }
    }

    /// The next episode's search starts ahead of Up Next (two minutes before
    /// its trigger, never before 85 % of the episode), and when it completes
    /// its top link is resolved and warmed, so the advance opens on bytes that
    /// are already here.
    func checkNextPrefetch(_ t: Double) {
        guard firstFrameShown, duration > 60, let next = nextVideo, next.id != nextPrefetchVideoID,
              !upNextCancelled, !isSwitchingSource, !pickingNextSource else { return }
        let trigger = creditsStart ?? (duration - Double(settings.value.upNextSecondsBeforeEnd))
        guard let start = PrewarmPolicy.searchStart(trigger: trigger, duration: duration),
              t >= start, t < duration - 0.5 else { return }
        nextPrefetchVideoID = next.id
        let search = searchForNext(next)
        prewarmTask?.cancel()
        prewarmTask = Task { [weak self, weak search] in
            while let search, !search.isComplete {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { return }
            }
            guard let self, let search, !Task.isCancelled, self.isActive,
                  self.nextSourceSearch === search, self.nextVideo?.id == next.id else { return }
            await self.prewarm(next, from: search)
        }
    }

    private func prewarm(_ next: MetaVideo, from search: StreamSearch) async {
        guard let top = rankNextCandidates(search.entries).first else { return }
        let candidate = PrewarmPolicy.Candidate(
            isCached: top.traits.isCached, isMarkedUncached: top.traits.isMarkedUncached,
            isExternal: top.stream.isExternal, isRejected: RejectedLinks.isRejected(top.rejectionKey, title: next.id))
        guard PrewarmPolicy.shouldPrewarm(candidate, hybridCache: settings.value.hybridCache) else {
            PlayerProbe.event("prewarm", "retained=0 declined=\(settings.value.hybridCache ? "hybrid cache on" : "top link not cached")")
            return
        }
        let resolved: ResolvedStream
        do {
            resolved = try await StreamResolver.resolve(top, video: next, timeout: 15)
        } catch {
            PlayerProbe.event("prewarm", "retained=0 declined=resolve failed")
            return
        }
        guard !Task.isCancelled, isActive, nextVideo?.id == next.id else { return }
        prewarmedNext = PrewarmedNext(videoID: next.id, entryID: top.id, resolved: resolved)
        let url = resolved.url, headers = resolved.headers
        let secrets = [top.stream.url, url.absoluteString].compactMap { $0 }.flatMap { LogSecrets.fragments(of: $0) }
        let warm = Task.detached(priority: .utility) {
            await AetherPlaybackEngine.prewarm(url: url, headers: headers, secrets: secrets)
        }
        let report = await withTaskCancellationHandler {
            await warm.value
        } onCancel: {
            warm.cancel()
        }
        PlayerProbe.event("prewarm", "retained=\(report.retainedBytes) declined=\(report.declined ?? "-")")
    }

    func cancelPrewarm() {
        prewarmTask?.cancel()
        prewarmTask = nil
        prewarmedNext = nil
    }

    /// Appears at the credits chapter or **Show Up Next** seconds before the end.
    func checkUpNextTrigger(_ t: Double) {
        guard firstFrameShown, duration > 60, nextVideo != nil, !upNextCancelled, !isSwitchingSource,
              !pickingNextSource, overlay == .none || overlay.transportVisible, scrub == nil else { return }
        let lead = Double(settings.value.upNextSecondsBeforeEnd)
        let trigger = creditsStart ?? (duration - lead)
        guard t >= trigger, t < duration - 0.5 else { return }
        presentUpNext()
    }

    func presentUpNext() {
        if let next = nextVideo { _ = searchForNext(next) }
        let auto = settings.value.autoPlayNextEpisode || request.shuffle
        let countdown = settings.value.autoPlayCountdown
        if !request.shuffle, settings.value.stillWatchingEnabled, autoAdvanceCount >= settings.value.stillWatchingAfter {
            overlay = .stillWatching
            return
        }
        overlay = .upNext
        if auto, countdown >= 0 || request.shuffle {
            let total = Double(max(countdown, 0) == 0 && request.shuffle ? 10 : max(countdown, 0))
            upNextTotal = max(total, 0.1)
            upNextRemaining = total
            runUpNextCountdown()
        } else {
            upNextRemaining = nil
        }
    }

    private func runUpNextCountdown() {
        upNextTask?.cancel()
        upNextTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.isActive, let r = self.upNextRemaining, self.overlay == .upNext {
                if r <= 0 {
                    self.upNextRemaining = nil
                    self.playNext(auto: true)
                    return
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, self.isActive, self.upNextRemaining != nil else { return }
                if self.overlay == .upNext, !self.isPaused { self.upNextRemaining = max(0, r - 0.25) }
            }
        }
    }

    func cancelUpNext() {
        cancelNextSearch()
        upNextTask?.cancel()
        upNextRemaining = nil
        upNextCancelled = true
        overlay = .none
    }

    func handleEnded() {
        guard isActive, !isSwitchingSource else { return }
        saveProgress(transient: false)
        if nextVideo != nil, settings.value.autoPlayNextEpisode || request.shuffle {
            if overlay == .upNext, upNextRemaining == nil { return } // waiting for Play
            if overlay != .stillWatching { playNext(auto: true) }
            return
        }
        isFinished = true
        scrobbleStop()
        overlay = .postPlay
    }

    func continueAfterStillWatching() {
        autoAdvanceCount = 0
        overlay = .none
        if engineState == .ended || duration - currentTime < 2 { playNext(auto: false) } else { presentUpNext() }
    }

    /// Advances inside the same full-screen cover; reports the now-playing change.
    func playNext(auto: Bool, chosen: StreamEntry? = nil) {
        guard isActive, let next = nextVideo, !auto || !isSwitchingSource else { return }
        overlay = .none
        saveProgress(transient: false)
        if duration > 0, currentTime / duration >= 0.9 { AppStores.shared.watched.markWatched(meta: meta, video: video) }
        scrobbleStop()
        loadingStatus = "Loading \(next.seasonEpisodeCode)…"
        let chosenEntries = chosen == nil ? [] : nextEntries
        if chosen != nil { cancelNextSearch() }
        if auto { autoAdvanceCount += 1 } else { autoAdvanceCount = 0 }
        let trace = PlaybackTrace(auto ? "automatic advance" : "Play pressed (episode)")
        transition { [self] token in
            let candidates: [StreamEntry]
            var all: [StreamEntry] = []
            if let chosen {
                candidates = [chosen]
                trace?.mark("search ready (source picker)")
                all = chosenEntries
            } else {
                let search = searchForNext(next)
                if search.isComplete { trace?.mark("search complete (prefetched)") }
                search.trace = trace
                // The transition now owns cancellation, even on a superseding episode pick.
                nextSourceSearch = nil
                search.onEntries = nil
                defer { search.cancel() }
                // Wait for results (bounded by patience), picking as soon as a same-source link arrives.
                let deadline = Date().addingTimeInterval(TimeInterval(settings.value.sourceSearchPatience))
                var picked: [StreamEntry] = []
                while Date() < deadline {
                    picked = rankNextCandidates(search.entries)
                    if let first = picked.first, first.stream.behaviorHints?.bingeGroup == entry.stream.behaviorHints?.bingeGroup,
                       entry.stream.behaviorHints?.bingeGroup != nil { break }
                    if search.isComplete { break }
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    guard transitions.isCurrent(token) else { return }
                }
                if !search.isComplete { trace?.mark("early selection before search complete") }
                all = search.entries
                candidates = rankNextCandidates(search.entries)
            }
            // Retry ladder.
            for (i, c) in candidates.prefix(4).enumerated() {
                if i > 0 { try? await Task.sleep(nanoseconds: UInt64(i) * 500_000_000) }
                guard transitions.isCurrent(token) else { return }
                trace?.mark("resolve started")
                let result: ResolvedStream?
                if let warm = prewarmedNext, warm.videoID == next.id, warm.entryID == c.id {
                    // The warm is keyed by this exact URL and these headers.
                    result = warm.resolved
                    trace?.mark("resolve reused (prewarmed)")
                } else {
                    result = try? await StreamResolver.resolve(c, video: next, timeout: 25) { [weak self] status in
                        guard let self, self.transitions.isCurrent(token) else { return }
                        self.loadingStatus = status
                    }
                }
                guard transitions.isCurrent(token) else { return }
                guard let resolved = result else { trace?.mark("resolve failed"); continue }
                trace?.mark("resolve complete")
                advance(to: next, entry: c, entries: all.isEmpty ? [c] : all, resolved: resolved, trace: trace)
                return
            }
            retryAdvance = true
            overlay = .error("Couldn't find a source for \(next.seasonEpisodeCode).")
        }
    }

    /// Same binge group → same add-on (Keep next episode on the same source),
    /// bounded by the profile's Auto Link add-ons. Deliberately ignores the auto-select switches.
    func rankNextCandidates(_ entries: [StreamEntry]) -> [StreamEntry] {
        let titleKey = nextVideo?.id ?? ""
        var pool = entries.filter { !$0.stream.isExternal && !RejectedLinks.isRejected($0.rejectionKey, title: titleKey) }
        let auto = AppStores.shared.profiles.active.autoLink
        if auto.enabled, let pref = auto.preferredAddon {
            let allowed = Set([pref, auto.secondaryAddon].compactMap { $0 })
            let bounded = pool.filter { allowed.contains($0.sourceAddonName) }
            if !bounded.isEmpty { pool = bounded }
        }
        // The same Settings link filters as every other pick, with the size
        // floor scaled to the next episode's runtime (and 1440p graded as
        // its own tier by the filters and the ranking).
        if settings.value.linkFilters {
            let minutes = nextVideo?.runtime ?? LinkSizeFloor.runtimeMinutes(meta.runtime)
            pool = SourceFilters.apply(pool, settings: settings.value,
                                       minimumSize: LinkSizeFloor.minimumBytes(runtimeMinutes: minutes, isEpisode: true))
        }
        let ranked = settings.value.sourceRanking.ordered(pool)
        let ordered: [StreamEntry]
        if settings.value.keepSameSourceForNext {
            let group = entry.stream.behaviorHints?.bingeGroup
            let sameGroup = group.map { g in ranked.filter { $0.stream.behaviorHints?.bingeGroup == g } } ?? []
            let sameAddon = ranked.filter { $0.sourceAddonName == entry.sourceAddonName && !sameGroup.contains($0) }
            let rest = ranked.filter { !sameGroup.contains($0) && !sameAddon.contains($0) }
            ordered = sameGroup + sameAddon + rest
        } else {
            ordered = ranked
        }
        // Uncached last, as in failover: a torrent without a cache hit, or a
        // link the add-on marks as downloading (⏳ / "[RD download]").
        let uncached: (StreamEntry) -> Bool = { $0.traits.isUncached(isTorrent: $0.stream.isTorrent) }
        return ordered.filter { !uncached($0) } + ordered.filter(uncached)
    }

    private func advance(to next: MetaVideo, entry e: StreamEntry, entries: [StreamEntry], resolved: ResolvedStream, trace: PlaybackTrace?) {
        prewarmedNext = nil
        if request.shuffle { shuffleOrder.removeAll { $0 == next.id } }
        setNowPlaying(video: next, entry: e, entries: entries, url: resolved.url, headers: resolved.headers)
        let resume = AppStores.shared.progress.progress(for: next.id).flatMap { $0.isResumable ? $0.position : nil }
        reopen(startAt: resume ?? 0, trace: trace)
        computeNextEpisode()
        onNowPlayingChanged?(meta, next)
        AppStores.shared.progress.rememberLink(LastLink(stream: e.stream, addonName: e.addonName, rejectionKey: e.rejectionKey, savedAt: Date()),
                                               signature: e.signature, for: next.id)
    }

    func markNextWatched() {
        guard let n = nextVideo else { return }
        AppStores.shared.watched.markWatched(meta: meta, video: n)
        computeNextEpisode()
        showToast("Marked \(n.seasonEpisodeCode) as watched")
    }

    func playEpisode(_ v: MetaVideo) {
        nextVideo = v
        playNext(auto: false)
    }

    func scrobbleStop() {
        guard ScrobblePolicy.allows(signedIn: AppStores.shared.trakt.isSignedIn, enabled: AppStores.shared.traktFlags.value.scrobble, isLive: false, isRecording: false, duration: duration) else { return }
        let m = meta, v = video, f = currentTime / duration
        Task { await TraktService.scrobble("stop", meta: m, video: v, progress: f) }
    }
}

// MARK: - Remote grammar (§7.11)

enum RemotePress {
    case select
    case edge(Edge)
    case playPause(source: String)
    case menu
}

extension PlayerViewModel {
    var capturesSelect: Bool {
        if scrub != nil { return true }
        switch focusArea {
        case .video, .bar: return overlay == .none || overlay.transportVisible
        default: return false
        }
    }

    /// Bare video, the bar and the glyph row: the player moves on the arrows
    /// itself there. The glyph row used to be left to the tvOS focus engine,
    /// and focus stuck on Subtitles (Left/Right/Down did nothing).
    var capturesArrows: Bool {
        scrub != nil || ((focusArea == .video || focusArea == .bar || focusArea == .glyphs)
                         && (overlay == .none || overlay.transportVisible))
    }

    /// Subtitles, Audio, Speed, then Next when there is a next episode (the row's order).
    var glyphIDs: [String] { ["subtitles", "audio", "speed"] + (nextVideo != nil ? ["next"] : []) }

    func handle(_ press: RemotePress) {
        noteInteraction()
        switch press {
        case .playPause(let source):
            // ⏯ 3× within 2 s = blind display re-sync (checked before every other guard).
            let now = Date()
            playPauseStamps = playPauseStamps.filter { now.timeIntervalSince($0) < 2 } + [now]
            if let (at, src) = lastPlayPause, src != source, now.timeIntervalSince(at) < 0.1 { return }
            lastPlayPause = (now, source)
            if playPauseStamps.count >= 3, isActive {
                playPauseStamps = []
                if let restore = DisplayModeManager.shared.blindResync() {
                    displayResyncTask?.cancel()
                    displayResyncTask = restore
                    showToast("Re-syncing display")
                } else {
                    showToast("Nothing to re-sync")
                }
                return
            }
            guard transportInputAllowed() else { return }
            if scrub != nil { commitScrub(); return }
            if overlay == .upNext { playNext(auto: false); return }
            if overlay == .postPlay { replay(); return }
            togglePlayPause()
        case .menu:
            let now = Date()
            guard now.timeIntervalSince(lastMenuAt) > 0.3 else { return }
            lastMenuAt = now
            menuLadder()
        case .select:
            guard transportInputAllowed() else { return }
            if scrub != nil { commitScrub(); return }
            switch focusArea {
            case .bar:
                if overlay.transportVisible { beginScrub() }
            default:
                if overlay == .none {
                    togglePlayPause()
                    raiseTransport()
                }
            }
        case .edge(let edge):
            guard transportInputAllowed() else { return }
            PlayerProbe.event("input", "arrow \(edge) area=\(focusArea) glyph=\(focusedGlyph ?? "-") transport=\(overlay.transportVisible)")
            if scrub != nil {
                if edge == .leading { scrubJump(-1) } else if edge == .trailing { scrubJump(1) }
                return
            }
            // The glyph row: Left/Right step along it, Down returns to the bar, Up stays.
            if focusArea == .glyphs, overlay.transportVisible {
                switch edge {
                case .leading, .trailing:
                    if let id = GlyphRowNavigation.target(from: focusedGlyph, step: edge == .leading ? -1 : 1, in: glyphIDs),
                       id != focusedGlyph {
                        requestedGlyph = id
                    }
                case .bottom:
                    requestedFocus = .bar
                case .top:
                    break
                }
                return
            }
            switch edge {
            case .leading, .trailing:
                let amount = Double(settings.value.skipAmount) * (edge == .leading ? -1 : 1)
                skipPress(amount, hud: overlay == .none)
            case .top:
                if overlay == .none {
                    if showsSkipIntro { requestedFocus = .skipIntro } else { raiseTransport() }
                } else if focusArea == .bar {
                    requestedFocus = .glyphs
                }
            case .bottom:
                if overlay == .none {
                    if showsSkipIntro { requestedFocus = .skipIntro } else { raiseTransport() }
                } else if focusArea == .bar {
                    openInfo()
                }
            }
        }
    }

    /// A clearly horizontal swipe > 160 pt skips; vertical swipes open info / raise the transport.
    func handleSwipe(dx: CGFloat, dy: CGFloat) {
        guard transportInputAllowed() else { return }
        if scrub != nil { return }
        noteInteraction()
        if overlay == .none {
            if abs(dx) > 160, abs(dx) > abs(dy) * 2 {
                let amount = Double(settings.value.skipAmount) * (dx < 0 ? -1 : 1)
                let continuing = swipeRun.map { Date().timeIntervalSince($0.last) < 1.2 } ?? false
                swipeRun = (continuing ? (swipeRun?.count ?? 0) + 1 : 1, Date())
                nudge(amount, debounce: 0.45, immediate: !continuing, hud: true)
            } else if dy > 45, abs(dy) > abs(dx) {
                openInfo()
            } else if dy < -45, abs(dy) > abs(dx) {
                raiseTransport()
            }
        } else if focusArea == .bar, dy > 110, abs(dy) > abs(dx) {
            openInfo()
        } else if overlay == .info, focusArea == .sheet, dy < -160 {
            closeInfo()
        }
    }

    func handleLightTap() {
        guard transportInputAllowed() else { return }
        if overlay == .none { raiseTransport() } else if focusArea == .bar { showWallClock.toggle(); noteInteraction() }
    }

    /// Before the first frame and during a display handshake, transport input is refused (logged).
    func transportInputAllowed() -> Bool {
        if !firstFrameShown, case .error = overlay {} else if !firstFrameShown {
            decisions.log("input", "refused", "before first frame")
            return false
        }
        return true
    }

    /// cancel scrub → close a picker → close a sub-menu → paused info → controls → close the info sheet → hide controls → exit.
    func menuLadder() {
        if scrub != nil { cancelScrub(); return }
        switch overlay {
        case .episodes, .sources, .speed:
            if pickingNextSource { cancelNextSourcePicker(); return }
            overlay = returnOverlay ?? .none
            returnOverlay = nil
        case .audio, .subtitles:
            overlay = isPaused ? .pauseInfo : .controls
            requestedFocus = .bar
        case .info:
            if infoPickerOpen { infoPickerOpen = false } else { closeInfo() }
        case .pauseInfo, .controls:
            hideTransport()
        case .upNext:
            cancelUpNext()
        case .error, .stillWatching, .postPlay, .none:
            exit()
        }
    }

    func openInfo() {
        hideTask?.cancel()
        refreshInfo()
        infoTab = .info
        overlay = .info
    }

    func closeInfo() {
        overlay = isPaused ? .pauseInfo : .none
        if isPaused { requestedFocus = .bar }
    }

    func openPicker(_ o: PlayerOverlay, from: PlayerOverlay) {
        returnOverlay = from
        if o == .sources, allEntries.isEmpty { fetchAlternatives() }
        overlay = o
    }

    private func searchForNext(_ next: MetaVideo) -> StreamSearch {
        if let search = nextSourceSearch, search.matches(meta: meta, video: next),
           UpNextPrefetch.canReuse(age: search.startedAt.duration(to: .now), complete: search.isComplete,
                                   usable: !rankNextCandidates(search.entries).isEmpty) {
            return search
        }
        cancelNextSearch()
        let search = StreamSearch(meta: meta, video: next)
        nextSourceSearch = search
        search.start()
        return search
    }

    func cancelNextSearch() {
        cancelPrewarm()
        nextSourceSearch?.onEntries = nil
        nextSourceSearch?.cancel()
        nextSourceSearch = nil
        nextEntries = []
    }

    /// Up Next hold → Select Source: a picker of the next episode's links.
    func openNextSourcePicker() {
        guard isActive, let next = nextVideo else { return }
        upNextTask?.cancel()
        upNextRemaining = nil
        pickingNextSource = true
        let search = searchForNext(next)
        nextEntries = search.entries
        search.onEntries = { [weak self, weak search] _ in
            guard let self, self.isActive, let search, self.nextSourceSearch === search else { return }
            self.nextEntries = search.entries
        }
        returnOverlay = .upNext
        overlay = .sources
    }

    func cancelNextSourcePicker() {
        cancelNextSearch()
        pickingNextSource = false
        overlay = .upNext
        returnOverlay = nil
    }

    func chooseNextSource(_ e: StreamEntry) {
        guard let next = nextVideo, let search = nextSourceSearch,
              search.matches(meta: meta, video: next), search.entries.contains(where: { $0.id == e.id }) else {
            cancelNextSourcePicker()
            return
        }
        guard search.startedAt.duration(to: .now) < UpNextPrefetch.maxAge else {
            openNextSourcePicker()
            return
        }
        pickingNextSource = false
        returnOverlay = nil
        playNext(auto: false, chosen: e)
    }

    /// Share the current title’s search between the Sources picker and failover.
    @discardableResult
    func fetchAlternatives() -> StreamSearch {
        if let search = alternativesSearch, search.matches(meta: meta, video: video) { return search }
        let search = StreamSearch(meta: meta, video: video)
        search.onEntries = { [weak self, weak search] _ in
            guard let self, self.isActive, let search, self.alternativesSearch === search else { return }
            self.allEntries = search.entries
        }
        alternativesSearch?.cancel()
        alternativesSearch = search
        search.start()
        return search
    }
}
