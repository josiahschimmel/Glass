import Combine
import Foundation
import GlassCore

/// Orchestrates profanity muting, masked captions, hidden English subtitle
/// sourcing, and nudity scene skipping / blackout fallback for one playback session.
///
/// When the Content Filter is off, this controller performs zero subtitle
/// downloads, zero secondary track selections, zero volume writes, and zero
/// clock scheduling.
@MainActor
final class ContentFilterController {
    private let store: ContentFilterStore
    private let sceneStore: SceneFilterStore
    private let tuning = FilterTuning()

    private weak var engine: PlaybackEngine?
    private weak var subtitles: SubtitleController?
    private var meta: MetaItem?
    private var video: MetaVideo?
    private var entry: StreamEntry?

    private var bag = Set<AnyCancellable>()
    private var sessionGeneration: UInt64 = 0
    private var analyzeTask: Task<Void, Never>?
    private var boundaryTask: Task<Void, Never>?
    private var loadingHoldTask: Task<Void, Never>?

    private var muteGate = MuteGate()
    private var timeline = FilterTimeline()
    private var skipPlanner = SkipPlanner(scenes: [])
    /// Keeps the result for every cue already analyzed this session.
    private var analyzer = FilterAnalyzer()

    private enum ActiveSubtitleSource: Equatable {
        case none
        case primaryEmbedded(Int)
        case secondaryEmbedded(Int)
        case displayedAddon(String)
        case backgroundAddon(String)
        case pending
        case unavailable
    }

    private var activeSource: ActiveSubtitleSource = .none
    private var failedAddonURLs: Set<String> = []
    private var addonTextLoaded = false
    private var loadingMuteActive = false
    private var firstFrameSeen = false
    private var awaitingPostSeekLanding = false
    /// A seek steered around a scene keeps the picture covered until it lands.
    private var coverUntilLanding = false

    private var speed: Float = 1.0
    private var audioSync: Double = 0
    private var duration: Double = 0
    /// Settled `sourceTime - currentTime` offset for disc remuxes where source PTS != 0.
    private var sourceToDisplayOffset: Double = 0
    private var hasSettledClockOffset = false
    private var holdClockOffset = false

    private(set) var sceneCoverActive = false {
        didSet {
            guard oldValue != sceneCoverActive else { return }
            subtitles?.filterCovered = sceneCoverActive
            onSceneCoverChanged?(sceneCoverActive)
        }
    }

    var onRequestFilterSeek: ((_ sceneID: Int, _ target: Double) -> Void)?
    var onWarning: ((String) -> Void)?
    var onSceneCoverChanged: ((Bool) -> Void)?

    var isActive: Bool { store.isEnabled }
    var isFilterRecoveryActive: Bool {
        isActive && (skipPlanner.filterRecoveryActive || skipPlanner.pendingSkip != nil)
    }

    init() {
        store = AppStores.shared.contentFilter
        sceneStore = AppStores.shared.sceneFilters
        observeStores()
    }

    /// `@Published` emits before the value is stored, so each reaction runs one
    /// main-queue turn later, when `store` and `sceneStore` read as the new value.
    private func observeStores() {
        store.$isEnabled
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                self?.handleEnabledChanged(enabled)
            }
            .store(in: &bag)

        store.$level
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handlePolicyChanged()
            }
            .store(in: &bag)

        sceneStore.$lists
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshSceneMatch()
                self?.reevaluate()
            }
            .store(in: &bag)
    }

    // MARK: - Session lifecycle

    func attach(
        engine: PlaybackEngine,
        meta: MetaItem,
        video: MetaVideo?,
        entry: StreamEntry,
        subtitles: SubtitleController,
        audioSync: Double,
        speed: Float
    ) {
        detach()
        sessionGeneration &+= 1
        self.engine = engine
        self.subtitles = subtitles
        self.meta = meta
        self.video = video
        self.entry = entry
        self.audioSync = audioSync
        self.speed = speed
        self.duration = engine.duration
        self.failedAddonURLs = []
        self.addonTextLoaded = false
        self.firstFrameSeen = false
        self.awaitingPostSeekLanding = false
        self.coverUntilLanding = false
        self.analyzer = FilterAnalyzer()
        self.hasSettledClockOffset = false
        self.sourceToDisplayOffset = 0
        self.holdClockOffset = false
        self.muteGate.reset()
        self.timeline = FilterTimeline()
        self.skipPlanner = SkipPlanner(scenes: [])
        self.activeSource = .none

        wireSubtitles(subtitles)
        guard isActive else { return }
        wireEngine(engine)

        // Prepare known scene protection immediately if duration is already known.
        refreshSceneMatch()
        // Hold brief bounded loading mute until subtitle source resolves or 750 ms after first frame.
        loadingMuteActive = true
        refreshSubtitleSource()
        evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
    }

    func detach() {
        sessionGeneration &+= 1
        analyzeTask?.cancel()
        analyzeTask = nil
        boundaryTask?.cancel()
        boundaryTask = nil
        loadingHoldTask?.cancel()
        loadingHoldTask = nil

        if let engine {
            engine.onFilterClockSample = nil
            engine.onPrimarySubtitleCuesChanged = nil
            engine.onSecondarySubtitleCuesChanged = nil
            engine.onHDMIRecovered = nil
            if isActive || muteGate.isMuted {
                engine.selectSecondarySubtitle(index: nil)
                restoreAudioIfNeeded(on: engine)
            }
        }
        subtitles?.filterEnabled = false
        subtitles?.filterCovered = false
        subtitles?.filterCaptionsProvider = nil
        subtitles?.onChoicesOrSelectionChanged = nil

        engine = nil
        subtitles = nil
        timeline = FilterTimeline()
        skipPlanner = SkipPlanner(scenes: [])
        activeSource = .none
        loadingMuteActive = false
        endLandingHold()
        sceneCoverActive = false
    }

    func updatePlaybackParameters(speed: Float, audioSync: Double) {
        self.speed = speed
        self.audioSync = audioSync
        guard isActive, let engine else { return }
        evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
    }

    func noteReady(duration: Double) {
        if duration.isFinite, duration > 0 {
            self.duration = duration
        }
        guard isActive else { return }
        refreshSceneMatch()
        refreshSubtitleSource()
        if let engine {
            evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
        }
    }

    func noteTracksChanged() {
        guard isActive else { return }
        refreshSubtitleSource()
    }

    func noteFirstFrameRendered(afterFailedSkip: Bool) {
        firstFrameSeen = true
        guard isActive else { return }
        refreshSceneMatch()
        if afterFailedSkip, let engine {
            skipPlanner.resumeAfterFailedSkip(at: engine.currentTime)
        }
        refreshSubtitleSource()
        scheduleStartupCheck(warn: !afterFailedSkip)
        reevaluate()
    }

    func notePaused(_ paused: Bool) {
        if paused {
            boundaryTask?.cancel()
            boundaryTask = nil
        } else if isActive, let engine {
            evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
        }
    }

    func noteForegroundRestoreStarted() {
        guard isActive else { return }
        hasSettledClockOffset = false
        awaitingPostSeekLanding = true
        if let engine {
            evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
        }
    }

    func noteForegroundRestoreFinished() {
        guard isActive else { return }
        refreshSubtitleSource()
        endLandingHold()
        reevaluate()
    }

    // MARK: - Scene skip planning & seek integration

    func safeStartPosition(_ startAt: Double, duration: Double) -> Double {
        guard isActive else { return startAt }
        let d = duration > 0 ? duration : self.duration
        guard d > 0 else { return startAt }
        refreshSceneMatch(overrideDuration: d)
        let allowSkip = engine?.videoRoute == .loopback && engine?.sourceTimeFollowsPicture == true
        return skipPlanner.safeStartPosition(startAt, duration: d, allowSkip: allowSkip)
    }

    func planSeek(
        requested: Double,
        from current: Double,
        purpose: SeekPurpose,
        duration: Double,
        canSeek: Bool
    ) -> SkipPlanner.PlannedAction {
        guard isActive else {
            return .seek(target: requested, adjusted: false, sceneID: nil)
        }
        let d = duration > 0 ? duration : self.duration
        let allowSkip = engine?.videoRoute == .loopback && engine?.sourceTimeFollowsPicture == true && hasSettledClockOffset
        if !purpose.isFilterOwned { endLandingHold() }
        let plan = skipPlanner.planSeek(
            requested: requested,
            from: current,
            purpose: purpose,
            duration: d,
            canSeek: canSeek,
            allowSkip: allowSkip
        )
        switch plan {
        case .blackout:
            sceneCoverActive = true
            applyMuteReasons(word: false, scene: true, landing: true, loading: loadingMuteActive)
        case .seek(let target, let adjusted, let sceneID):
            holdClockOffset = hasSettledClockOffset
            // A backward redirect also belongs to the filter. Software avoids
            // automatic skips but can still fail while repositioning for the viewer.
            if adjusted, let sceneID, engine?.sourceTimeFollowsPicture == true,
               engine?.videoRoute == .loopback || engine?.videoRoute == .software {
                skipPlanner.trackSceneSeek(sceneID: sceneID, target: target, now: ProcessInfo.processInfo.systemUptime)
            }
            if adjusted || purpose.isFilterOwned || sceneID != nil {
                awaitingPostSeekLanding = true
                if purpose.isFilterOwned || sceneID != nil {
                    coverUntilLanding = true
                    sceneCoverActive = true
                }
                applyMuteReasons(word: false, scene: sceneCoverActive, landing: true, loading: loadingMuteActive)
            }
        }
        return plan
    }

    var pendingSceneID: Int? { skipPlanner.pendingSkip?.sceneID }

    func handleFilterSeekResult(_ result: SeekTracker.Result, sceneID: Int) {
        guard isActive, let engine else { return }
        let rendered = reconciledDisplayTime(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
        let confirmed = engine.sourceTimeFollowsPicture && engine.sourceTime.isFinite
            && hasSettledClockOffset && !engine.isSeeking
        let stayCovered = skipPlanner.handleFilterSeekResult(result, sceneID: sceneID,
                                                            renderedTime: confirmed ? rendered : nil)
        // Every result but `.stalled` is final. A hold left behind would mute the
        // rest of the title; the planner keeps its own cover and mute while it recovers.
        if result != .stalled { endLandingHold() }
        sceneCoverActive = stayCovered || skipPlanner.isCovered(at: rendered)
        PlayerProbe.event("filter", "skip result=\(result) scene=\(sceneID) covered=\(sceneCoverActive) route=\(engine.videoRoute)")
        evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
    }

    func noteNonFilterSeekLanded() {
        guard isActive else { return }
        endLandingHold()
        // The callback can precede the rendered frame. Only a settled frame
        // in evaluateAll may re-arm a scene after a backwards seek.
        reevaluate()
    }

    /// A viewer, intro or reconnect seek that ended without landing (rejected or
    /// superseded): nothing else would release its hold.
    func noteNonFilterSeekEnded() {
        guard isActive else { return }
        endLandingHold()
        // A session being torn down is left alone; its replacement starts clean.
        if engine?.canSeek == true { reevaluate() }
    }

    private func endLandingHold() {
        awaitingPostSeekLanding = false
        coverUntilLanding = false
    }

    private func reevaluate() {
        guard let engine else { return }
        evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
    }

    /// The safe target to reopen the same source at, once, when a skip broke it.
    func sameSourceReopenTarget() -> Double? {
        guard isActive else { return nil }
        return skipPlanner.shouldReopenSameSourceOnSoftwareFailure()
    }

    // MARK: - Store reactions

    private func handleEnabledChanged(_ enabled: Bool) {
        guard let engine, let subtitles else { return }
        subtitles.filterEnabled = enabled
        subtitles.filterLevel = store.level
        if !enabled {
            if case .primaryEmbedded = activeSource, !sharesVisibleSubtitleDelay { engine.select(subtitle: nil) }
            engine.onFilterClockSample = nil
            engine.onPrimarySubtitleCuesChanged = nil
            engine.onSecondarySubtitleCuesChanged = nil
            engine.onHDMIRecovered = nil
            analyzeTask?.cancel()
            boundaryTask?.cancel()
            loadingHoldTask?.cancel()
            loadingMuteActive = false
            endLandingHold()
            sceneCoverActive = false
            activeSource = .none
            timeline = FilterTimeline()
            skipPlanner = SkipPlanner(scenes: [])
            engine.selectSecondarySubtitle(index: nil)
            restoreAudioIfNeeded(on: engine)
            subtitles.tick(time: engine.currentTime)
        } else {
            wireEngine(engine)
            failedAddonURLs = []
            addonTextLoaded = false
            loadingMuteActive = false
            refreshSceneMatch()
            refreshSubtitleSource()
            evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
            subtitles.tick(time: engine.currentTime)
        }
        subtitles.rebuild()
    }

    private func handlePolicyChanged() {
        subtitles?.filterLevel = store.level
        guard isActive else { return }
        rebuildActiveTimeline()
        if let engine {
            subtitles?.tick(time: engine.currentTime)
        }
    }

    // MARK: - Wiring

    private func wireSubtitles(_ subtitles: SubtitleController) {
        subtitles.filterEnabled = isActive
        subtitles.filterLevel = store.level
        subtitles.filterCovered = sceneCoverActive
        subtitles.filterCaptionsProvider = { [weak self] displayTime in
            self?.captionsForDisplay(at: displayTime) ?? []
        }
        subtitles.onChoicesOrSelectionChanged = { [weak self] in
            guard let self, self.isActive else { return }
            self.refreshSubtitleSource()
        }
    }

    private func wireEngine(_ engine: PlaybackEngine) {
        engine.onFilterClockSample = { [weak self] currentTime, sourceTime, followsPicture in
            guard let self, self.isActive else { return }
            self.evaluateAll(displayTime: currentTime, sourceTime: sourceTime, followsPicture: followsPicture)
        }
        engine.onPrimarySubtitleCuesChanged = { [weak self] lines in
            guard let self, self.isActive else { return }
            if case .primaryEmbedded = self.activeSource {
                self.ingestEmbeddedLines(lines)
            }
        }
        engine.onSecondarySubtitleCuesChanged = { [weak self] lines in
            guard let self, self.isActive else { return }
            if case .secondaryEmbedded = self.activeSource {
                self.ingestEmbeddedLines(lines)
            }
        }
        engine.onHDMIRecovered = { [weak self] in
            guard let self, self.isActive else { return }
            self.hasSettledClockOffset = false
            self.refreshSubtitleSource(forceReselectSecondary: true)
        }
    }

    // MARK: - Subtitle source resolution

    private func refreshSubtitleSource(forceReselectSecondary: Bool = false) {
        guard isActive, let engine, let subtitles else { return }

        let embeddedCandidates = engine.subtitleTracks.compactMap { t -> FilterSourceSelection.EmbeddedCandidate? in
            if case .embedded(let visible) = subtitles.selected.source, visible.index != t.index,
               FilterSourceSelection.requiresPrimaryChannel(t.codec) { return nil }
            return FilterSourceSelection.EmbeddedCandidate(
                index: t.index,
                language: t.language,
                name: t.name,
                isForced: t.isForced,
                isImage: t.isImage,
                isHearingImpaired: t.isHearingImpaired,
                isCommentary: t.isCommentary,
                isNativelyRendered: t.isNativelyRenderedSubtitle
            )
        }

        let primaryIndex: Int?
        let displayedAddonURL: String?
        switch subtitles.selected.source {
        case .embedded(let track):
            primaryIndex = track.index
            displayedAddonURL = nil
        case .addon(let addon):
            primaryIndex = nil
            displayedAddonURL = addon.url
        case .none:
            primaryIndex = nil
            displayedAddonURL = nil
        }

        // Reload Subtitles discards the sidecars. Retry failed URLs from the
        // refreshed list even when the viewer keeps visible subtitles off.
        if !subtitles.addonsLoaded && subtitles.addonSubtitles.isEmpty {
            failedAddonURLs.removeAll()
        }
        // Choosing the track again retries its download, so it is a candidate again.
        if let url = displayedAddonURL, let state = subtitles.sidecar(for: url)?.state,
           state == .loading || state == .loaded {
            failedAddonURLs.remove(url)
        }

        let addonCandidates = subtitles.addonSubtitles.filter {
            !FilterSourceSelection.isNonDialogueLabel($0.label ?? "")
        }.map { addon in
            FilterSourceSelection.AddonCandidate(
                url: addon.url,
                language: addon.lang,
                isHearingImpaired: addon.label?.localizedCaseInsensitiveContains("sdh") == true
                    || addon.label?.localizedCaseInsensitiveContains("hi") == true
            )
        }

        let choice = FilterSourceSelection.choose(
            embedded: embeddedCandidates,
            primaryEmbeddedIndex: primaryIndex,
            displayedAddonURL: displayedAddonURL,
            addons: addonCandidates,
            failedAddonURLs: failedAddonURLs,
            addonsLoaded: subtitles.addonsLoaded
        )

        let nextSource: ActiveSubtitleSource
        switch choice {
        case .primaryEmbedded(let index): nextSource = .primaryEmbedded(index)
        case .secondaryEmbedded(let index):
            let track = engine.subtitleTracks.first { $0.index == index }
            nextSource = FilterSourceSelection.requiresPrimaryChannel(track?.codec)
                ? .primaryEmbedded(index) : .secondaryEmbedded(index)
        case .displayedAddon(let url): nextSource = .displayedAddon(url)
        case .backgroundAddon(let url): nextSource = .backgroundAddon(url)
        case .pending: nextSource = .pending
        case .unavailable: nextSource = .unavailable
        }

        if case .primaryEmbedded(let index) = nextSource,
           engine.activePrimarySubtitleTrackIndex != index,
           let track = engine.subtitleTracks.first(where: { $0.index == index }) {
            engine.select(subtitle: track)
        } else if case .primaryEmbedded(let index) = activeSource, primaryIndex == nil,
                  nextSource != activeSource, engine.activePrimarySubtitleTrackIndex == index {
            engine.select(subtitle: nil)
        }

        if nextSource == activeSource && !forceReselectSecondary {
            // Re-ensure secondary selection wasn't dropped externally (e.g. after audio-switch reload).
            if case .secondaryEmbedded(let idx) = nextSource, engine.activeSecondarySubtitleTrackIndex != idx {
                engine.selectSecondarySubtitle(index: idx)
            }
            return
        }

        analyzeTask?.cancel()
        timeline = FilterTimeline()
        activeSource = nextSource
        addonTextLoaded = false
        switch nextSource {
        case .primaryEmbedded:
            engine.selectSecondarySubtitle(index: nil)
            ingestEmbeddedLines(engine.primarySubtitleFilterLines())
            releaseLoadingMute()

        case .secondaryEmbedded(let idx):
            engine.selectSecondarySubtitle(index: idx)
            ingestEmbeddedLines(engine.secondarySubtitleFilterLines())
            releaseLoadingMute()

        case .displayedAddon(let url), .backgroundAddon(let url):
            engine.selectSecondarySubtitle(index: nil)
            loadAddonTimeline(url: url)

        case .pending:
            engine.selectSecondarySubtitle(index: nil)
            timeline = FilterTimeline()

        case .unavailable:
            engine.selectSecondarySubtitle(index: nil)
            timeline = FilterTimeline()
            releaseLoadingMute()

        case .none:
            engine.selectSecondarySubtitle(index: nil)
            timeline = FilterTimeline()
        }
    }

    private func rebuildActiveTimeline() {
        guard let engine else { return }
        switch activeSource {
        case .primaryEmbedded:
            ingestEmbeddedLines(engine.primarySubtitleFilterLines())
        case .secondaryEmbedded:
            ingestEmbeddedLines(engine.secondarySubtitleFilterLines())
        case .displayedAddon(let url), .backgroundAddon(let url):
            loadAddonTimeline(url: url)
        case .none, .pending, .unavailable:
            break
        }
    }

    private func ingestEmbeddedLines(_ lines: [FilterLine]) {
        let level = store.level
        let speech = analyzer.analyze(lines, level: level, synced: true, tuning: tuning)
        timeline.replace(with: speech)
        if let engine {
            evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
        }
    }

    private func loadAddonTimeline(url: String) {
        guard let subtitles,
              let addon = subtitles.addonSubtitles.first(where: { $0.url == url }) else {
            failedAddonURLs.insert(url)
            refreshSubtitleSource()
            return
        }
        let gen = sessionGeneration
        let sidecar = subtitles.ensureSidecarLoaded(for: addon) { [weak self] in
            guard let self, self.sessionGeneration == gen, self.isActive else { return }
            self.handleAddonSidecarUpdate(url: url)
        }
        if let sidecar, sidecar.state != .idle && sidecar.state != .loading {
            handleAddonSidecarUpdate(url: url)
        }
    }

    private func handleAddonSidecarUpdate(url: String) {
        guard activeSource == .displayedAddon(url) || activeSource == .backgroundAddon(url),
              let subtitles, let sidecar = subtitles.sidecar(for: url) else { return }
        switch sidecar.state {
        case .idle, .loading:
            return
        case .failed, .empty:
            failedAddonURLs.insert(url)
            refreshSubtitleSource()
        case .loaded:
            let lines = sidecar.lines
            let level = store.level
            let tuning = self.tuning
            let gen = sessionGeneration
            analyzeTask?.cancel()
            let source = activeSource
            analyzeTask = Task { [weak self] in
                // Only Sendable values cross to the worker. An old download or
                // level change must never replace the current source's mutes.
                let analyzed = await Task.detached(priority: .userInitiated) {
                    FilterSpeech.analyzeSequence(lines, level: level, synced: false, tuning: tuning)
                }.value
                guard !Task.isCancelled, let self, self.sessionGeneration == gen, self.isActive,
                      self.activeSource == source, self.store.level == level else { return }
                self.addonTextLoaded = !lines.isEmpty
                self.timeline.replace(with: analyzed)
                self.releaseLoadingMute()
                self.reevaluate()
            }
        }
    }

    // Bound the warning to startup even if add-on retries take minutes. Aether
    // delivers embedded cues only as it reads near the playhead, so a film that
    // opens without dialogue has none yet: that is not a missing subtitle.
    private func scheduleStartupCheck(warn: Bool) {
        guard loadingHoldTask == nil else { return }
        let gen = sessionGeneration
        loadingHoldTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard let self, !Task.isCancelled, self.sessionGeneration == gen else { return }
            self.loadingHoldTask = nil
            self.releaseLoadingMute()
            guard warn, self.isActive else { return }
            switch self.activeSource {
            case .unavailable:
                self.onWarning?("No usable English subtitles. Swearing won't be muted.")
            case .pending, .displayedAddon, .backgroundAddon:
                if !self.addonTextLoaded {
                    self.onWarning?("English subtitles aren't ready. Swearing may be heard.")
                }
            case .none, .primaryEmbedded, .secondaryEmbedded:
                break
            }
        }
    }

    private func releaseLoadingMute() {
        guard loadingMuteActive else { return }
        loadingMuteActive = false
        if let engine {
            evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
        }
    }

    // MARK: - Scene matching

    private func refreshSceneMatch(overrideDuration: Double? = nil) {
        guard isActive, let meta, let entry else { return }
        let d = overrideDuration ?? (engine?.duration ?? duration)
        guard d.isFinite, d > 0 else { return }
        duration = d
        if let matched = sceneStore.match(meta: meta, video: video, entry: entry, duration: d) {
            let intervals = matched.visualIntervals()
            if skipPlanner.scenes != intervals {
                skipPlanner = SkipPlanner(scenes: intervals)
                PlayerProbe.event("filter", "matched scene list count=\(intervals.count)")
            }
        } else if !skipPlanner.scenes.isEmpty {
            skipPlanner = SkipPlanner(scenes: [])
        }
    }

    // MARK: - Clock evaluation, muting, and captions

    private var effectiveAudioSync: Double {
        guard let engine else { return 0 }
        // Remote HLS retains the setting without applying the shift in Aether.
        return engine.videoRoute == .remoteBypass ? 0 : audioSync
    }

    private var usesSourceAxisForWords: Bool {
        switch activeSource {
        case .primaryEmbedded, .secondaryEmbedded: return true
        default: return false
        }
    }

    private var sharesVisibleSubtitleDelay: Bool {
        switch activeSource {
        case .primaryEmbedded(let index):
            guard let subtitles, case .embedded(let visible) = subtitles.selected.source else { return false }
            return visible.index == index
        case .displayedAddon: return true
        default: return false
        }
    }

    private var applicableWordDelay: Double {
        sharesVisibleSubtitleDelay ? (subtitles?.delay ?? 0) : 0
    }

    private var wordAudioOffset: Double {
        applicableWordDelay + effectiveAudioSync
    }

    private var schedulingLead: Double {
        let base = (engine?.videoRoute == .software) ? tuning.softwareClockLead : tuning.nativeClockLead
        return base * Double(max(speed, 0.5))
    }

    private func reconciledDisplayTime(displayTime: Double, sourceTime: Double, followsPicture: Bool) -> Double {
        if followsPicture, hasSettledClockOffset, sourceTime.isFinite {
            return max(0, sourceTime - sourceToDisplayOffset)
        }
        return displayTime
    }

    private func evaluateAll(displayTime: Double, sourceTime: Double, followsPicture: Bool) {
        guard isActive, let engine else { return }
        if duration <= 0 && engine.duration > 0 { refreshSceneMatch() }

        // Capture settled source-to-display offset only while playing steadily.
        if engine.isPlaying && !engine.isSeeking && followsPicture
            && (!isFilterRecoveryActive || !hasSettledClockOffset)
            && !awaitingPostSeekLanding && !engine.isReopening
            && displayTime.isFinite && sourceTime.isFinite && displayTime >= 0 {
            // Aether can keep currentTime parked at the target for three seconds
            // of playback elsewhere. Don't mistake that gap for the disc's PTS origin.
            let offset = sourceTime - displayTime
            if !holdClockOffset || !hasSettledClockOffset || abs(offset - sourceToDisplayOffset) < 0.1 {
                sourceToDisplayOffset = offset
                hasSettledClockOffset = true
                holdClockOffset = false
            }
        }

        let renderedDisplay = reconciledDisplayTime(
            displayTime: displayTime,
            sourceTime: sourceTime,
            followsPicture: followsPicture
        )
        let d = engine.duration > 0 ? engine.duration : duration
        // On remote HLS the item clock can lead the picture indefinitely.
        // Software reposition failures can tear down the packet source.
        let allowSkip = engine.videoRoute == .loopback && followsPicture
        let step = skipPlanner.evaluate(
            displayTime: displayTime,
            renderedTime: followsPicture && sourceTime.isFinite && hasSettledClockOffset ? renderedDisplay : nil,
            duration: d,
            canSeek: firstFrameSeen && engine.canSeek && engine.isPlaying && hasSettledClockOffset,
            allowSkip: allowSkip,
            isSeeking: engine.isSeeking || awaitingPostSeekLanding,
            isRestoring: engine.isReopening || engine.needsForegroundVideoRestore,
            now: ProcessInfo.processInfo.systemUptime
        )

        var triggerSkip: (sceneID: Int, target: Double)?
        switch step {
        case .clear:
            sceneCoverActive = coverUntilLanding
        case .coverBlackout:
            sceneCoverActive = true
        case .coverAndSkip(let sceneID, let target):
            sceneCoverActive = true
            triggerSkip = (sceneID, target)
        }

        let wordTime = usesSourceAxisForWords ? sourceTime : renderedDisplay
        let wordMuted = timeline.isMuted(at: wordTime, audioOffset: wordAudioOffset, lead: schedulingLead)
        let sceneMuted = sceneCoverActive || skipPlanner.isSceneAudioMuted(
            at: renderedDisplay,
            effectiveAudioSync: effectiveAudioSync,
            lead: schedulingLead
        )
        let landingMuted = awaitingPostSeekLanding || skipPlanner.pendingSkip != nil || skipPlanner.filterRecoveryActive

        applyMuteReasons(word: wordMuted, scene: sceneMuted, landing: landingMuted, loading: loadingMuteActive)

        if let skip = triggerSkip {
            // Cover + mute are already applied above before issuing the single exact seek.
            onRequestFilterSeek?(skip.sceneID, skip.target)
        }

        scheduleNextBoundary(wordTime: wordTime, isPlaying: engine.isPlaying && !engine.isSeeking)
    }

    private func applyMuteReasons(word: Bool, scene: Bool, landing: Bool, loading: Bool) {
        guard let engine else { return }
        var reasons = Set<MuteGate.Reason>()
        if word { reasons.insert(.word) }
        if scene { reasons.insert(.scene) }
        if landing { reasons.insert(.landing) }
        if loading { reasons.insert(.loading) }

        if let newVolume = muteGate.update(reasons, volume: engine.volume) {
            engine.volume = newVolume
            PlayerProbe.event("filter", "volume=\(String(format: "%.2f", newVolume)) reasons=\(reasons.count) route=\(engine.videoRoute)")
        }
    }

    private func restoreAudioIfNeeded(on engine: PlaybackEngine) {
        if let restored = muteGate.update([], volume: engine.volume) {
            engine.volume = restored
        }
        muteGate.reset()
    }

    /// Schedules a cancellable check at the next predicted mute boundary between
    /// engine clock updates (scaled by playback rate). Never unmutes on wall time
    /// alone: always re-reads the live engine clock when it wakes.
    private func scheduleNextBoundary(wordTime: Double, isPlaying: Bool) {
        boundaryTask?.cancel()
        boundaryTask = nil
        guard isPlaying, isActive, speed > 0 else { return }
        guard let next = timeline.nextBoundary(after: wordTime, audioOffset: wordAudioOffset, lead: schedulingLead) else {
            return
        }
        let mediaDelta = next - wordTime
        guard mediaDelta > 0.005, mediaDelta < 30 else { return }
        let wallDelay = max(0.01, mediaDelta / Double(speed))
        let gen = sessionGeneration
        boundaryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wallDelay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.sessionGeneration == gen, self.isActive, let engine = self.engine else {
                return
            }
            self.evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
        }
    }

    private func captionsForDisplay(at displayTime: Double) -> [FilterLine] {
        guard isActive, !sceneCoverActive else { return [] }
        let queryTime: Double
        if usesSourceAxisForWords {
            queryTime = engine?.sourceTime ?? displayTime
        } else if let engine {
            queryTime = reconciledDisplayTime(displayTime: displayTime, sourceTime: engine.sourceTime,
                                              followsPicture: engine.sourceTimeFollowsPicture)
        } else {
            queryTime = displayTime
        }
        return timeline.activeCaptions(at: queryTime, subtitleDelay: applicableWordDelay, audioOffset: wordAudioOffset, lead: schedulingLead)
    }
}
