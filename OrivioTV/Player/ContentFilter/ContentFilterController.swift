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
    private var warnedNoSubtitles = false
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
    private var lastDisplayTime: Double = 0
    private var lastSourceTime: Double = 0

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

    init(store: ContentFilterStore = AppStores.shared.contentFilter,
         sceneStore: SceneFilterStore = AppStores.shared.sceneFilters) {
        self.store = store
        self.sceneStore = sceneStore
        observeStores()
    }

    /// `@Published` emits before the value is stored, so each reaction runs one
    /// main-queue turn later, when `store` and `sceneStore` read as the new value.
    private func observeStores() {
        store.$isEnabled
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
        self.warnedNoSubtitles = false
        self.firstFrameSeen = false
        self.awaitingPostSeekLanding = false
        self.coverUntilLanding = false
        self.analyzer = FilterAnalyzer()
        self.hasSettledClockOffset = false
        self.sourceToDisplayOffset = 0
        self.muteGate.reset()
        self.timeline = FilterTimeline()
        self.skipPlanner = SkipPlanner(scenes: [])
        self.activeSource = .none

        wireSubtitles(subtitles)
        wireEngine(engine)

        guard isActive else { return }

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

    func noteFirstFrameRendered() {
        firstFrameSeen = true
        guard isActive else { return }
        refreshSceneMatch()
        refreshSubtitleSource()
        scheduleBoundedLoadingRelease()
        // Resolved before the picture: the warning was held until there is one to show it over.
        if activeSource == .unavailable { emitNoSubtitlesWarningIfNeeded() }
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
        let allowSkip = (engine?.videoRoute ?? .loopback) != .software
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
        let allowSkip = (engine?.videoRoute ?? .loopback) != .software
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
        case .seek(_, let adjusted, let sceneID):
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

    func handleFilterSeekResult(_ result: SeekTracker.Result, sceneID: Int) {
        guard isActive, let engine else { return }
        let rendered = reconciledDisplayTime(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
        let stayCovered = skipPlanner.handleFilterSeekResult(result, sceneID: sceneID, renderedTime: rendered)
        // Every result but `.stalled` is final. A hold left behind would mute the
        // rest of the title; the planner keeps its own cover and mute while it recovers.
        if result != .stalled { endLandingHold() }
        sceneCoverActive = stayCovered || skipPlanner.isCovered(at: rendered)
        PlayerProbe.event("filter", "skip result=\(result) scene=\(sceneID) covered=\(sceneCoverActive) route=\(engine.videoRoute)")
        evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
    }

    func noteNonFilterSeekLanded(at time: Double) {
        guard isActive else { return }
        endLandingHold()
        skipPlanner.noteConfirmedSafePosition(time)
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
            failedAddonURLs = []
            warnedNoSubtitles = false
            loadingMuteActive = false
            refreshSceneMatch()
            refreshSubtitleSource()
            evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
            subtitles.tick(time: engine.currentTime)
        }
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

        let embeddedCandidates = engine.subtitleTracks.map { t in
            FilterSourceSelection.EmbeddedCandidate(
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

        // Choosing the track again retries its download, so it is a candidate again.
        if let url = displayedAddonURL, let state = subtitles.sidecar(for: url)?.state,
           state == .loading || state == .loaded {
            failedAddonURLs.remove(url)
        }

        let addonCandidates = subtitles.addonSubtitles.map { addon in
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
        case .secondaryEmbedded(let index): nextSource = .secondaryEmbedded(index)
        case .displayedAddon(let url): nextSource = .displayedAddon(url)
        case .backgroundAddon(let url): nextSource = .backgroundAddon(url)
        case .pending: nextSource = .pending
        case .unavailable: nextSource = .unavailable
        }

        if nextSource == activeSource && !forceReselectSecondary {
            // Re-ensure secondary selection wasn't dropped externally (e.g. after audio-switch reload).
            if case .secondaryEmbedded(let idx) = nextSource, engine.activeSecondarySubtitleTrackIndex != idx {
                engine.selectSecondarySubtitle(index: idx)
            }
            return
        }

        activeSource = nextSource
        switch nextSource {
        case .primaryEmbedded:
            engine.selectSecondarySubtitle(index: nil)
            releaseLoadingMute()
            ingestEmbeddedLines(engine.primarySubtitleFilterLines())

        case .secondaryEmbedded(let idx):
            engine.selectSecondarySubtitle(index: idx)
            releaseLoadingMute()
            ingestEmbeddedLines(engine.secondarySubtitleFilterLines())

        case .displayedAddon(let url), .backgroundAddon(let url):
            engine.selectSecondarySubtitle(index: nil)
            loadAddonTimeline(url: url)

        case .pending:
            engine.selectSecondarySubtitle(index: nil)
            timeline = FilterTimeline()
            if firstFrameSeen { scheduleBoundedLoadingRelease() }

        case .unavailable:
            engine.selectSecondarySubtitle(index: nil)
            timeline = FilterTimeline()
            releaseLoadingMute()
            emitNoSubtitlesWarningIfNeeded()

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
        guard let subtitles, let sidecar = subtitles.sidecar(for: url) else { return }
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
            analyzeTask = Task.detached(priority: .userInitiated) { [weak self] in
                // Add-on subtitles have unconfirmed release sync -> whole-cue fallback (`synced: false`).
                let analyzed = FilterSpeech.analyzeSequence(lines, level: level, synced: false, tuning: tuning)
                await MainActor.run {
                    guard let self, self.sessionGeneration == gen, self.isActive else { return }
                    self.timeline.replace(with: analyzed)
                    self.releaseLoadingMute()
                    if let engine = self.engine {
                        self.evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
                    }
                }
            }
        }
    }

    private func scheduleBoundedLoadingRelease() {
        guard loadingMuteActive, loadingHoldTask == nil else { return }
        let gen = sessionGeneration
        loadingHoldTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard let self, !Task.isCancelled, self.sessionGeneration == gen else { return }
            self.releaseLoadingMute()
            if self.activeSource == .pending || self.activeSource == .unavailable {
                self.emitNoSubtitlesWarningIfNeeded()
            }
        }
    }

    private func releaseLoadingMute() {
        loadingHoldTask?.cancel()
        loadingHoldTask = nil
        guard loadingMuteActive else { return }
        loadingMuteActive = false
        if let engine {
            evaluateAll(displayTime: engine.currentTime, sourceTime: engine.sourceTime, followsPicture: engine.sourceTimeFollowsPicture)
        }
    }

    private func emitNoSubtitlesWarningIfNeeded() {
        guard isActive, firstFrameSeen, !warnedNoSubtitles else { return }
        warnedNoSubtitles = true
        if activeSource == .pending {
            onWarning?("English subtitles aren't ready. Swearing may be heard.")
        } else {
            onWarning?("No usable English subtitles. Swearing won't be muted.")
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
        case .primaryEmbedded, .displayedAddon: return true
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
            let fromSource = sourceTime - sourceToDisplayOffset
            if fromSource.isFinite, fromSource >= 0 {
                return fromSource
            }
        }
        return displayTime
    }

    private func evaluateAll(displayTime: Double, sourceTime: Double, followsPicture: Bool) {
        guard isActive, let engine else { return }
        lastDisplayTime = displayTime
        lastSourceTime = sourceTime

        // Capture settled source-to-display offset only while playing steadily.
        if engine.isPlaying && !engine.isSeeking && followsPicture
            && displayTime.isFinite && sourceTime.isFinite && displayTime >= 0 {
            sourceToDisplayOffset = sourceTime - displayTime
            hasSettledClockOffset = true
        }

        let renderedDisplay = reconciledDisplayTime(
            displayTime: displayTime,
            sourceTime: sourceTime,
            followsPicture: followsPicture
        )
        let d = engine.duration > 0 ? engine.duration : duration
        let allowSkip = engine.videoRoute != .software
        let step = skipPlanner.evaluate(
            displayTime: displayTime,
            renderedTime: followsPicture ? renderedDisplay : nil,
            duration: d,
            canSeek: engine.canSeek,
            allowSkip: allowSkip,
            isSeeking: engine.isSeeking,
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

        let wordTime = usesSourceAxisForWords ? sourceTime : displayTime
        let wordMuted = timeline.isMuted(at: wordTime, audioOffset: wordAudioOffset, lead: schedulingLead)
        let sceneMuted = sceneCoverActive || skipPlanner.isSceneAudioMuted(
            at: displayTime,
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
            queryTime = hasSettledClockOffset ? (displayTime + sourceToDisplayOffset) : (engine?.sourceTime ?? displayTime)
        } else {
            queryTime = displayTime
        }
        return timeline.activeCaptions(at: queryTime, subtitleDelay: applicableWordDelay, audioOffset: wordAudioOffset)
    }
}
