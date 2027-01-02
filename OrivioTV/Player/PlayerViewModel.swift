import SwiftUI
import Combine
import AVFoundation
import GlassCore

enum PlayerOverlay: Equatable {
    case none, controls, pauseInfo, audio, subtitles, episodes, sources, speed, info
    case upNext, stillWatching, postPlay
    case error(String)

    /// "Transport visible" = controls, pauseInfo, audio, subtitles.
    var transportVisible: Bool { [.controls, .pauseInfo, .audio, .subtitles].contains(self) }
    var isPicker: Bool { [.episodes, .sources, .speed].contains(self) }
}

/// Coarse focus area the screen reports, so remote handling knows the context.
enum PlayerFocusArea: Equatable {
    case video, bar, glyphs, popover, skipIntro, sheet, picker, overlay
}

enum InfoTab: String, CaseIterable, Identifiable {
    case info = "Info", video = "Video", audio = "Audio", subtitles = "Subtitles"
    var id: String { rawValue }
}

struct ScrubState: Equatable {
    var target: Double
    var pausedByScrub: Bool
    var wheel = false
    var wheelAngle: Double = 0
    var lastInput = Date()
}

/// The playback clock, published apart from the player model (perf item 1).
/// Position moves four times a second while playing; on the model it
/// re-evaluated the whole player tree (video host, subtitles, remote layer)
/// all session. Only the transport bar and the Info sheet observe this; the
/// model keeps plain copies for its own logic and PiP reads those on its tick.
@MainActor
final class PlayerClock: ObservableObject {
    @Published fileprivate(set) var currentTime: Double = 0
    @Published fileprivate(set) var bufferedTime: Double = 0
    /// Disk-cached stretches as 0…1 fractions of the RUNTIME (calibrated from bytes).
    @Published fileprivate(set) var cacheSpans: [ClosedRange<Double>] = []
}

/// The player's brain. One instance per full-screen cover; advances episodes inside it.
@MainActor
final class PlayerViewModel: ObservableObject {
    // MARK: Now playing
    @Published var meta: MetaItem
    @Published var video: MetaVideo?
    @Published private(set) var entry: StreamEntry
    @Published var allEntries: [StreamEntry]
    private(set) var request: PlaybackRequest
    var onNowPlayingChanged: ((MetaItem, MetaVideo?) -> Void)?
    var onExit: (() -> Void)?

    // MARK: Engine
    private(set) var engine: PlaybackEngine?
    @Published private(set) var engineKind: EngineKind = .aether
    @Published private(set) var engineState: EngineState = .preparing
    @Published private(set) var firstFrameShown = false
    /// Published through `clock`, not on the model.
    let clock = PlayerClock()
    var currentTime: Double { playback.watched }
    private var playback = PlaybackPosition() {
        didSet {
            if clock.currentTime != playback.wanted { clock.currentTime = playback.wanted }
            if oldValue.watched != playback.watched { refreshSkipIntroShown() }
        }
    }
    @Published private(set) var duration: Double = 0
    private(set) var bufferedTime: Double = 0 {
        didSet { if clock.bufferedTime != bufferedTime { clock.bufferedTime = bufferedTime } }
    }
    @Published private(set) var isPaused = false {
        // Item 10: every real pause/resume after the first frame (remote,
        // touch surface, PiP, the Atmos pause grace) drives the audio badge.
        didSet {
            guard oldValue != isPaused else { return }
            pauseRevision &+= 1
            guard firstFrameShown else {
                // Before ready, the same task slot still owns the load timeout.
                if !isPaused, isActive, openedAt != nil { armFirstFrameWatchdog() }
                return
            }
            if isPaused { audioBadge.paused() } else { audioBadge.resumed() }
        }
    }
    /// When the audio-format badge is on screen (held while paused, 15 s after).
    @Published private(set) var audioBadge = AudioBadgeSchedule()
    @Published private var bufferingSpinner = false
    @Published private var stalledSeek = false
    var showRebuffer: Bool { bufferingSpinner || stalledSeek || restore.loading }
    @Published var loadingStatus = "Loading…"
    @Published private(set) var preparingProgress: Double?
    @Published var isSwitchingSource = false
    @Published private(set) var exitCover = false
    @Published private(set) var resyncCover = false
    /// Non-animated black cover while skipping or blacking out a nudity scene.
    @Published private(set) var filterSceneCover = false

    // MARK: UI state
    @Published var overlay: PlayerOverlay = .none {
        didSet {
            // The cache bar refreshes only while it can be seen, and at once when
            // the transport bar or the Info sheet opens.
            if cacheBarVisible, overlay != oldValue {
                lastCacheSpansAt = Date()
                refreshCacheSpans()
            }
        }
    }
    @Published private(set) var controlsSession = 0
    @Published var focusArea: PlayerFocusArea = .video
    let infoArrow = PassthroughSubject<(PlayerFocus, Edge), Never>()
    @Published var infoTab: InfoTab = .info
    @Published var showWallClock = false
    @Published var scrub: ScrubState?
    @Published private(set) var nudgeDelta: Double?
    @Published private(set) var quickSeekHUD: Double?
    @Published private(set) var toast: String?
    @Published private(set) var introRange: ClosedRange<Double>? { didSet { refreshSkipIntroShown() } }
    @Published private(set) var creditsStart: Double?
    @Published private(set) var introDismissed = false { didSet { refreshSkipIntroShown() } }
    /// `showsSkipIntro`, published only when it flips (the clock is not on the model).
    @Published private(set) var skipIntroShown = false
    /// The engine's video size, published when it changes (VideoHost's aspect/shift transform).
    @Published private(set) var videoNaturalSize: CGSize = .zero
    @Published var zoom: VideoScaling = .normal
    @Published var aspect: AspectChoice = .auto
    @Published var shift: VerticalShift = .none
    @Published private(set) var speed: Float = 1
    @Published private(set) var audioSync: Double = 0
    @Published var upNextRemaining: Double?
    @Published var upNextTotal: Double = 10
    @Published var nextVideo: MetaVideo?
    @Published var isFinished = false
    @Published private(set) var videoInfo = VideoFormatInfo()
    @Published private(set) var audioInfo = AudioFormatInfo()
    @Published private(set) var audioRoute: AudioRoute?
    @Published private(set) var audioTracks: [EngineTrack] = []
    @Published private(set) var selectedAudioID: String?
    @Published var episodeList: [MetaVideo] = []
    @Published private(set) var cacheStatus: [String] = []
    @Published private(set) var pipActive = false

    let subtitles = SubtitleController()
    let contentFilter = ContentFilterController()
    /// Optional cached stills for the scrubber.
    let decisions = PlaybackDecisionLog()
    let settings: PlayerSettingsStore
    private let stores = AppStores.shared

    // MARK: Session bookkeeping
    private var tickTimer: Timer?
    /// 0.1 s subtitle clock, running only while a subtitle is selected.
    private var subtitleTimer: Timer?
    var hideTask: Task<Void, Never>?
    var displayResyncTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var stallSince: Date?
    private var reopeningFilterSkip = false
    private var filterStall: (sourceTime: Double, since: TimeInterval)?
    private var rebufferTask: Task<Void, Never>?
    private var nudgeTask: Task<Void, Never>?
    private var seekPlayWatch: Task<Void, Never>?
    /// §7.18 hybrid disk cache: the duration was handed over for this load.
    private var cacheDurationNoted = false
    private var lastCacheSpansAt = Date.distantPast
    /// Disk-cached stretches as 0…1 fractions of the RUNTIME (calibrated from bytes).
    private(set) var cacheSpans: [ClosedRange<Double>] = [] {
        didSet { if clock.cacheSpans != cacheSpans { clock.cacheSpans = cacheSpans } }
    }
    private enum CacheRoute { case disabled, direct, proxy }
    private var cacheRoute: CacheRoute = .direct
    private let cacheOwner = UUID()
    /// Numbers the seeks in the diagnostics capture.
    private var seekCount = 0
    private var pauseRevision = 0
    private var audioSelection = AudioTrackSelection()
    /// The engine opened on an acceptable track and the policy left it (logged once).
    private var keptEngineAudio = false
    private var triedLinks: Set<String> = []
    private var sessionStart: Date = Date()
    private var lastProgressSave = Date.distantPast
    private var lastTransientSave = Date()
    var autoAdvanceCount = 0
    var shuffleOrder: [String] = []
    var lastMenuAt = Date.distantPast
    var lastPlayPause: (Date, String)?
    var playPauseStamps: [Date] = []
    private var pausedAt: Date?
    private var suspendedAt: Date?
    private var returnedFromHome = false
    @Published private var restore = ForegroundRestore()
    private var restoreTask: Task<Void, Never>?
    var upNextCancelled = false
    let transitions = PlaybackTransitions()
    var isTornDown: Bool { transitions.isTornDown }
    var isActive: Bool { !isTornDown && !exitCover }
    var episodeListTask: Task<Void, Never>?
    var upNextTask: Task<Void, Never>?
    private var introTask: Task<Void, Never>?
    var swipeRun: (count: Int, last: Date)?
    /// Arrow-press skip runs (see `skipPress`).
    var skipRun = SkipRun()
    var lastPanAt = Date.distantPast
    private var openedAt: Date?

    /// The screen moves focus here when set (then clears it).
    @Published var requestedFocus: PlayerFocusArea?
    /// The screen focuses this glyph when set (then clears it).
    @Published var requestedGlyph: String?
    /// The glyph that has focus while `focusArea == .glyphs` (set by the screen).
    var focusedGlyph: String?
    /// Where a full-screen picker returns to on Menu.
    var returnOverlay: PlayerOverlay?
    /// A full-screen picker opened from inside the info sheet.
    @Published var infoPickerOpen = false
    var alternativesSearch: StreamSearch?
    /// The sources picker lists the *next* episode's links (Up Next → Select Source).
    @Published var pickingNextSource = false
    @Published var nextEntries: [StreamEntry] = []
    var nextSourceSearch: StreamSearch?
    /// The next episode whose search was started ahead of Up Next
    /// (`PrewarmPolicy.searchStart`), so it starts once per episode.
    var nextPrefetchVideoID: String?
    /// Waits for that search, resolves its top link and warms it; cancelling
    /// it cancels the warm.
    var prewarmTask: Task<Void, Never>?
    /// The resolution the warm used. The advance opens exactly this, because a
    /// warm is keyed by the exact URL and headers of the load.
    var prewarmedNext: PrewarmedNext?
    /// The error came from an episode advance — Try Again retries the advance.
    var retryAdvance = false
    private(set) var started = false
    /// The player cover is on screen (a disappear only tears down if it stays gone).
    var screenVisible = false
    private var pipStorage: PiPCoordinator?
    /// Built on first use (most sessions never open PiP).
    private var pip: PiPCoordinator {
        if let p = pipStorage { return p }
        let p = PiPCoordinator(vm: self)
        pipStorage = p
        return p
    }
    /// For per-frame questions that must not build a coordinator just to answer no.
    private var pipIfCreated: PiPCoordinator? { pipStorage }
    var currentRequest: PlaybackRequest { request }

    init(request: PlaybackRequest) {
        self.request = request
        meta = request.meta
        video = request.video
        entry = request.entry
        allEntries = request.allEntries
        settings = AppStores.shared.player
        zoom = AppStores.shared.player.value.videoScaling
        playback = PlaybackPosition(resume: request.resumePosition ?? 0)
        if request.shuffle { shuffleOrder = Self.makeShuffle(meta: request.meta, current: request.video) }
        subtitles.delay = AppStores.shared.player.value.subtitleDelay
        let mem = PlaybackMemory.get(titleKey)
        speed = mem.speed
        audioSync = mem.audioSync
        DisplayModeManager.shared.onLog = { [weak self] line in self?.decisions.log("display", "", line) }
    }

    private var subtitleShowKey: String? {
        guard meta.isSeries else { return nil }
        return "subtitles:\(ProfileScope.current):\(meta.id)"
    }

    var titleKey: String { video?.id ?? meta.id }
    /// Sources shorter than 180 s are add-on notice clips ("link expired" videos).
    var isNoticeClip: Bool { duration > 0 && duration < 180 }
    var displayTime: Double { scrub?.target ?? (nudgeDelta.map { playback.wanted + $0 } ?? playback.wanted) }

    // MARK: - Lifecycle

    func start() {
        guard isActive, !started else { return }
        started = true
        sessionStart = Date()
        loadingStatus = playback.wanted > 1 ? "Resuming…" : "Loading…"
        openEngine(chooseEngine(), url: request.url, headers: request.headers, startAt: playback.wanted, trace: request.trace)
        startTick()
        computeNextEpisode()
        onNowPlayingChanged?(meta, video)
        let session = AVAudioSession.sharedInstance()
        for name in [AVAudioSession.renderingModeChangeNotification, AVAudioSession.routeChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(audioRouteChanged), name: name, object: session)
        }
        refreshAudioRoute()
        NotificationCenter.default.addObserver(self, selector: #selector(didBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appWillResign), name: UIApplication.willResignActiveNotification, object: nil)
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(appReturning(_:)), name: name, object: nil)
        }
    }

    func chooseEngine() -> EngineKind {
        decisions.log("engine", "AetherEngine", "VOD: TrueHD 5.1.2 (.render(.l512)) and Dolby Vision Profile 7 → 8.1")
        return .aether
    }

    var containerExtension: String {
        let candidates: [String?] = [entry.stream.behaviorHints?.filename, request.url.lastPathComponent, request.url.path]
        for c in candidates.compactMap({ $0 }) {
            let e = (c as NSString).pathExtension.lowercased()
            if ["mp4", "m4v", "mov", "m3u8", "mkv", "avi", "ts", "m2ts", "flv", "webm", "wmv", "mpg"].contains(e) { return e }
        }
        if request.url.absoluteString.contains(".m3u8") { return "m3u8" }
        return ""
    }

    // Source and episode requests supersede each other.
    func transition(_ resolve: @escaping @MainActor (UInt64) async -> Void) {
        guard isActive else { return }
        upNextTask?.cancel()
        retryAdvance = false
        isSwitchingSource = true
        transitions.start { [weak self] token in
            await resolve(token)
            guard let self, self.transitions.isCurrent(token) else { return }
            self.isSwitchingSource = false
        }
    }

    func cancelTransition() {
        transitions.cancel()
        isSwitchingSource = false
    }

    /// Called for a replacement engine or actual exit, never for PiP parking.
    private func cancelPlaybackWork() {
        restoreTask?.cancel()
        restoreTask = nil
        restore.cancel()
        stalledSeek = false
        filterStall = nil
        bufferingSpinner = false
        displayResyncTask?.cancel()
        displayResyncTask = nil
        cancelTransition()
        watchdog?.cancel()
        rebufferTask?.cancel()
        seekPlayWatch?.cancel()
        nudgeTask?.cancel()
        nudgeDelta = nil
        quickSeekHUD = nil
        scrub = nil
        upNextTask?.cancel()
        upNextRemaining = nil
        episodeListTask?.cancel()
        introTask?.cancel()
        // Alternatives belong to the title, so a same-title failover keeps collecting links.
        if let search = alternativesSearch,
           !isActive || search.meta.id != meta.id || search.video?.id != video?.id {
            search.cancel()
            alternativesSearch = nil
        }
        cancelNextSearch()
        pickingNextSource = false
        engine?.delegate = nil
    }

    private func openEngine(_ kind: EngineKind, url: URL, headers: [String: String], startAt: Double,
                            trace: PlaybackTrace? = nil, afterFailedSkip: Bool = false) {
        guard isActive else { return }
        cancelPlaybackWork()
        reopeningFilterSkip = afterFailedSkip
        // P5: a replacement, never an exit. AetherEngine's default stop resets
        // preferredDisplayCriteria, so every episode advance, source switch,
        // failover and retry bounced the TV DV/24p -> menu mode -> DV/24p (two
        // HDMI handshakes, black, a possible Arc audio drop). The real exit
        // still releases the display (`exit()` -> `releaseForExit()`).
        contentFilter.detach()
        engine?.stop(resetDisplayCriteria: false)
        let e = AetherPlaybackEngine(isLive: false)
        e.pictureInPictureActive = pipActive
        returnedFromHome = false
        suspendedAt = nil
        e.delegate = self
        engine = e
        engineKind = e.kind
        loadEpisodeList()
        subtitles.engine = e
        subtitles.reset(showPreference: subtitleShowKey.flatMap { PlaybackMemory.get($0).subtitlesEnabled })
        subtitles.loadAddonSubtitles(meta: meta, video: video, filename: entry.stream.behaviorHints?.filename)
        contentFilter.onRequestFilterSeek = { [weak self, weak e] sceneID, target in
            guard let self, self.isActive, let e, self.engine === e else { return }
            var destination = target
            if let intro = self.introRange, !self.introDismissed, self.settings.value.autoSkipIntros,
               intro.contains(e.currentTime) {
                self.introDismissed = true
                destination = max(destination, intro.upperBound)
            }
            self.seek(to: destination, purpose: .filterScene(sceneID))
        }
        contentFilter.onWarning = { [weak self] message in
            self?.showToast(message, duration: 5.0)
        }
        contentFilter.onSceneCoverChanged = { [weak self] covered in
            self?.filterSceneCover = covered
        }
        contentFilter.attach(engine: e, meta: meta, video: video, entry: entry, subtitles: subtitles,
                             audioSync: audioSync, speed: speed)
        // The previous episode or another cut may still own the stored runtime.
        // Let the new engine confirm this release before redirecting any seek.
        playback.reopen(at: startAt)
        firstFrameShown = false
        audioSelection = AudioTrackSelection()
        keptEngineAudio = false
        audioInfo = AudioFormatInfo()
        videoInfo = VideoFormatInfo()
        engineState = .preparing
        openedAt = nil
        cacheDurationNoted = false
        let playbackURL = cachedPlaybackURL(url, headers: headers)
        let startup = trace ?? PlaybackTrace("reopen")
        request.trace = startup
        startup?.mark("hybrid disk cache \(settings.value.hybridCache ? "on" : "off"), route \(cacheRoute)")
        // The whole URLs and their parts (path, AIOStreams uuid/config, long
        // segments and query values), so a partial URL in an engine line is
        // redacted too.
        e.prepareStartup(trace: startup, secrets: [entry.stream.url, url.absoluteString,
                                                   playbackURL.absoluteString].compactMap { $0 }
                                                   .flatMap { LogSecrets.fragments(of: $0) })
        e.configureNowPlaying(meta: meta, video: video) { [weak self, weak e] command in
            guard let self, let e, self.isActive, self.engine === e, !self.isSwitchingSource else {
                // Consume delayed transport events without restarting a retired session.
                return command != .nextTrack && command != .previousTrack
            }
            switch command {
            case .play:
                if self.isPaused || self.isFinished { self.togglePlayPause() }
            case .pause:
                if !self.isPaused && !self.isFinished { self.togglePlayPause() }
            case .togglePlayPause:
                self.togglePlayPause()
            case .skip(let seconds):
                if seconds.isFinite { self.seek(to: self.playback.wanted + seconds) }
            case .changePosition(let target):
                if target.isFinite { self.seek(to: target) }
            case .nextTrack, .previousTrack:
                return false
            @unknown default:
                return false
            }
            return true
        }
        // Open on the right audio language: the engine resolves it from its one
        // probe. Picking after `.ready` is a select(audio:), a full reload
        // (a 50 GB file opened on Portuguese, then reloaded to English).
        let languages = AudioAtOpen.preferredLanguages(settings: settings.value.preferredAudioLanguage,
                                                       remembered: PlaybackMemory.get(titleKey).audioLanguage)
        e.preferredAudioLanguages = languages
        if !languages.isEmpty { decisions.log("audio", languages.joined(separator: ", "), "languages handed to the open") }
        e.audioDelay = audioSync
        e.start(url: playbackURL, headers: headers, startAt: startAt, autoplay: !isPaused)
        armWatchdog()
        objectWillChange.send()
    }

    /// Cues land within 0.1 s of their time instead of up to 0.25 s late.
    /// Runs whenever visible subtitles are selected OR the content filter is active
    /// (so blanked captions pop up cleanly even when visible subtitles are Off).
    private func syncSubtitleTimer() {
        let wanted = isActive && (subtitles.hasSelection || contentFilter.isActive)
        if wanted, subtitleTimer == nil {
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isActive, let e = self.engine else { return }
                    self.subtitles.tick(time: e.currentTime)
                }
            }
            RunLoop.main.add(timer, forMode: .default)
            subtitleTimer = timer
        } else if !wanted, let timer = subtitleTimer {
            timer.invalidate()
            subtitleTimer = nil
        }
    }

    private func startTick() {
        tickTimer?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .default)
        tickTimer = t
    }

    private func tick() {
        guard isActive, let e = engine else { return }
        if stalledSeek {
            e.checkStalledSeek(paused: isPaused || scrub != nil || isSwitchingSource,
                               online: NetworkPathWatch.shared.isSatisfied)
        }
        let t = e.currentTime
        if firstFrameShown, !restore.loading, !e.needsForegroundVideoRestore, !e.isSeeking {
            playback.observe(t, playing: e.isPlaying && !isPaused)
        }
        let d = e.duration
        if d > 0, abs(d - duration) > 0.5 { duration = d }
        // P7: only a visible change. Publishing every 0.25 s re-ran the whole
        // PlayerScreen body and VideoHost all session, paused included.
        let buffered = e.bufferedTime
        if abs(buffered - bufferedTime) >= 1 { bufferedTime = buffered }
        syncSubtitleTimer()
        // With a subtitle selected the 0.1 s clock ticks it; this one still
        // clears the cue after None.
        if subtitleTimer == nil { subtitles.tick(time: t) }
        if firstFrameShown { subtitles.autoPickIfNeeded(settings: settings.value) }
        if !playback.seeking && !e.isSeeking {
            checkIntroAndCredits(currentTime)
            checkNextPrefetch(currentTime)
            checkUpNextTrigger(currentTime)
        }
        checkStall()
        if let s = scrub, !s.wheel, Date().timeIntervalSince(s.lastInput) > 6 { cancelScrub() }
        // The UI can still show the previous episode until this engine is ready.
        if cacheRoute == .proxy, !cacheDurationNoted, d.isFinite, d > 0 {
            cacheDurationNoted = true
            MediaCacheServer.shared.noteDuration(d)
        }
        if pipActive { pipIfCreated?.updateBridge(self) }
        let natural = e.naturalSize
        if natural != videoNaturalSize { videoNaturalSize = natural }
        refreshSkipIntroShown()
        if cacheBarVisible, Date().timeIntervalSince(lastCacheSpansAt) >= 1 {
            lastCacheSpansAt = Date()
            refreshCacheSpans()
        }
        #if DEBUG
        if CommandLine.arguments.contains("-cacheTrace"), Int(Date().timeIntervalSince1970 * 4) % 20 == 0 {
            let lines = MediaCacheServer.shared.probeLines
            DebugLog.write("CACHETRACE \(lines.prefix(3).joined(separator: " | "))")
        }
        #endif
        if firstFrameShown, !isPaused, Date().timeIntervalSince(lastTransientSave) > 20 {
            lastTransientSave = Date()
            saveProgress(transient: true)
        }
        if overlay == .info, Int(Date().timeIntervalSince1970 * 4) % 4 == 0 { refreshInfo() }
    }

    func refreshInfo() {
        guard isActive, let e = engine else { return }
        engineFormatChanged(e)
        audioTracks = e.audioTracks
        var status: [String] = []
        if e.downloadedBytes > 0 { status.append("Downloaded: \(StreamEntry.formatBytes(e.downloadedBytes))") }
        let ahead = max(0, e.bufferedTime - e.currentTime)
        status.append("Engine buffer: \(Int(ahead))s")
        switch cacheRoute {
        case .disabled: status.append("Cache: disabled in Settings")
        case .direct: status.append("Cache: off (direct stream)")
        case .proxy:
            let health = MediaCacheServer.shared.health
            if health.hasSession {
                status.append("Cache: " + StreamEntry.formatBytes(health.onDiskBytes) + " on disk")
            } else {
                status.append(health.failure == nil ? "Cache: starting" : "Cache: unavailable (direct stream)")
            }
        }
        cacheStatus = status
    }

    // MARK: - Watchdogs

    /// No bytes 12 s · load 30 s (no ready) · first frame 25 s after the container opened → failover.
    private func armWatchdog() {
        watchdog?.cancel()
        // Touch the path monitor so it is running before the first check.
        _ = NetworkPathWatch.shared.isSatisfied
        watchdog = Task { [weak self] in
            // A source that has sent NOTHING in 12 s is not going to open; the
            // next link gets the remaining time. The open logs its first-bytes
            // time ("[open] first bytes after … ms") to tune this. The 30 s
            // check below stays as the backstop for a source that trickles.
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            // No network, no failover: every link would fail the same way.
            // Wait for the path, then give the open its 12 s again.
            if !NetworkPathWatch.shared.isSatisfied {
                self?.decisions.log("watchdog", "no bytes", "network path down — waiting, not failing over")
                while !NetworkPathWatch.shared.isSatisfied {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled else { return }
                }
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                guard !Task.isCancelled else { return }
            }
            if let self, let e = self.engine, !e.isReady, !e.isReopening, e.sourceBytes == .waiting {
                self.decisions.log("watchdog", "no bytes", "nothing received in 12 s")
                self.handleFailure("The stream sent nothing.")
                return
            }
            try? await Task.sleep(nanoseconds: 22_000_000_000)
            guard let self, !Task.isCancelled, self.engine?.isReopening != true else { return }
            if !(self.engine?.isReady ?? false) {
                self.decisions.log("watchdog", "load", "no ready after 30 s")
                self.handleFailure("The stream took too long to open.")
            }
        }
    }

    private func armFirstFrameWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            var gaveSeekExtraTime = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                // The pause observer arms a fresh interval on resume.
                guard let self, !Task.isCancelled, self.isActive,
                      !self.firstFrameShown, !self.isPaused, self.engine?.isReopening != true else { return }
                // After .stalled the seek tracker owns the timeout, including
                // its buffering and offline holds. Keep checking for a picture.
                if self.stalledSeek || self.contentFilter.isFilterRecoveryActive { continue }
                if self.playback.seeking && !gaveSeekExtraTime {
                    gaveSeekExtraTime = true
                    continue
                }
                self.decisions.log("watchdog", "first frame", "no picture after the ready deadline")
                self.handleFailure("No picture after the stream opened.")
                return
            }
        }
    }

    /// Stall 20 s (re-arms after pause/failover). A paused viewer is not a stall.
    private func checkStall() {
        // The ordinary watchdog may switch sources. Watch the actual frame
        // clock separately even if Aether is still seeking or reports playing.
        if contentFilter.isFilterRecoveryActive, let engine {
            stallSince = nil
            guard !isPaused, !isSwitchingSource, !engine.isReopening, !restore.loading,
                  NetworkPathWatch.shared.isSatisfied else { filterStall = nil; return }
            let now = ProcessInfo.processInfo.systemUptime
            if let sample = filterStall, abs(engine.sourceTime - sample.sourceTime) < 0.02 {
                if now - sample.since >= 60, let target = contentFilter.sameSourceReopenTarget() {
                    decisions.log("watchdog", "filter skip", "picture frozen for 60 s, reopening same source")
                    reopenAfterFailedSkip(at: target)
                }
            } else {
                filterStall = (engine.sourceTime, now)
            }
            return
        }
        filterStall = nil
        guard !playback.seeking, firstFrameShown, !isPaused,
              engineState == .buffering, engine?.isReopening != true else { stallSince = nil; return }
        // No network path: the clock waits with it (20 s once it is back).
        guard NetworkPathWatch.shared.isSatisfied else {
            if stallSince != nil { decisions.log("watchdog", "stall", "network path down — waiting, not failing over") }
            stallSince = nil
            return
        }
        if stallSince == nil { stallSince = Date() }
        if let s = stallSince, Date().timeIntervalSince(s) > 20 {
            stallSince = nil
            decisions.log("watchdog", "stall", "buffering 20 s")
            handleFailure("The stream stalled.")
        }
    }

    // MARK: - Failure / failover

    private func reopenAfterFailedSkip(at target: Double) {
        loadingStatus = "Resuming…"
        openEngine(chooseEngine(), url: request.url, headers: request.headers, startAt: target, afterFailedSkip: true)
    }

    private func handleFailure(_ message: String) {
        guard isActive, !isSwitchingSource, !restore.loading else { return }
        if reopeningFilterSkip {
            // The single automatic retry failed. Back and Try Again remain
            // available without silently switching to a different release.
            overlay = .error(message)
            return
        }
        saveProgress(transient: false)
        let resumeAt = playback.wanted
        decisions.log("engine", "AetherEngine", "failed: \(message)")
        failOverToNextLink(message, at: resumeAt)
    }

    /// Move the title to the next ranked link (same add-on, then same
    /// resolution, uncached last); the error card when none is left.
    func failOverToNextLink(_ message: String, at position: Double? = nil) {
        guard isActive, !isSwitchingSource else { return }
        // A cache refusal supersedes the reload. Take its Play before resolving
        // links so a late restore error can't reopen the rejected source.
        if restore.loading {
            restoreTask?.cancel()
            restoreTask = nil
            isPaused = !restore.cancel()
            if !isPaused && overlay == .pauseInfo { overlay = .controls }
        }
        let resumeAt = position ?? playback.wanted
        triedLinks.insert(entry.rejectionKey)
        guard triedLinks.count < 6 else { overlay = .error(message); return }
        if tryNextLink(message, at: resumeAt) { return }

        // Byte-range refusal and the watchdog can report the same failure.
        if case .error = overlay { return }
        let search = fetchAlternatives()
        guard !search.isComplete else { overlay = .error(message); return }
        loadingStatus = "Finding another source..."
        transition { [self] token in
            // Wake on a batch or completion, including results delivered before this task started.
            let (updates, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            search.onProgress = { signal.yield(()) }
            signal.yield(())
            let timeout = Task {
                try? await Task.sleep(for: .seconds(15))
                signal.finish()
            }
            defer {
                timeout.cancel()
                search.onProgress = nil
                signal.finish()
            }
            for await _ in updates {
                guard isActive, transitions.isCurrent(token), alternativesSearch === search else { return }
                if tryNextLink(message, at: resumeAt) { return }
                if search.isComplete { break }
            }
            guard isActive, transitions.isCurrent(token), alternativesSearch === search else { return }
            if !search.isComplete { search.cancel() }
            overlay = .error(message)
        }
    }

    private func tryNextLink(_ message: String, at position: Double) -> Bool {
        let ranked = AutoSelect.rankedCandidates(after: entry, in: allEntries, titleKey: titleKey,
                                                 ranking: settings.value.sourceRanking)
        guard let next = ranked.first(where: { !triedLinks.contains($0.rejectionKey) }) else { return false }
        decisions.log("failover", next.sourceAddonName, "link failed: \(message)")
        switchSource(to: next, at: position, label: "Trying another source…", manual: false)
        return true
    }

    /// `manual`: the viewer picked this link (Sources). A pick that fails to
    /// open leaves the playing link alone (P2); a failover keeps failing over.
    func switchSource(to e: StreamEntry, at position: Double? = nil, label: String = "Switching source…",
                      manual: Bool = true) {
        guard isActive else { return }
        cancelNextSearch()
        let resumeAt = position ?? playback.wanted
        loadingStatus = label
        let trace = PlaybackTrace("source switch")
        transition { [self] token in
            do {
                trace?.mark("resolve started")
                let resolved = try await StreamResolver.resolve(e, video: video, timeout: 30) { [weak self] status in
                    guard let self, self.transitions.isCurrent(token) else { return }
                    self.loadingStatus = status
                }
                guard transitions.isCurrent(token) else { return }
                trace?.mark("resolve complete")
                applyVerdict()
                entry = e
                request.url = resolved.url
                request.headers = resolved.headers
                overlay = .none
                sessionStart = Date()
                openEngine(chooseEngine(), url: resolved.url, headers: resolved.headers, startAt: resumeAt, trace: trace)
                stores.progress.rememberLink(LastLink(stream: e.stream, addonName: e.addonName, rejectionKey: e.rejectionKey, savedAt: Date()),
                                             signature: e.signature, for: titleKey)
            } catch {
                guard transitions.isCurrent(token) else { return }
                trace?.mark("resolve failed")
                cancelTransition()
                triedLinks.insert(e.rejectionKey)
                switch SourceSwitchFailure.outcome(isManualPick: manual) {
                case .keepCurrent:
                    // The current link was never touched: it is still playing
                    // (or still showing its own error card).
                    decisions.log("source", e.sourceAddonName, "picked link didn't open: \(error.localizedDescription)")
                    showToast("That source didn't open")
                case .failOver:
                    handleFailure(error.localizedDescription)
                }
            }
        }
    }

    func setNowPlaying(video newVideo: MetaVideo?, entry e: StreamEntry, entries: [StreamEntry], url: URL, headers: [String: String]) {
        video = newVideo
        entry = e
        allEntries = entries
        request.url = url
        request.headers = headers
        request.video = newVideo
        request.entry = e
        introRange = nil
        creditsStart = nil
        introDismissed = false
        isFinished = false
        triedLinks = []
        sessionStart = Date()
        playback = PlaybackPosition()
        let mem = PlaybackMemory.get(titleKey)
        speed = mem.speed
        audioSync = mem.audioSync
    }

    /// Reopens the engine for the current request (episode advance keeps the display pin).
    func reopen(startAt: Double, trace: PlaybackTrace? = nil) {
        loadingStatus = startAt > 1 ? "Resuming…" : "Loading…"
        openEngine(chooseEngine(), url: request.url, headers: request.headers, startAt: startAt, trace: trace)
    }

    func replay() {
        overlay = .none
        guard engineState == .ended || isFinished else {
            seek(to: 0, keepPaused: false)
            engine?.play()
            return
        }
        // An ended Aether session no longer accepts seeks.
        isFinished = false
        isPaused = false
        pausedAt = nil
        suspendedAt = nil
        playback = PlaybackPosition()
        bufferedTime = 0
        sessionStart = Date()
        introDismissed = false
        upNextCancelled = false
        upNextRemaining = nil
        autoAdvanceCount = 0
        retryAdvance = false
        triedLinks.removeAll()
        reopen(startAt: 0)
    }

    func retry() {
        overlay = .none
        if retryAdvance {
            retryAdvance = false
            playNext(auto: false)
            return
        }
        openEngine(chooseEngine(), url: request.url, headers: request.headers, startAt: playback.wanted)
    }

    // MARK: - Transport

    func togglePlayPause() {
        guard isActive, let e = engine else { return }
        if isFinished { replay(); return }
        if isPaused { resume() } else {
            e.pause()
            isPaused = true
            pausedAt = Date()
            contentFilter.notePaused(true)
            saveProgress(transient: false)
            scrobble("pause")
            // Pausing raises the transport and it stays.
            raiseTransport()
        }
    }

    /// The engine consumes its restore flag as soon as the reload starts.
    /// Keep a later Play even when the flag has already fallen.
    private func restoringVideo(_ e: PlaybackEngine, play: Bool) -> Bool {
        switch restore.request(needsRestore: e.needsForegroundVideoRestore, play: play) {
        case .proceed: return false
        case .wait: return true
        case .reload(let token):
            isPaused = true
            pausedAt = nil
            suspendedAt = nil
            returnedFromHome = false
            seekPlayWatch?.cancel()
            contentFilter.noteForegroundRestoreStarted()
            let position = contentFilter.safeStartPosition(playback.wanted, duration: duration)
            seekCount += 1
            stalledSeek = false
            playback.reopen(at: position)
            restoreTask = Task { [weak self, weak e] in
                guard let e, !Task.isCancelled else { return }
                do {
                    try await e.restoreVideo()
                } catch {
                    guard let self, self.isActive, !Task.isCancelled, self.engine === e,
                          let play = self.restore.finish(token) else { return }
                    // Recreate once through the normal direct/proxy open. Any
                    // failure of this fresh engine follows ordinary failover.
                    self.decisions.log("resume", "reopen", error.localizedDescription)
                    self.isPaused = !play
                    if play && self.overlay == .pauseInfo { self.overlay = .controls }
                    self.reopen(startAt: position)
                    return
                }
                guard let self, self.isActive, !Task.isCancelled, self.engine === e,
                      let play = self.restore.finish(token) else { return }
                self.contentFilter.noteForegroundRestoreFinished()
                if play { self.resume() }
            }
            return true
        }
    }

    func resume() {
        guard isActive, let e = engine, !restoringVideo(e, play: true) else { return }
        let longIdle = pausedAt.map { Date().timeIntervalSince($0) > 300 } ?? false
        let suspended = suspendedAt != nil
        isPaused = false
        pausedAt = nil
        suspendedAt = nil
        contentFilter.notePaused(false)
        let reconnect = !returnedFromHome && (longIdle || suspended)
        returnedFromHome = false
        if reconnect, e.isReady {
            // Stale socket: reconnect-rewind (aimed safely outside any filtered scene).
            decisions.log("resume", "reconnect-rewind", suspended ? "after suspension" : "after long idle")
            seek(to: max(0, playback.wanted - 1), keepPaused: false, purpose: .reconnect)
        }
        e.play()
        scrobble("start")
        // The paused-info card belongs to the pause: back to the plain transport,
        // which then auto-hides (auto-hide only ever clears `.controls`).
        if overlay == .pauseInfo { overlay = .controls }
        scheduleAutoHide()
    }

    /// Every seek keeps the transport state (a skip while paused stays paused).
    /// Never `play()` inside a seek: a seek-play watchdog starts the picture if it didn't move.
    func seek(to time: Double, keepPaused: Bool? = nil, purpose: SeekPurpose = .user) {
        guard isActive, let e = engine else { return }
        let plannedTarget: Double
        // A target moved off a scene must land exactly: a keyframe landing could fall back inside it.
        var exact = purpose.isFilterOwned
        if contentFilter.isActive {
            switch contentFilter.planSeek(requested: time, from: playback.wanted, purpose: purpose,
                                          duration: duration, canSeek: e.canSeek) {
            case .blackout:
                return
            case .seek(let resolved, let adjusted, _):
                plannedTarget = resolved
                if adjusted { exact = true }
            }
        } else {
            plannedTarget = time
        }
        let filterSceneID = contentFilter.pendingSceneID
        let target = max(0, duration > 0 ? min(plannedTarget, duration - 1) : plannedTarget)
        // Preserve the viewer's queued skip presses when an automatic filter skip runs.
        if !purpose.isFilterOwned && (purpose == .user || filterSceneID == nil) {
            nudgeTask?.cancel()
            nudgeDelta = nil
        }
        stalledSeek = false
        stallSince = nil
        playback.seek(to: target)
        if let r = introRange, target < r.lowerBound { introDismissed = false }
        seekPlayWatch?.cancel()
        let revision = pauseRevision
        // `[seek] #n from=… target=… ms=… route=…` in the diagnostics capture
        // (release builds too); the cache tags its serve lines with the same #n.
        seekCount += 1
        let seekID = seekCount
        let from = currentTime
        let route = cacheRoute == .proxy ? "proxy" : "direct"
        let seekStarted = CFAbsoluteTimeGetCurrent()
        if cacheRoute == .proxy { MediaCacheServer.shared.noteSeek(id: seekID) }
        e.seek(to: target, exact: exact, retainLateLanding: filterSceneID != nil) { [weak self, weak e] result in
            let ms = Int((CFAbsoluteTimeGetCurrent() - seekStarted) * 1000)
            PlayerProbe.event("seek", "#\(seekID) from=\(Int(from)) target=\(Int(target)) ms=\(ms) route=\(route) purpose=\(purpose) result=\(result)")
            guard let self, self.isActive, let e, self.engine === e else { return }
            guard self.seekCount == seekID else { return }
            self.stalledSeek = result == .stalled

            // Filter-owned seeks never trigger `handleFailure` / source failover on timeout.
            if let sceneID = filterSceneID {
                self.contentFilter.handleFilterSeekResult(result, sceneID: sceneID)
                switch result {
                case .stalled:
                    return
                case .timedOut:
                    // Keep coherent tracking without advancing watched history or failing over.
                    self.playback.rejected()
                    return
                case .superseded:
                    let wanted = self.playback.wanted
                    self.playback.reopen(at: wanted)
                    return
                case .rejected(let noSession):
                    // As below: a dying session keeps the target for the reopen.
                    if noSession {
                        let wanted = self.playback.wanted
                        self.playback.reopen(at: wanted)
                    } else {
                        self.playback.rejected()
                    }
                    return
                case .landed(let rendered):
                    self.playback.landed(at: rendered)
                }
                let stayPaused = self.pauseRevision == revision ? (keepPaused ?? self.isPaused) : self.isPaused
                if stayPaused { e.pause() }
                self.armSeekPlayWatch(for: e, expectPlaying: !stayPaused, from: self.playback.wanted)
                return
            }

            switch result {
            case .stalled:
                return
            case .timedOut:
                // Preserve the requested target for the replacement source.
                let wanted = self.playback.wanted
                self.playback.reopen(at: wanted)
                self.handleFailure("Playback did not resume after seeking.")
                return
            case .superseded:
                // Teardown can supersede before the source failure arrives.
                // Retain intent for the next open, without touching transport.
                let wanted = self.playback.wanted
                self.playback.reopen(at: wanted)
                self.contentFilter.noteNonFilterSeekEnded()
                return
            case .rejected(let noSession):
                // A load dying under a deferred skip rejects the stash
                // before the failure callback. Keep its target for failover.
                if noSession {
                    let wanted = self.playback.wanted
                    self.playback.reopen(at: wanted)
                } else {
                    self.playback.rejected()
                }
                self.contentFilter.noteNonFilterSeekEnded()
                return
            case .landed(let rendered):
                self.playback.landed(at: rendered)
                self.contentFilter.noteNonFilterSeekLanded()
            }
            let stayPaused = self.pauseRevision == revision ? (keepPaused ?? self.isPaused) : self.isPaused
            if stayPaused { e.pause() }
            self.armSeekPlayWatch(for: e, expectPlaying: !stayPaused, from: self.playback.wanted)
        }
    }

    private func armSeekPlayWatch(for e: PlaybackEngine, expectPlaying: Bool, from: Double) {
        seekPlayWatch?.cancel()
        guard expectPlaying else { return }
        seekPlayWatch = Task { [weak self, weak e] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.isActive, !Task.isCancelled, !self.isPaused, let e, self.engine === e else { return }
            if abs(e.currentTime - from) < 0.2, !e.isPlaying {
                self.decisions.log("seek", "watchdog", "picture didn't move — play()")
                e.play()
            }
        }
    }

    /// Arrow-press skips (`SkipRun`): the first press of a run seeks at once;
    /// presses within 0.65 s of the last add up into one follow-up seek. A press
    /// the other way seeks at once, together with anything still pending.
    func skipPress(_ seconds: Double, hud: Bool) {
        switch skipRun.press(seconds: seconds, at: Date()) {
        case .seekNow(let amount):
            let pending = nudgeDelta ?? 0
            nudgeTask?.cancel()
            nudgeDelta = nil
            seek(to: playback.wanted + pending + amount)
            if hud { flashQuickSeek(pending + amount) }
        case .accumulate(let amount):
            nudge(amount, debounce: SkipRun.window, hud: hud)
        }
    }

    /// Skips accumulate: the first commits immediately when `immediate`, a run on a debounce.
    func nudge(_ seconds: Double, debounce: TimeInterval, immediate: Bool = false, hud: Bool) {
        if immediate, nudgeDelta == nil {
            seek(to: playback.wanted + seconds)
            if hud { flashQuickSeek(seconds) }
            return
        }
        nudgeDelta = (nudgeDelta ?? 0) + seconds
        if hud { quickSeekHUD = nudgeDelta }
        nudgeTask?.cancel()
        nudgeTask = Task { [weak self, weak engine] in
            try? await Task.sleep(nanoseconds: UInt64(debounce * 1_000_000_000))
            guard let self, self.isActive, !Task.isCancelled, let engine, self.engine === engine,
                  let d = self.nudgeDelta else { return }
            let target = self.playback.wanted + d
            self.nudgeDelta = nil
            self.seek(to: target)
            try? await Task.sleep(nanoseconds: 500_000_000)
            if self.isActive, self.engine === engine, self.nudgeDelta == nil { self.quickSeekHUD = nil }
        }
    }

    private func flashQuickSeek(_ s: Double) {
        quickSeekHUD = s
        Task { [weak self, weak engine] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard let self, self.isActive, let engine, self.engine === engine else { return }
            if self.nudgeDelta == nil { self.quickSeekHUD = nil }
        }
    }

    func setSpeed(_ s: Float) {
        speed = s
        engine?.rate = s
        contentFilter.updatePlaybackParameters(speed: s, audioSync: audioSync)
        PlaybackMemory.update(titleKey) { $0.speed = s }
    }

    func setAudioSync(_ v: Double) {
        audioSync = v
        engine?.audioDelay = v
        contentFilter.updatePlaybackParameters(speed: speed, audioSync: v)
        PlaybackMemory.update(titleKey) { $0.audioSync = v }
    }

    func selectAudio(_ t: EngineTrack) {
        audioSelection.didSelectManually()
        engine?.select(audio: t)
        selectedAudioID = t.id
        PlaybackMemory.update(titleKey) { $0.audioLanguage = Languages.normalize(t.language) }
    }

    func selectSubtitle(_ c: SubtitleChoice) {
        guard subtitles.choices.contains(c) else { return }
        subtitles.select(c)
        if let key = subtitleShowKey {
            PlaybackMemory.update(key) { $0.subtitlesEnabled = c != .none }
        } else {
            PlaybackMemory.update(titleKey) { $0.subtitleLanguage = Languages.normalize(c.language) }
        }
    }

    /// Settings language always wins; a per-title remembered pick is only a fallback.
    private func applyAudioLanguagePolicy() {
        guard let e = engine, e.isReady else { return }
        let tracks = e.audioTracks
        guard tracks.count > 1 else { return }
        let pref = settings.value.preferredAudioLanguage
        let inPref = tracks.filter { Languages.matches($0.language, pref) }
        let remembered = PlaybackMemory.get(titleKey).audioLanguage
        let pool = !inPref.isEmpty ? inPref : (remembered.map { r in tracks.filter { Languages.matches($0.language, r) } } ?? [])
        func rank(_ track: EngineTrack) -> AudioTrackRank {
            AudioTrackRank(codec: track.codec, isAtmos: track.isAtmos,
                           channels: track.channels, isDefault: track.isDefault)
        }
        // The engine already opened on one of these (preferredAudioLanguages):
        // keep it unless a better codec tier sits in the same pool (AC-3 opened
        // over a DD+ Atmos track). Switching is a full 1.2-1.4 s reload.
        if AudioAtOpen.keepsEnginePick(selected: e.selectedAudio, pool: pool, id: { (t: EngineTrack) -> String in t.id },
                                       rank: rank) {
            if !keptEngineAudio, let current = e.selectedAudio {
                keptEngineAudio = true
                decisions.log("audio", current.displayName, "opened on it — no reload")
            }
            return
        }
        guard let best = audioSelection.pick(from: pool, rank: rank) else { return }
        if best.id != e.selectedAudio?.id {
            decisions.log("audio", best.displayName, !inPref.isEmpty ? "Settings language" : "remembered for this title")
            e.select(audio: best)
        }
    }

    // MARK: - Chrome

    func raiseTransport() {
        let wasVisible = overlay.transportVisible
        if !wasVisible { controlsSession += 1 }
        overlay = isPaused ? .pauseInfo : .controls
        scheduleAutoHide()
    }

    func hideTransport() {
        hideTask?.cancel()
        if overlay.transportVisible { overlay = .none }
    }

    /// Auto-hides after 5 s while playing; never while paused.
    func scheduleAutoHide() {
        hideTask?.cancel()
        guard !isPaused else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, !Task.isCancelled, !self.isPaused, self.scrub == nil else { return }
            if self.overlay == .controls { self.overlay = .none }
        }
    }

    func noteInteraction() {
        if overlay.transportVisible { scheduleAutoHide() }
    }

    func showToast(_ s: String, duration: TimeInterval = 2.6) {
        toast = s
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0.5, duration) * 1_000_000_000))
            if toast == s { toast = nil }
        }
    }

    // MARK: - Scrub

    func beginScrub() {
        guard duration > 0 else { return }
        let paused = !isPaused
        if paused { engine?.pause() }
        scrub = ScrubState(target: playback.wanted, pausedByScrub: paused)
        hideTask?.cancel()
    }

    // MARK: - Hybrid disk cache (§7.18)

    /// Direct http(s) files play through the localhost caching proxy, which
    /// downloads the film to disk at line speed and serves seeks from it. Fails
    /// open: the proxy relays the origin while it recovers from a failure,
    /// answers 307 to the origin when it can't help at all, and
    /// `beginSession` itself declines HLS and anything non-http.
    func cachedPlaybackURL(_ origin: URL, headers: [String: String]) -> URL {
        let wasProxied = cacheRoute == .proxy
        defer {
            if wasProxied, cacheRoute != .proxy { MediaCacheServer.shared.endSession(owner: cacheOwner) }
        }
        cacheRoute = settings.value.hybridCache ? .direct : .disabled
        guard cacheRoute != .disabled,
              ["http", "https"].contains(origin.scheme?.lowercased() ?? "") else { return origin }
        let proxied = MediaCacheServer.shared.beginSession(origin: origin, headers: headers.isEmpty ? nil : headers,
                                                           owner: cacheOwner) { [weak self, weak engine] note in
            guard let self, self.isActive, let engine, self.engine === engine else { return }
            self.decisions.log("cache", "source unusable", note)
            self.failOverToNextLink("This source stopped sending this title.")
        }
        guard let proxied else {
            decisions.log("cache", "declined", "HLS, non-http, or the listener is unavailable — direct playback")
            return origin
        }
        cacheRoute = .proxy
        return proxied
    }

    /// Cached byte spans → runtime fractions, calibrated piecewise through the
    /// engine's read head (the one byte offset whose playback time is known);
    /// bytes and time disagree by minutes on a variable-bitrate file.
    private func refreshCacheSpans() {
        let cache = MediaCacheServer.shared
        guard cacheRoute == .proxy, duration > 0, cache.hasLiveSession else {
            if !cacheSpans.isEmpty { cacheSpans = [] }
            return
        }
        let (spans, reader) = cache.coveredFractionsAndReader
        let readerTime = min(max(bufferedTime / duration, 0), 1)
        func toTime(_ b: Double) -> Double {
            guard let rb = reader, rb > 0.001, rb < 0.999, readerTime > 0.001, readerTime < 0.999 else { return b }
            return b <= rb ? b * readerTime / rb : readerTime + (b - rb) * (1 - readerTime) / (1 - rb)
        }
        let mapped = spans.map { min(toTime($0.start), 1)...min(toTime($0.end), 1) }.filter { $0.upperBound > $0.lowerBound }
        if mapped != cacheSpans { cacheSpans = mapped }
    }

    func scrubPan(dx: CGFloat) {
        guard var s = scrub, duration > 0 else { return }
        // 4800 points across the whole film, min 0.25 s/point.
        let perPoint = max(duration / 4800, 0.25)
        s.target = max(0, min(duration, s.target + Double(dx) * perPoint))
        s.lastInput = Date()
        scrub = s
        lastPanAt = Date()
    }

    func scrubWheel(angleDelta: Double) {
        guard var s = scrub else { return }
        // 24 s per revolution.
        s.target = max(0, min(duration, s.target + angleDelta / (2 * .pi) * 24))
        s.wheel = true
        s.wheelAngle += angleDelta
        s.lastInput = Date()
        scrub = s
    }

    func endWheel() {
        scrub?.wheel = false
    }

    func scrubJump(_ dir: Int) {
        guard var s = scrub else { return }
        // A rim click at the end of a drag commits instead.
        if Date().timeIntervalSince(lastPanAt) < 0.35 { commitScrub(); return }
        s.target = max(0, min(duration, s.target + Double(dir * settings.value.scrubberJump)))
        s.lastInput = Date()
        scrub = s
    }

    func commitScrub() {
        guard let s = scrub else { return }
        scrub = nil
        if s.pausedByScrub || isPaused { isPaused = false }
        seek(to: s.target, keepPaused: false)
        engine?.play()
        raiseTransport()
    }

    func cancelScrub() {
        guard let s = scrub else { return }
        scrub = nil
        if s.pausedByScrub {
            engine?.play()
            isPaused = false
            scheduleAutoHide()
        } else {
            raiseTransport()
        }
    }

    // MARK: - Skip intro / credits

    private func checkIntroAndCredits(_ t: Double) {
        guard firstFrameShown, let r = introRange, !contentFilter.isFilterRecoveryActive else { return }
        if r.contains(t), !introDismissed, settings.value.autoSkipIntros {
            introDismissed = true
            seek(to: r.upperBound, purpose: .intro)
            showToast("Skipped intro")
        }
    }

    var showsSkipIntro: Bool {
        guard settings.value.skipIntroButton, let r = introRange, !introDismissed else { return false }
        return r.contains(currentTime)
    }

    private func refreshSkipIntroShown() {
        let shown = showsSkipIntro
        if shown != skipIntroShown { skipIntroShown = shown }
    }

    /// The transport bar or the Info sheet: the only places the cache bar shows.
    private var cacheBarVisible: Bool { overlay.transportVisible || overlay == .info || scrub != nil }

    func skipIntro() {
        guard let r = introRange else { return }
        introDismissed = true
        seek(to: r.upperBound, purpose: .intro)
        showToast("Skipped intro")
    }

    private func detectChapters() {
        guard let e = engine, duration > 0 else { return }
        let chapters = e.chapters
        let introWords = ["intro", "opening", "recap", "prologue", "cold open", "avant", "teaser"]
        if let c = chapters.first(where: { c in
            c.start < duration / 2 && (["op", "ncop", "opening", "intro"].contains(c.title.lowercased().trimmingCharacters(in: .whitespaces))
                || introWords.contains { c.title.lowercased().contains($0) })
        }) {
            introRange = c.start...max(c.start + 1, c.end)
            decisions.log("intro", "chapter", c.title)
        }
        // P1: whole credit names only. Prefix and substring matches took
        // "The Locked Door", "Edward" and "Endgame" past 60 % for credits,
        // marked the title watched there and fired Up Next mid-episode.
        if let c = chapters.first(where: { $0.start > duration * 0.6 && ChapterNames.isCredits($0.title) }) {
            creditsStart = c.start
            decisions.log("credits", "chapter", c.title)
        }
        if introRange == nil, settings.value.aniSkip, meta.genres.contains(where: { $0.lowercased().contains("anim") }) {
            introTask?.cancel()
            introTask = Task { [weak self, meta, video, duration] in
                let result = await IntroService.intervals(meta: meta, video: video, duration: duration)
                guard let self, !Task.isCancelled, self.isActive, let iv = result else { return }
                if self.introRange == nil, let i = iv.intro { self.introRange = i }
                if self.creditsStart == nil, let o = iv.outro { self.creditsStart = o.lowerBound }
            }
        }
    }

    // MARK: - Progress, verdicts, scrobble

    func saveProgress(transient: Bool) {
        guard firstFrameShown, duration > 0, !isNoticeClip else { return }
        guard currentTime > 5 else { return }
        let position = playback.savedPosition(duration: duration, credits: creditsStart)
        var p = WatchProgress(id: titleKey, metaID: meta.id, type: meta.type, videoID: video?.id, season: video?.season,
                              episode: video?.episode, position: position, duration: duration, updatedAt: Date(),
                              name: meta.name, poster: meta.poster, background: meta.background, logo: meta.logo,
                              episodeTitle: video?.title, episodeThumbnail: video?.thumbnail)
        if let (link, sig) = stores.progress.takePendingLink(for: titleKey) { p.lastLink = link; p.signature = sig }
        p.signature = p.signature ?? entry.signature
        stores.progress.record(p, transient: transient)
        // ≥ 95 % = finished → mark watched, remove from CW.
        if p.isFinished, !stores.watched.isWatched(titleKey) {
            stores.watched.markWatched(meta: meta, video: video)
        }
        lastProgressSave = Date()
    }

    /// Apply the eight-hour rejection window only when abandoning a source.
    func applyVerdict() {
        guard firstFrameShown else { return }
        let watchedFor = Date().timeIntervalSince(sessionStart)
        if watchedFor < 300 && currentTime < duration * 0.9 {
            RejectedLinks.reject(entry.rejectionKey, title: titleKey)
            decisions.log("verdict", "rejected 8 h", "watched \(Int(watchedFor)) s")
        }
    }

    private func scrobble(_ action: String) {
        guard ScrobblePolicy.allows(signedIn: stores.trakt.isSignedIn, enabled: stores.traktFlags.value.scrobble, isLive: false, isRecording: false, duration: duration) else { return }
        let fraction = currentTime / duration
        let m = meta, v = video
        Task { await TraktService.scrobble(action, meta: m, video: v, progress: fraction) }
    }

    // MARK: - Exit

    /// A replacement must stop the engine before the next one can set display
    /// criteria. No exit animation or link verdict belongs to this transition.
    func endForHandoff() {
        guard !isTornDown else { return }
        // An animated exit already saved progress and queued its Trakt stop.
        if !exitCover {
            saveProgress(transient: false)
            if !isFinished { scrobble("stop") }
        }
        onExit = nil
        pipIfCreated?.stop()
        teardown()
    }

    /// The animated exit in flight, so a deep link can wait for it (P6).
    private(set) var exitTask: Task<Void, Never>?

    /// Keep the cover up while detaching video and waiting for the menu display mode.
    func exit() {
        guard isActive else { return }
        saveProgress(transient: false)
        // A short watch is a valid resume. Only closing an exhausted failover
        // counts against this link (a next-episode lookup can also show an error).
        if case .error = overlay, triedLinks.contains(entry.rejectionKey) {
            applyVerdict()
        }
        // A finished title already sent its stop (`handleEnded`).
        if !isFinished { scrobble("stop") }
        exitCover = true
        tickTimer?.invalidate()
        subtitleTimer?.invalidate()
        subtitleTimer = nil
        cancelPlaybackWork()
        exitTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !isTornDown else { return }
            engine?.pause()
            engine?.view.removeFromSuperview()
            // tvOS switches the panel back to the menu mode now. Wait that out
            // under the black cover: dismissing — or opening the next title —
            // while HDMI renegotiates is what left TVs on a grey screen. (A
            // fixed 0.8 s was shorter than most TVs' switch.)
            if DisplayModeManager.shared.releaseForExit() {
                await DisplayModeManager.shared.waitForSwitch(limit: 6, startWithin: 0.8)
            } else {
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
            guard !isTornDown else { return }
            teardown()
            onExit?()
        }
    }

    // MARK: - Picture in Picture

    /// Native: the AVPlayerLayer route. Others: the generic-view route, when AVKit offers it.
    /// Disabled on all routes while the content filter is active.
    var canPiP: Bool {
        guard !contentFilter.isActive, let e = engine else { return false }
        return e.avPlayerLayer != nil ? PiPCoordinator.isSupported : PiPCoordinator.supportsGeneric
    }

    func startPiP() {
        guard isActive, !contentFilter.isActive, let e = engine else { return }
        overlay = .none
        if let layer = e.avPlayerLayer {
            pip.start(layer: layer)
        } else if PiPCoordinator.supportsGeneric {
            pip.start(genericView: e.view)
        }
    }

    /// Safely exits PiP if the user turns Content Filter on while a session is parked in PiP.
    func handleFilterEnabledWhileInPiP() {
        guard isActive, pipActive else { return }
        if !isPaused {
            engine?.pause()
            isPaused = true
            pausedAt = Date()
            contentFilter.notePaused(true)
        }
        pipIfCreated?.restoreAndStop()
    }

    /// The PiP window is hosting this render view (the player's host must leave it be).
    func pipHolds(_ view: UIView) -> Bool { pipIfCreated?.holds(view) ?? false }

    /// The PiP window's play/pause button.
    func pipSetPlaying(_ playing: Bool) {
        if playing, isPaused { resume() } else if !playing, !isPaused { togglePlayPause() }
    }

    func pipSetMuted(_ muted: Bool) {
        _ = muted
    }

    func stopPiP() { pip.stop() }

    func setPiPActive(_ on: Bool) {
        pipActive = on
        engine?.pictureInPictureActive = on
    }

    func teardown() {
        guard !isTornDown else { return }
        transitions.teardown()
        cancelPrewarm()
        cancelPlaybackWork()
        MediaCacheServer.shared.endSession(owner: cacheOwner)
        cacheSpans = []
        if ProbeGate.isEnabled {
            // After the cache file's rename-and-unlink has had a moment to land.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                PlayerProbe.event("storage", "after playback \(CacheCleaner.measure().diagnosticLine)")
            }
        }
        tickTimer?.invalidate()
        subtitleTimer?.invalidate()
        subtitleTimer = nil
        hideTask?.cancel()
        contentFilter.detach()
        engine?.stop()
        engine = nil
        subtitles.engine = nil
        subtitles.reset()
        NotificationCenter.default.removeObserver(self)
    }

    // Session notifications can arrive off main. Teardown removes both selectors above.
    @objc nonisolated private func audioRouteChanged() {
        Task { @MainActor [weak self] in self?.refreshAudioRoute() }
    }

    /// The read runs off the main actor (`AudioRoute.read`); the result is
    /// published here.
    private func refreshAudioRoute() {
        guard isActive else { return }
        AudioRoute.read { [weak self] route in
            AudioSetup.shared.update(route: route)
            guard let self, self.isActive, route != self.audioRoute else { return }
            self.audioRoute = route
            PlayerProbe.event("route", route.diagnosticLine)
        }
    }

    @objc private func didBackground() {
        if isActive && !pipActive { returnedFromHome = true }
    }

    @objc private func appWillResign() {
        guard isActive, !pipActive else { return }
        restore.suspend()
        suspendedAt = Date()
        if !isPaused {
            engine?.pause()
            isPaused = true
            pausedAt = Date()
            contentFilter.notePaused(true)
            // P4: an error, Up Next, Still Watching or post-play card stays;
            // the pause screen replaced it (an error came back as the pause
            // screen of a dead engine).
            switch overlay {
            case .error, .upNext, .stillWatching, .postPlay: break
            default: overlay = .pauseInfo
            }
        }
        saveProgress(transient: false)
    }

    @objc private func appReturning(_ notification: Notification) {
        guard isActive else { return }
        // The cache's stall clocks are wall-clock: restamp after a suspension.
        MediaCacheServer.shared.noteAppResumed()
        // Aether can still tear down a reload started at willEnterForeground.
        guard notification.name == UIApplication.didBecomeActiveNotification, !pipActive else { return }
        if let engine, !isSwitchingSource { _ = restoringVideo(engine, play: false) }
        guard suspendedAt != nil || restore.loading else { return }
        // Black cover while re-syncing after background (hides garbage frames).
        resyncCover = true
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            resyncCover = false
        }
    }
}

// MARK: - Engine delegate

extension PlayerViewModel: PlaybackEngineDelegate {
    func engine(_ e: PlaybackEngine, startupStatus: String) {
        guard isActive, e === engine, !isSwitchingSource, !firstFrameShown else { return }
        if loadingStatus != startupStatus { loadingStatus = startupStatus }
    }

    func engine(_ e: PlaybackEngine, state: EngineState) {
        guard isActive, e === engine else { return }
        // A failed reload also throws. Let the restore task own its one retry.
        if restore.loading, case .failed = state { return }
        engineState = state
        if state != .buffering {
            stallSince = nil
            rebufferTask?.cancel()
            bufferingSpinner = false
        }
        switch state {
        case .ready:
            openedAt = Date()
            duration = e.duration
            armFirstFrameWatchdog()
            e.rate = speed
            applyAudioLanguagePolicy()
            subtitles.rebuild()
            contentFilter.noteReady(duration: e.duration)
            detectChapters()
            refreshInfo()
        case .buffering:
            rebufferTask?.cancel()
            rebufferTask = Task { [weak self] in
                // Debounced — seek blips must not flash the spinner.
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard let self, !Task.isCancelled, self.engineState == .buffering, self.firstFrameShown else { return }
                self.bufferingSpinner = true
            }
        case .playing, .paused:
            // The first frame comes from the engine's startup ladder
            // (`engineDidRenderFirstFrame`), never from `.playing`: that
            // arrives before the picture and cancelled the 25 s watchdog.
            break
        case .ended:
            // An "end" before any picture is a load failure, not a finished title.
            if !firstFrameShown || duration <= 0 {
                decisions.log("engine", e.kind.label, "ended before the first frame")
                handleFailure("The stream ended before it started.")
            } else {
                handleEnded()
            }
        case .failed(let msg):
            // Either host can publish a terminal failure after the seek callback.
            // A source switch or foreground restore under way already owns the next open.
            if !isSwitchingSource, !restore.loading, let target = contentFilter.sameSourceReopenTarget() {
                decisions.log("filter", "reopen", "same source after skip failure (\(e.lastFailureKind))")
                reopenAfterFailedSkip(at: target)
                return
            }
            decisions.log("engine", e.kind.label, "failed: \(msg)")
            handleFailure(msg)
        case .preparing:
            break
        }
    }

    func engineDidRenderFirstFrame(_ e: PlaybackEngine) {
        guard isActive, e === engine, !firstFrameShown else { return }
        firstFrameShown = true
        audioBadge = AudioBadgeSchedule()
        if isPaused { audioBadge.paused() }
        watchdog?.cancel()
        // The cache's startup hold lifts 4 s after this.
        if cacheRoute == .proxy { MediaCacheServer.shared.noteFirstFrame(owner: cacheOwner) }
        loadingStatus = ""
        if isPaused { e.pause() }
        contentFilter.noteFirstFrameRendered(afterFailedSkip: reopeningFilterSkip)
        reopeningFilterSkip = false
        if isNoticeClip { decisions.log("notice", "clip", "\(Int(duration)) s — no progress saved") }
        scrobble("start")
        refreshInfo()
        if videoInfo.isDolbyVision || audioInfo.atmos != nil { DolbyMemory.markCapable(meta.id) }
        #if DEBUG
        // `-pipTest`: 10 s in, start Picture in Picture (device check; logs the outcome).
        if CommandLine.arguments.contains("-pipTest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak e] in
                guard let self, self.isActive, let e, self.engine === e else { return }
                DebugLog.write("PIPTEST canPiP=\(self.canPiP) engine=\(self.engine.map { "\($0.kind)" } ?? "-")")
                self.startPiP()
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { DebugLog.write("PIPTEST active=\(self.pipActive)") }
            }
        }
        // `-seekTest <sec>`: 12 s in, seek there (engine seek checks without a remote).
        if let i = CommandLine.arguments.firstIndex(of: "-seekTest"), i + 1 < CommandLine.arguments.count {
            let arg = CommandLine.arguments[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self, weak e] in
                guard let self, self.isActive, let e, self.engine === e else { return }
                DebugLog.write("SEEKTEST from=\(self.currentTime) to=\(arg) overlay=\(self.overlay)")
                switch arg {
                case "replay": self.replay()
                case "pause":
                    // Pause, then resume 3 s later: the clock must hold, then roll again.
                    self.togglePlayPause()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak e] in
                        guard let self, self.isActive, let e, self.engine === e else { return }
                        DebugLog.write("SEEKTEST paused 3s time=\(self.currentTime) playing=\(self.engine?.isPlaying ?? false)")
                        self.togglePlayPause()
                    }
                case "audio":
                    // Switch to the other audio track.
                    let tracks = self.engine?.audioTracks ?? []
                    DebugLog.write("SEEKTEST tracks=\(tracks.map { "\($0.id):\($0.displayName)" }) selected=\(self.engine?.selectedAudio?.id ?? "-")")
                    if let other = tracks.first(where: { $0.id != self.engine?.selectedAudio?.id }) { self.engine?.select(audio: other) }
                default:
                    if let t = Double(arg) { self.seek(to: t, keepPaused: false) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak e] in
                    guard let self, self.isActive, let e, self.engine === e else { return }
                    DebugLog.write("SEEKTEST after 6s time=\(self.currentTime) state=\(self.engineState) paused=\(self.isPaused) overlay=\(self.overlay)")
                    DebugLog.write("SEEKTEST audio now \(self.engine?.selectedAudio?.displayName ?? "-") · \(self.engine?.audioInfo.output ?? "-")")
                    for line in MediaCacheServer.shared.probeLines { DebugLog.write("SEEKTEST cache \(line)") }
                    DebugLog.write("SEEKTEST cacheSpans=\(self.cacheSpans.map { String(format: "%.2f-%.2f", $0.lowerBound, $0.upperBound) })")
                }
            }
        }
        // `-scrubTest <sec>`: 12 s in, open a scrub at that time (preview checks without a remote).
        if let i = CommandLine.arguments.firstIndex(of: "-scrubTest"), i + 1 < CommandLine.arguments.count, let t = Double(CommandLine.arguments[i + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self, weak e] in
                guard let self, self.isActive, let e, self.engine === e else { return }
                self.raiseTransport()
                self.beginScrub()
                self.scrub?.target = t
                self.scrub?.lastInput = Date().addingTimeInterval(60)
                DebugLog.write("SCRUBTEST target=\(t)")
            }
        }
        #endif
    }

    func engineFormatChanged(_ e: PlaybackEngine) {
        guard isActive, e === engine else { return }
        let audio = e.audioInfo
        let video = e.videoInfo
        if selectedAudioID != e.selectedAudio?.id { selectedAudioID = e.selectedAudio?.id }
        if audioInfo != audio { audioInfo = audio }
        if videoInfo != video { videoInfo = video }
    }

    func engineTracksChanged(_ e: PlaybackEngine) {
        guard isActive, e === engine else { return }
        subtitles.rebuild()
        contentFilter.noteTracksChanged()
        applyAudioLanguagePolicy()
        refreshInfo()
    }
}

/// AniSkip / IntroDB intervals (opt-in, anime).
enum IntroService {
    struct Intervals { var intro: ClosedRange<Double>?; var outro: ClosedRange<Double>? }

    static func intervals(meta: MetaItem, video: MetaVideo?, duration: Double) async -> Intervals? {
        guard let imdb = meta.imdbID, let ep = video?.episode else { return nil }
        // IMDb → MAL id via arm.haglund.dev, then AniSkip.
        guard let u = URL(string: "https://arm.haglund.dev/api/v2/imdb?id=\(imdb)&include=myanimelist"),
              let obj = try? await HTTP.jsonObject(HTTP.request(u, timeout: 10)),
              let list = obj as? [[String: Any]], let mal = list.compactMap({ $0["myanimelist"] as? Int }).first,
              let url = URL(string: "https://api.aniskip.com/v2/skip-times/\(mal)/\(ep)?types[]=op&types[]=ed&episodeLength=\(Int(duration))"),
              let res = try? await HTTP.jsonObject(HTTP.request(url, timeout: 10)) as? [String: Any],
              let results = res["results"] as? [[String: Any]] else { return nil }
        var out = Intervals()
        for r in results {
            guard let iv = r["interval"] as? [String: Any], let s = iv["startTime"] as? Double, let e = iv["endTime"] as? Double, e > s else { continue }
            if (r["skipType"] as? String) == "op" { out.intro = s...e } else if (r["skipType"] as? String) == "ed" { out.outro = s...e }
        }
        return out
    }
}
