import AVFoundation
import Combine
import MediaPlayer
import UIKit
import GlassPlayback
import GlassCore

/// The only playback engine for movies and episodes.
///
/// TrueHD Atmos is rendered to a 5.1.2 bed (`objectAudioRendering: .render(.l512)`),
/// which tvOS 27 sends to the Sonos Arc as Dolby MAT. E-AC-3 JOC stays a
/// stream copy on the loopback HLS path (FFmpegBuild's `dec3` box). Dolby
/// Vision Profile 7 is rewritten to 8.1, and a FEL's curves are folded when
/// the `DolbyVisionFelCurves` trait is linked.
@MainActor
final class AetherPlaybackEngine: PlaybackEngine {
    let kind: EngineKind = .aether
    weak var delegate: PlaybackEngineDelegate? {
        didSet { if delegate == nil { abandonReopening() } }
    }
    let view: UIView

    private let core: AetherEngine?
    private let live: Bool
    private var bag = Set<AnyCancellable>()
    private var loadTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var trace: PlaybackTrace?
    private var registeredSecrets: [String] = []
    private var rateValue: Float = 1
    private var delayValue: Double = 0
    private var ready = false
    /// First frame from the startup ladder (`.presenting`), with a
    /// clock-moved fallback; see `FirstFrameGate`.
    private var firstFrame = FirstFrameGate()
    private var firstFrameFallback: Task<Void, Never>?
    /// When the current open started, for the first-bytes time in the log.
    private var openStartedAt: CFAbsoluteTime?
    private var audio: [EngineTrack] = []
    private var objectLayout: String?
    private var subtitles: [EngineTrack] = []
    private let bootError: String?
    /// The open under way: from `start` until the engine's load returns.
    private struct Opening {
        let url: URL
        var startAt: Double
        var options: LoadOptions
    }
    private var opening: Opening?
    private var hdmi = HDMIRecovery()
    private var lastRoute: AudioRoute?
    /// HDMI dropped during this open and the load was stopped: no session.
    private var waitingForHDMI = false
    /// From that drop until the second load shows a picture. Reported as
    /// buffering, so a picture that was already up gets the spinner.
    private var reopeningAfterHDMI = false
    var isReopening: Bool { reopeningAfterHDMI }
    private var reopenWatch: Task<Void, Never>?
    /// Counts opens and stops, so a late route reading can't reach the next.
    private var openID = 0
    private var nowPlaying: [String: Any] = [:]
    /// Ordered audio languages for the next load's single probe, so the first
    /// frame opens on the right track instead of reloading after `.ready`.
    var preferredAudioLanguages: [String] = []
    private(set) var lastFailureKind: EngineFailureKind = .general
    var onFilterClockSample: ((_ currentTime: Double, _ sourceTime: Double, _ followsPicture: Bool) -> Void)?
    var onPrimarySubtitleCuesChanged: (([FilterLine]) -> Void)?
    var onSecondarySubtitleCuesChanged: (([FilterLine]) -> Void)?
    var onHDMIRecovered: (() -> Void)?

    init(isLive: Bool) {
        self.live = isLive
        do {
            let core = try AetherEngine()
            // Avoid a second continuous read of interleaved video. Aether
            // still recovers bitmap cues spanning the landing after a seek.
            core.maximumSubtitleAdvanceSeconds = 0
            self.core = core
            let surface = AetherPlayerView(frame: .zero)
            core.bind(view: surface)
            self.view = surface
            self.bootError = nil
            observe(core)
        } catch {
            self.core = nil
            self.view = UIView()
            self.bootError = error.localizedDescription
        }
    }

    private func observe(_ core: AetherEngine) {
        core.$state
            .sink { [weak self] state in
                Task { @MainActor in self?.apply(state) }
            }
            .store(in: &bag)
        // Aether can stay in .playing throughout a rebuffer. Forward both
        // edges, without treating the initial false value as a recovery.
        core.$isBuffering.removeDuplicates().dropFirst()
            .sink { [weak self] buffering in
                Task { @MainActor in
                    guard let self, self.ready, self.core?.state == .playing else { return }
                    self.delegate?.engine(self, state: buffering ? .buffering : .playing)
                }
            }
            .store(in: &bag)
        core.$audioTracks
            .sink { [weak self] tracks in
                Task { @MainActor in self?.publishAudio(tracks) }
            }
            .store(in: &bag)
        // Telemetry is sampled at 1 Hz. Never reuse the previous track's
        // renderer while waiting for the new track's first sample.
        core.$activeAudioTrackIndex.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectLayout = nil
                self?.formatChanged()
            }
            .store(in: &bag)
        core.diagnostics.$liveTelemetry
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sample in
                let layout = sample?.objectAudio?.layout.rawValue
                guard let self, self.objectLayout != layout else { return }
                self.objectLayout = layout
                self.formatChanged()
            }
            .store(in: &bag)
        core.$audioDelivery.map { _ in () }
            .merge(with: core.$videoFormat.map { _ in () },
                   core.$dolbyVisionConversion.map { _ in () },
                   core.$videoRoute.map { _ in () })
            .sink { [weak self] in self?.formatChanged() }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let opening = self.opening else { return }
                self.readRoute(lostDuring: Self.hdmiWentAway(note) ? opening : nil)
            }
            .store(in: &bag)
        core.$subtitleTracks
            .sink { [weak self] tracks in
                Task { @MainActor in self?.publishSubtitles(tracks) }
            }
            .store(in: &bag)
        core.clock.$sourceTime
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, let core = self.core, let cb = self.onFilterClockSample else { return }
                    cb(core.currentTime, core.sourceTime, core.sourceTimeFollowsPicture)
                }
            }
            .store(in: &bag)
        core.$subtitleCues
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, let cb = self.onPrimarySubtitleCuesChanged else { return }
                    cb(self.primarySubtitleFilterLines())
                }
            }
            .store(in: &bag)
        core.$secondarySubtitleCues
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, let cb = self.onSecondarySubtitleCuesChanged else { return }
                    cb(self.secondarySubtitleFilterLines())
                }
            }
            .store(in: &bag)
    }

    /// From the notification alone: the route itself is read later, off main.
    private static func hdmiWentAway(_ note: Notification) -> Bool {
        let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
        return reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            && previous?.outputs.contains { $0.portType == .HDMI } == true
    }

    // @Published sends before the property is set. Read the committed values.
    private func formatChanged() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.delegate?.engineFormatChanged(self)
        }
    }

    // MARK: PlaybackEngine

    var currentTime: Double { core?.currentTime ?? 0 }
    var sourceTime: Double { core?.sourceTime ?? currentTime }
    var sourceTimeFollowsPicture: Bool { core?.sourceTimeFollowsPicture ?? true }
    var duration: Double { core?.duration ?? 0 }
    var bufferedTime: Double { core?.bufferedPosition ?? 0 }
    var isSeeking: Bool { core?.isSeeking == true }
    var isPlaying: Bool { core?.state == .playing }
    var isReady: Bool { ready }
    var canSeek: Bool { core?.canSeek == true }
    var videoRoute: EngineVideoRoute {
        switch core?.videoRoute ?? .none {
        case .none: return .none
        case .loopback: return .loopback
        case .software: return .software
        case .remoteBypass: return .remoteBypass
        case .audio: return .audio
        }
    }
    var volume: Float {
        get { core?.volume ?? 1.0 }
        set { core?.volume = newValue }
    }
    var activePrimarySubtitleTrackIndex: Int? { core?.activeSubtitleTrackIndex }
    var activeSecondarySubtitleTrackIndex: Int? { core?.activeSecondarySubtitleTrackIndex }
    var naturalSize: CGSize {
        guard let core, core.sourceVideoWidth > 0, core.sourceVideoHeight > 0 else { return .zero }
        return CGSize(width: CGFloat(core.sourceVideoWidth), height: CGFloat(core.sourceVideoHeight))
    }
    var chapters: [Chapter] {
        (core?.mediaChapters ?? []).map { chapter in
            Chapter(start: chapter.startSeconds,
                    end: chapter.startSeconds + chapter.durationSeconds,
                    title: chapter.name)
        }
    }
    var rate: Float {
        get { rateValue }
        set {
            rateValue = newValue
            core?.setRate(newValue)
        }
    }
    var audioTracks: [EngineTrack] { audio }
    var selectedAudio: EngineTrack? {
        guard let id = core?.activeAudioTrackIndex else { return nil }
        return audio.first { $0.index == id }
    }
    var subtitleTracks: [EngineTrack] { subtitles }
    var supportsAudioDelay: Bool { true }
    var audioDelay: Double {
        get { loadTask == nil ? delayValue : (core?.audioDelaySeconds ?? delayValue) }
        set {
            delayValue = newValue
            if loadTask != nil { core?.setAudioDelay(newValue) }
        }
    }
    var downloadedBytes: Int64 { 0 }
    /// From the startup ladder: `.sourceOpened` is "the first bytes arrived".
    private(set) var sourceBytes: SourceByteState = .unknown
    var avPlayerLayer: AVPlayerLayer? { core?.nativePlayerLayer }

    var videoInfo: VideoFormatInfo {
        guard let core else { return VideoFormatInfo() }
        var info = VideoFormatInfo()
        info.codec = core.sourceVideoCodecName
        if core.sourceVideoWidth > 0, core.sourceVideoHeight > 0 {
            info.resolution = CGSize(width: CGFloat(core.sourceVideoWidth), height: CGFloat(core.sourceVideoHeight))
        }
        info.dvProfile = core.sourceDVProfile
        info.isDolbyVision = core.videoFormat == .dolbyVision
        info.isHDR = core.videoFormat == .hdr10 || core.videoFormat == .hdr10Plus || core.videoFormat == .hlg || info.isDolbyVision
        switch core.videoFormat {
        case .sdr: info.dynamicRange = "SDR"
        case .hdr10: info.dynamicRange = "HDR10"
        case .hdr10Plus: info.dynamicRange = "HDR10+"
        case .dolbyVision: info.dynamicRange = "Dolby Vision"
        case .hlg: info.dynamicRange = "HLG"
        }
        let converted = core.dolbyVisionConversion == .profile7ToProfile81
        info.badge = PlaybackBadges.picture(dynamicRange: info.dynamicRange, profile: info.dvProfile,
                                             compatibilityID: core.sourceDVBLCompatID, convertedTo81: converted)
        info.output = info.isDolbyVision && converted ? "Dolby Vision Profile 8.1" : info.dynamicRange
        return info
    }

    var audioInfo: AudioFormatInfo {
        guard let core, let id = core.activeAudioTrackIndex,
              let track = core.audioTracks.first(where: { $0.id == id }),
              let badge = PlaybackBadges.audio(codec: track.codec, layout: track.channelLayout,
                                               channels: track.channels, delivery: core.audioDelivery.rawValue,
                                               joc: track.isAtmos, objectLayout: objectLayout) else {
            return AudioFormatInfo()
        }
        var info = AudioFormatInfo()
        info.trackID = id
        info.badge = badge
        info.codec = track.codec
        info.channels = track.channels > 0 ? track.channels : nil
        info.layout = PlaybackBadges.channelLayout(track.channelLayout, channels: track.channels)
        if badge.isAtmos { info.atmos = "Dolby Atmos" }
        switch core.audioDelivery {
        case .streamCopy: info.output = badge.isAtmos ? "E-AC-3 JOC stream copy" : "Stream copy"
        case .bridged: info.output = badge.isTrueHDAtmos ? "5.1.2 object render" : "Channel bridge"
        case .decoded: info.output = "PCM"
        case .playerManaged: info.output = "AVPlayer"
        case .none, .noAudioInSource, .droppedNoPipeline: break
        }
        return info
    }

    /// Glass uses a custom video surface. Native and software hosts each need
    /// their own opt-in before load to publish the identity staged here.
    func configureNowPlaying(meta: MetaItem, video: MetaVideo?,
                             transport: @escaping @MainActor (NowPlayingRemoteCommand) -> Bool) {
        guard let core else { return }
        core.ownsVideoNowPlayingSession = true
        core.ownsVideoNowPlayingCommands = true
        core.nowPlayingCommandInterceptor = transport
        core.ownsSoftwareNowPlaying = true
        let episode = meta.isSeries ? video : nil
        let title = NowPlayingTitle.format(meta.name, season: episode?.season, episode: episode?.episode,
                                          episodeTitle: episode?.title)
        nowPlaying = [MPMediaItemPropertyTitle: title]
        core.setNowPlayingInfo(nowPlaying)

        let candidates = [meta.poster, meta.posterFallback, episode?.thumbnail, meta.background].compactMap { $0 }
        artworkTask = Task { [weak self] in
            for value in candidates {
                guard !Task.isCancelled else { return }
                guard let url = URL(string: value.hasPrefix("//") ? "https:" + value : value),
                      let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { continue }
                // ImagePipeline decodes with kCGImageSourceShouldCacheImmediately off-main.
                guard let image = await ImagePipeline.shared.image(url, maxPixel: ImageSize.poster) else { continue }
                guard !Task.isCancelled, let self, let core = self.core else { return }
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
                self.nowPlaying = [MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtwork: artwork]
                core.setNowPlayingInfo(self.nowPlaying)
                return
            }
        }
    }

    /// Warm the opening bytes of a source the player is about to open
    /// (AetherEngine #551): the next episode. Only a later load of exactly this
    /// URL with exactly these headers adopts them. Call from a detached task;
    /// cancelling it cancels the fetch and stores nothing. The URL's parts are
    /// redacted from the engine's lines while it runs.
    nonisolated static func prewarm(url: URL, headers: [String: String],
                                    secrets: [String]) async -> (retainedBytes: Int, declined: String?) {
        let registered = Array(Set(secrets).filter(EngineLog.registerSecret))
        defer { registered.forEach { EngineLog.unregisterSecret($0) } }
        let report = await AetherEngine.prewarm(url: url, httpHeaders: headers)
        return (report.retainedBytes, report.declined)
    }

    /// Called once for each new adapter, before its first load.
    func prepareStartup(trace: PlaybackTrace?, secrets: [String]) {
        guard let core else { return }
        self.trace = trace
        registeredSecrets = Array(Set(secrets).filter(EngineLog.registerSecret))
        core.$startupProgress.compactMap { $0 }.removeDuplicates()
            .handleEvents(receiveOutput: { @Sendable progress in
                trace?.mark("checkpoint \(progress.checkpoint) \(progress.completed)/\(progress.total)")
                if progress.isComplete { trace?.mark("first frame") }
            })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] progress in
                guard let self else { return }
                if progress.checkpoint >= .sourceOpened {
                    if self.sourceBytes != .received, let started = self.openStartedAt {
                        let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
                        PlayerProbe.event("open", "first bytes after \(ms) ms")
                    }
                    self.sourceBytes = .received
                } else if self.sourceBytes == .unknown {
                    self.sourceBytes = .waiting
                }
                if progress.isComplete { self.announceFirstFrameIfDue(presenting: true) }
                let label: String
                switch progress.stage {
                case .connecting, .openingContainer: label = "Opening source"
                case .analyzingStreams: label = "Reading tracks"
                case .preparingDisplay: label = "Matching display"
                default: label = "Starting"
                }
                self.delegate?.engine(self, startupStatus: label)
            }
            .store(in: &bag)
    }

    var needsForegroundVideoRestore: Bool { core?.needsForegroundVideoRestore == true }
    var pictureInPictureActive: Bool {
        get { core?.pictureInPictureActive == true }
        set { core?.pictureInPictureActive = newValue }
    }

    func restoreVideo() async throws {
        try await core?.reloadAtCurrentPosition { $0.autoplay = false }
    }

    private var wantsPlayback = false

    func start(url: URL, headers: [String: String], startAt: Double, autoplay: Bool) {
        guard let core else {
            delegate?.engine(self, state: .failed(bootError ?? "AetherEngine failed to start."))
            return
        }
        loadTask?.cancel()
        abandonReopening()
        openID += 1
        ready = false
        firstFrameFallback?.cancel()
        firstFrame = FirstFrameGate(startPosition: startAt > 0.5 ? startAt : 0)
        sourceBytes = .unknown
        openStartedAt = CFAbsoluteTimeGetCurrent()
        delegate?.engine(self, state: .preparing)
        wantsPlayback = autoplay
        var options = LoadOptions()
        options.autoplay = autoplay
        options.audioDelaySeconds = delayValue
        options.objectAudioRendering = .render(.l512)
        options.foldsDolbyVisionFEL = true
        options.dolbyVisionHandling = .automatic
        options.panelPresentsDolbyVision = true
        options.preferDualLayerDolbyVision = false
        options.generatesBackgroundScrubPreviews = false
        options.skipsContainerAttachments = true
        options.isLive = live
        options.httpHeaders = headers
        options.preferredAudioLanguages = preferredAudioLanguages
        // Architect-approved (PR38 item 8), checked against 7.83.1's LoadOptions:
        // start a loopback VOD session once 1.5 s is buffered and filling
        // faster than it plays, instead of waiting out AVPlayer's estimate;
        options.vodStartsPromptly = true
        // on a resumed start ask for only the first 4 MB, so the seek to the
        // resume point keeps the connection instead of a new handshake;
        options.boundsResumedHeadFetch = true
        // and fetch 512 KB of the tail with the head, enough for a
        // three-hour MKV's Cues, so the index isn't one more round trip.
        options.sourceTailPrefetchBytes = 512 * 1024
        opening = Opening(url: url, startAt: startAt, options: options)
        hdmi = HDMIRecovery()
        waitingForHDMI = false
        readRoute()   // what HDMI offers before the display switches
        load(core)
    }

    /// Load `opening`, for the first time or again after an HDMI drop.
    private func load(_ core: AetherEngine) {
        guard let opening else { return }
        let resume = opening.startAt > 0.5 ? opening.startAt : nil
        loadTask = Task { [weak self] in
            do {
                self?.trace?.mark("engine load started")
                _ = try await core.load(url: opening.url, startPosition: resume, options: opening.options)
                guard let self, !Task.isCancelled else { return }
                self.opening = nil
                self.trace?.mark("engine load returned")
                if self.wantsPlayback && !core.needsForegroundVideoRestore { core.play() }
                else { core.pause() }
                if self.rateValue != 1 { core.setRate(self.rateValue) }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.opening = nil
                self.openID += 1   // failed: a late route reading must not revive it
                self.endReopening()
                self.trace?.mark("engine load failed")
                self.delegate?.engine(self, state: .failed(error.localizedDescription))
            }
        }
    }

    // MARK: HDMI drop during a load

    /// `opening` is nil once the first load has returned, but a reading asked
    /// for during the load can land after that: `lostDuring` carries it over.
    private func readRoute(lostDuring lost: Opening? = nil) {
        let id = openID
        AudioRoute.read { [weak self] route in
            guard let self, self.openID == id else { return }
            self.routeRead(route, lostDuring: lost)
        }
    }

    /// No delegate: the player is leaving, or already on another source.
    /// Not in front: tvOS itself changes the display mode around Home.
    private var mayReopen: Bool {
        delegate != nil && UIApplication.shared.applicationState == .active
    }

    private func routeRead(_ route: AudioRoute, lostDuring lost: Opening?) {
        guard mayReopen, var target = opening ?? lost, let core else { return }
        lastRoute = route
        guard !waitingForHDMI, hdmi.dropped(route.hdmi, hdmiWentAway: lost != nil) else { return }
        if opening == nil { target.startAt = max(0, core.seekTarget ?? core.currentTime) }
        opening = target
        reopenAfterHDMI(core)
    }

    /// Nothing loaded, played or sent to HDMI until the route is what it was,
    /// then the same open again. The display keeps the mode it switched to, so
    /// the second load has no switch to run into. A load without a drop never
    /// comes here.
    private func reopenAfterHDMI(_ core: AetherEngine) {
        waitingForHDMI = true
        reopeningAfterHDMI = true
        ready = false
        lastRoute = nil
        loadTask?.cancel()
        firstFrameFallback?.cancel()
        firstFrameFallback = nil
        PlayerProbe.event("hdmi", "dropped during the load (was \(hdmi.channelsBefore ?? 0) channels):"
            + " load stopped, waiting for it")
        delegate?.engine(self, state: .buffering)
        delegate?.engine(self, startupStatus: "Waiting for HDMI")
        core.stop(resetDisplayCriteria: false)
        core.setNowPlayingInfo(nowPlaying)   // stop clears it
        hdmi.restartWait()
        readRoute()
        loadTask = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: UInt64(HDMIRecovery.checkEvery * 1_000_000_000))
                guard let self, !Task.isCancelled, self.delegate != nil else { return }
                guard self.mayReopen else {
                    self.hdmi.restartWait()
                    self.lastRoute = nil
                    continue
                }
                guard case .open(let recovered) = self.hdmi.check(self.lastRoute?.hdmi) else {
                    self.readRoute()
                    continue
                }
                let now = self.lastRoute.map { $0.isHDMI ? "HDMI has \($0.maxChannels) channels" : "no HDMI" }
                PlayerProbe.event("hdmi", "\(recovered ? "back" : "NOT back") after \(self.hdmi.waited)s,"
                    + " \(now ?? "route unknown"): loading again")
                self.waitingForHDMI = false
                self.opening?.options.autoplay = self.wantsPlayback
                // The first load's picture doesn't count for this one. The
                // view model ignores a second first frame.
                self.firstFrame = FirstFrameGate(startPosition: self.opening?.startAt ?? 0)
                self.load(core)
                self.watchReopening()
                return
            }
        }
    }

    /// The view model's own timers stand down while `isReopening`, and a frame
    /// it already had would satisfy them. So the second load must show a new
    /// picture in time, counted only while one could be expected.
    private func watchReopening() {
        reopenWatch?.cancel()
        reopenWatch = Task { [weak self] in
            var waited = 0.0
            while waited < HDMIRecovery.longestWithoutPicture {
                try? await Task.sleep(nanoseconds: UInt64(HDMIRecovery.checkEvery * 1_000_000_000))
                guard let self, !Task.isCancelled, self.reopeningAfterHDMI, self.delegate != nil else { return }
                if self.wantsPlayback, self.mayReopen, NetworkPathWatch.shared.isSatisfied {
                    waited += HDMIRecovery.checkEvery
                }
            }
            guard let self else { return }
            PlayerProbe.event("hdmi", "no picture \(Int(waited))s after loading again")
            self.endReopening()
            self.delegate?.engine(self, state: .failed("No picture after HDMI came back."))
        }
    }

    /// Leaving, or another source is taking over: whatever is still waiting
    /// must not load behind it.
    private func abandonReopening() {
        if waitingForHDMI { loadTask?.cancel() }
        endReopening()
    }

    private func endReopening() {
        reopeningAfterHDMI = false
        reopenWatch?.cancel()
        reopenWatch = nil
    }

    func play() {
        guard !needsForegroundVideoRestore else { return }
        wantsPlayback = true
        guard !waitingForHDMI else { return }
        core?.play()
    }
    func pause() {
        wantsPlayback = false
        guard !waitingForHDMI else { return }
        core?.pause()
    }

    private var seekObservation: AnyCancellable?
    private var seekReport: ((SeekTracker.Result) -> Void)?
    private var seekRequest = 0
    private var seekTracker = SeekTracker()
    private var seekRetainLateLanding = false
    private var lastSeekEventID: UInt64?
    private var lateLandingTicketID: UInt64?

    func seek(to time: Double, exact: Bool, retainLateLanding: Bool, report: @escaping (SeekTracker.Result) -> Void) {
        guard let core else { report(.rejected(noSession: true)); return }
        // A reopening after an HDMI drop goes where the viewer last asked.
        opening?.startAt = time
        if waitingForHDMI {
            report(.rejected(noSession: true))
            return
        }
        if reopeningAfterHDMI, !firstFrame.announced { firstFrame = FirstFrameGate(startPosition: time) }
        seekObservation = nil
        seekReport?(.superseded)
        seekReport = report
        seekRetainLateLanding = retainLateLanding
        lastSeekEventID = nil
        lateLandingTicketID = nil
        seekRequest += 1
        let request = seekRequest
        Task { [weak self] in
            guard let self, self.seekRequest == request else { return }
            self.seekTracker = SeekTracker()
            // Aether publishes synchronously on MainActor. Subscribe before
            // issuing the request and preserve ordering, including rejections.
            self.seekObservation = core.seekEvents.sink { [weak self] event in
                guard let self, self.seekRequest == request else { return }
                self.receiveSeek(event)
            }
            await core.seek(to: time, exact: exact)
        }
    }

    private func receiveSeek(_ event: SeekEvent) {
        guard event.origin == .programmatic || event.origin == .deferred else { return }
        // Watch for a late landing after a filter-owned timeout on the same Aether ticket.
        if let lateID = lateLandingTicketID, event.id == lateID {
            switch event.outcome {
            case .landed(let time):
                lateLandingTicketID = nil
                let report = seekReport
                seekReport = nil
                seekObservation = nil
                report?(.landed(time))
            case .superseded, .rejected:
                lateLandingTicketID = nil
                seekReport = nil
                seekObservation = nil
            default:
                break
            }
            return
        }
        let outcome: SeekTracker.Result
        switch event.outcome {
        case .began:
            lastSeekEventID = event.id
            seekTracker.began(id: event.id, deferred: event.origin == .deferred)
            return
        case .stalled: outcome = .stalled
        case .landed(let time): outcome = .landed(time)
        case .superseded: outcome = .superseded
        case .rejected(let reason): outcome = .rejected(noSession: reason == .noActiveSession)
        @unknown default: return
        }
        guard let result = seekTracker.receive(id: event.id, result: outcome) else { return }
        reportSeek(result)
    }

    func checkStalledSeek(paused: Bool, online: Bool) {
        guard let core else { return }
        // Read the live signals: the delegate maps .seeking and buffering
        // to the same UI state and delivers those transitions asynchronously.
        let working = core.isSeeking || core.seekTarget != nil || core.state == .seeking
            || core.state == .loading || core.playbackPhase == .stalled(reconnecting: true)
        if let result = seekTracker.checkStall(at: ProcessInfo.processInfo.systemUptime,
                                                clock: core.currentTime, playing: core.state == .playing,
                                                paused: paused, online: online,
                                                buffering: core.isBuffering, working: working) {
            reportSeek(result)
        }
    }

    private func reportSeek(_ result: SeekTracker.Result) {
        let report = seekReport
        if result == .timedOut, seekRetainLateLanding, let ticket = lastSeekEventID {
            // Keep observing this Aether ticket so a late landing still notifies the filter.
            lateLandingTicketID = ticket
            report?(result)
            return
        }
        if result != .stalled {
            lateLandingTicketID = nil
            seekReport = nil
            seekObservation = nil
        }
        report?(result)
    }

    func select(audio track: EngineTrack) {
        core?.selectAudioTrack(index: track.index)
    }

    func select(subtitle track: EngineTrack?) {
        if let track {
            core?.selectSubtitleTrack(index: track.index)
        } else {
            core?.clearSubtitle()
        }
    }

    /// Idempotent hidden secondary subtitle selection for the content filter.
    /// Avoids re-selecting an already-active index (which resets cues/decoding state in Aether).
    func selectSecondarySubtitle(index: Int?) {
        guard let core else { return }
        if let index {
            guard core.activeSecondarySubtitleTrackIndex != index else { return }
            core.selectSecondarySubtitleTrack(index: index)
        } else {
            guard core.activeSecondarySubtitleTrackIndex != nil || core.isSecondarySubtitleActive else { return }
            core.clearSecondarySubtitle()
        }
    }

    func primarySubtitleFilterLines() -> [FilterLine] {
        guard let core else { return [] }
        return Self.filterLines(from: core.subtitleCues)
    }

    func secondarySubtitleFilterLines() -> [FilterLine] {
        guard let core else { return [] }
        return Self.filterLines(from: core.secondarySubtitleCues)
    }

    private static func filterLines(from cues: [SubtitleCue]) -> [FilterLine] {
        cues.compactMap { cue in
            guard let text = cue.text, !text.isEmpty else { return nil }
            return FilterLine(cue.startTime, cue.endTime, text)
        }
    }

    func subtitleParts(at time: Double) -> [SubtitlePart] {
        guard let core else { return [] }
        return core.subtitleCues.compactMap { cue in
            guard cue.endTime >= time, cue.startTime <= time + 0.05 else { return nil }
            return Self.part(from: cue)
        }
    }

    func setContentMode(_ mode: UIView.ContentMode) {
        switch mode {
        case .scaleAspectFill: core?.videoGravity = .resizeAspectFill
        case .scaleToFill: core?.videoGravity = .resize
        default: core?.videoGravity = .resizeAspect
        }
    }

    func stop(resetDisplayCriteria: Bool) {
        artworkTask?.cancel()
        artworkTask = nil
        core?.nowPlayingCommandInterceptor = nil
        core?.setNowPlayingInfo([:])
        loadTask?.cancel()
        loadTask = nil
        abandonReopening()
        openID += 1
        opening = nil
        waitingForHDMI = false
        firstFrameFallback?.cancel()
        firstFrameFallback = nil
        seekRequest += 1
        lateLandingTicketID = nil
        seekObservation = nil
        seekReport = nil
        onFilterClockSample = nil
        onPrimarySubtitleCuesChanged = nil
        onSecondarySubtitleCuesChanged = nil
        onHDMIRecovered = nil
        bag.removeAll()
        core?.stop(resetDisplayCriteria: resetDisplayCriteria)
        registeredSecrets.forEach { EngineLog.unregisterSecret($0) }
        registeredSecrets.removeAll()
    }

    // MARK: Mapping

    private func publishAudio(_ tracks: [TrackInfo]) {
        audio = tracks.map { track in
            EngineTrack(id: "a\(track.id)", index: track.id, name: track.name,
                        language: track.language, codec: track.codec,
                        channels: track.channels > 0 ? track.channels : nil,
                        isDefault: track.isDefault, isForced: false, isImage: false,
                        isAtmos: track.isAtmos || track.trueHDAtmos == .atmos
                            || track.profile?.localizedCaseInsensitiveContains("Atmos") == true)
        }
        delegate?.engineTracksChanged(self)
    }

    private func publishSubtitles(_ tracks: [TrackInfo]) {
        subtitles = tracks.map { track in
            EngineTrack(id: "s\(track.id)", index: track.id, name: track.name,
                        language: track.language, codec: track.codec, channels: nil,
                        isDefault: track.isDefault, isForced: track.isForced,
                        isImage: track.codec == "hdmv_pgs_subtitle" || track.codec == "dvd_subtitle" || track.codec == "dvb_subtitle",
                        isAtmos: false,
                        isHearingImpaired: track.isHearingImpaired,
                        isCommentary: track.isCommentary,
                        isNativelyRenderedSubtitle: track.isNativelyRenderedSubtitle)
        }
        delegate?.engineTracksChanged(self)
    }

    private func announceFirstFrameIfDue(presenting: Bool) {
        guard !waitingForHDMI else { return }   // the stopped load's, late
        let playing = core?.state == .playing
        guard firstFrame.shouldAnnounce(presenting: presenting, isPlaying: playing, currentTime: currentTime) else { return }
        firstFrameFallback?.cancel()
        firstFrameFallback = nil
        if reopeningAfterHDMI {
            endReopening()
            PlayerProbe.event("hdmi", "picture is back")
            onHDMIRecovered?()
        }
        trace?.mark(presenting ? "first frame (presenting)" : "first frame (clock moved)")
        delegate?.engineDidRenderFirstFrame(self)
    }

    /// For a path that never reaches `.presenting`: while playing, check the
    /// clock four times a second until it has moved 0.5 s past the start.
    private func watchFirstFrameFallback() {
        guard !firstFrame.announced, firstFrameFallback == nil else { return }
        firstFrameFallback = Task { @MainActor [weak self] in
            for _ in 0..<240 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled, !self.firstFrame.announced else { return }
                self.announceFirstFrameIfDue(presenting: false)
            }
            self?.firstFrameFallback = nil
        }
    }

    private func apply(_ state: PlaybackState) {
        guard !waitingForHDMI else { return }   // the stopped load's, late
        switch state {
        case .idle, .loading:
            if !ready { delegate?.engine(self, state: reopeningAfterHDMI ? .buffering : .preparing) }
        case .playing:
            if !ready {
                ready = true
                delegate?.engine(self, state: .ready)
            }
            delegate?.engine(self, state: .playing)
            // Not a first frame by itself: `.playing` comes before the item is
            // ready. `.presenting` announces it; this only arms the fallback.
            watchFirstFrameFallback()
        case .paused:
            if !ready {
                ready = true
                delegate?.engine(self, state: .ready)
            }
            delegate?.engine(self, state: .paused)
        case .seeking:
            delegate?.engine(self, state: .buffering)
        case .ended:
            endReopening()
            delegate?.engine(self, state: .ended)
        case .error(let message):
            lastFailureKind = core?.errorInfo?.kind == .softwarePipelineFailed ? .softwarePipelineFailed : .general
            endReopening()
            delegate?.engine(self, state: .failed(message))
        }
    }

    private static func part(from cue: SubtitleCue) -> SubtitlePart? {
        switch cue.body {
        case .text(let string):
            let part = SubtitlePart(cue.startTime, cue.endTime, attributedString: NSAttributedString(string: string))
            part.textPosition = placement(cue.placement)
            return part
        case .richText(let runs):
            let text = runs.map(\.text).joined()
            let part = SubtitlePart(cue.startTime, cue.endTime, attributedString: NSAttributedString(string: text))
            part.textPosition = placement(cue.placement)
            return part
        case .image(let image):
            let part = SubtitlePart(cue.startTime, cue.endTime, attributedString: nil)
            let canvas = image.canvasSize == .zero ? CGSize(width: 1920, height: 1080) : image.canvasSize
            part.canvasSize = canvas
            part.origin = CGPoint(x: image.position.origin.x * canvas.width, y: image.position.origin.y * canvas.height)
            part.image = UIImage(cgImage: image.cgImage)
            return part
        }
    }

    /// ASS numpad alignment: 1 bottom-left through 9 top-right.
    private static func placement(_ placement: SubtitleTextPlacement?) -> TextPosition? {
        guard let alignment = placement?.alignment else { return nil }
        var position = TextPosition()
        switch alignment {
        case 7, 8, 9: position.verticalAlign = .top
        case 4, 5, 6: position.verticalAlign = .center
        default: position.verticalAlign = .bottom
        }
        switch alignment {
        case 1, 4, 7: position.horizontalAlign = .leading
        case 3, 6, 9: position.horizontalAlign = .trailing
        default: position.horizontalAlign = .center
        }
        return position
    }
}
