import Foundation

public struct SceneInterval: Equatable, Sendable, Identifiable {
    public let id: Int
    public let rawStart: Double
    public let rawEnd: Double
    public let protectedStart: Double
    public let protectedEnd: Double

    public init(id: Int, rawStart: Double, rawEnd: Double, protectedStart: Double, protectedEnd: Double) {
        self.id = id
        self.rawStart = rawStart
        self.rawEnd = rawEnd
        self.protectedStart = protectedStart
        self.protectedEnd = protectedEnd
    }

    public func contains(_ time: Double) -> Bool {
        time >= protectedStart && time < protectedEnd
    }

    /// Audio protection spans the union of the visual interval and the interval
    /// shifted by effective Audio Sync (positive = voices later).
    public func mutesAudio(at time: Double, effectiveAudioSync: Double, lead: Double = 0) -> Bool {
        let start = min(protectedStart, protectedStart + effectiveAudioSync)
        let end = max(protectedEnd, protectedEnd + effectiveAudioSync)
        return time + max(0, lead) >= start && time < end
    }
}

public enum SeekPurpose: Equatable, Sendable {
    case user
    case intro
    case reconnect
    case filterScene(Int)

    public var isFilterOwned: Bool {
        if case .filterScene = self { return true }
        return false
    }
}

/// Pure scene-skip planning and blackout fallback state machine.
public struct SkipPlanner: Equatable, Sendable {
    public struct Config: Equatable, Sendable {
        public var landingClearance: Double = 0.25
        public var backwardClearance: Double = 3.0
        public var approachLead: Double = 0.20
        public var eofMargin: Double = 2.0
        public var rearmClearance: Double = 1.0
        public var startZeroThreshold: Double = 0.50

        public init() {}
    }

    public enum PlannedAction: Equatable, Sendable {
        /// Seek to `target` (adjusted past or before any protected scene).
        case seek(target: Double, adjusted: Bool, sceneID: Int?)
        /// Unsafe to seek past the scene (e.g. EOF clamp or scene at 0:00 with no escape).
        case blackout(sceneID: Int)
    }

    public enum PlaybackStep: Equatable, Sendable {
        case clear
        case coverAndSkip(sceneID: Int, target: Double)
        case coverBlackout(sceneID: Int)
    }

    public let scenes: [SceneInterval]
    public let config: Config
    /// Scenes whose one automatic skip attempt has already been spent.
    public private(set) var attemptedScenes: Set<Int> = []
    /// Scenes forced into blackout for the current encounter.
    public private(set) var blackoutScenes: Set<Int> = []
    /// After a backward seek lands ~3 s before a scene, avoid immediately
    /// re-skipping until playback is confirmed safely before the scene.
    public private(set) var backwardArmedScene: Int?
    /// Active filter-owned skip awaiting confirmed safe landing.
    public private(set) var pendingSkip: PendingSkip?
    /// True while a timed-out or stalled filter seek is recovering so the 20 s
    /// buffering watchdog does not trigger source failover.
    public private(set) var filterRecoveryActive = false
    /// Software-route skip failure gets at most one same-source reopen before failover.
    public private(set) var softwareReopenUsed = false
    /// The last issued skip, kept until playback is confirmed past it, so a skip that
    /// broke the source (`pendingSkip` is already gone by then) can still reopen it.
    private var unfinishedSkip: PendingSkip?

    public struct PendingSkip: Equatable, Sendable {
        public let sceneID: Int
        public let target: Double
        public let issuedAt: Double
    }

    public init(scenes: [SceneInterval], config: Config = Config()) {
        self.scenes = scenes.sorted { $0.protectedStart < $1.protectedStart }
        self.config = config
    }

    /// The scene containing `time`, if any.
    public func scene(at time: Double) -> SceneInterval? {
        guard time.isFinite else { return nil }
        return scenes.first { $0.contains(time) }
    }

    /// True if `time` is inside any protected scene (picture must stay covered).
    public func isCovered(at time: Double) -> Bool {
        if pendingSkip != nil || filterRecoveryActive { return true }
        return scene(at: time) != nil
    }

    /// True if audio should be muted for a scene at `time`.
    public func isSceneAudioMuted(at time: Double, effectiveAudioSync: Double, lead: Double = 0) -> Bool {
        if pendingSkip != nil || filterRecoveryActive { return true }
        return scenes.contains { $0.mutesAudio(at: time, effectiveAudioSync: effectiveAudioSync, lead: lead) }
    }

    /// Computes a safe forward destination clearing `scene` and any chained scenes,
    /// or `nil` if the destination would hit the EOF clamp (`duration - 1`).
    public func safeForwardTarget(past scene: SceneInterval, duration: Double) -> Double? {
        guard duration.isFinite, duration > 0 else { return nil }
        let maxSeek = duration - 1.0
        var target = scene.protectedEnd + config.landingClearance
        // Chain through any immediately following scene if landing clearance enters it.
        while let next = self.scene(at: target) {
            target = next.protectedEnd + config.landingClearance
        }
        guard target <= maxSeek, duration - scene.protectedEnd >= config.eofMargin else {
            return nil
        }
        // Final verification that clamping will not push target back inside a scene.
        let clamped = min(target, maxSeek)
        guard self.scene(at: clamped) == nil else { return nil }
        return clamped
    }

    /// Computes a safe backward destination ~3 s before `scene`, stepping before any
    /// immediately preceding scene as well. Returns `nil` if a scene starts at 0:00.
    public func safeBackwardTarget(before scene: SceneInterval) -> Double? {
        guard scene.protectedStart > config.startZeroThreshold else { return nil }
        var target = max(0, scene.protectedStart - config.backwardClearance)
        while let earlier = self.scene(at: target) {
            if earlier.protectedStart <= config.startZeroThreshold { return nil }
            target = max(0, earlier.protectedStart - config.backwardClearance)
        }
        return self.scene(at: target) == nil ? target : nil
    }

    /// Adjusts an opening / resume / failover / reopen `startAt` position so playback
    /// does not start inside a scene. If EOF makes skipping unsafe, returns original
    /// `startAt` (caller keeps cover up until confirmed safe).
    public func safeStartPosition(_ startAt: Double, duration: Double, allowSkip: Bool) -> Double {
        guard allowSkip, let hit = scene(at: startAt) else { return startAt }
        return safeForwardTarget(past: hit, duration: duration) ?? startAt
    }

    /// Resolves any seek target according to its purpose and direction.
    public mutating func planSeek(
        requested: Double,
        from current: Double,
        purpose: SeekPurpose,
        duration: Double,
        canSeek: Bool,
        allowSkip: Bool
    ) -> PlannedAction {
        let clampedReq = max(0, duration > 0 ? min(requested, duration - 1) : requested)

        // Any viewer or intro seek supersedes a pending automatic filter skip.
        if !purpose.isFilterOwned {
            pendingSkip = nil
            unfinishedSkip = nil
            filterRecoveryActive = false
        }

        switch purpose {
        case .filterScene(let id):
            guard let targetScene = scenes.first(where: { $0.id == id }) else {
                return .seek(target: clampedReq, adjusted: false, sceneID: nil)
            }
            guard canSeek, allowSkip, let safe = safeForwardTarget(past: targetScene, duration: duration) else {
                blackoutScenes.insert(id)
                pendingSkip = nil
                unfinishedSkip = nil
                return .blackout(sceneID: id)
            }
            return .seek(target: safe, adjusted: true, sceneID: id)

        case .reconnect:
            // Keep the reconnect seek running (it refreshes stale sockets),
            // but never let the 1 s rewind re-enter a scene.
            if let hit = scene(at: clampedReq) {
                if let safe = safeForwardTarget(past: hit, duration: duration), allowSkip {
                    return .seek(target: safe, adjusted: true, sceneID: hit.id)
                }
                // Stay at current position if it is already safe; otherwise refresh under cover.
                if current.isFinite, current >= 0, scene(at: current) == nil {
                    return .seek(target: current, adjusted: true, sceneID: hit.id)
                }
                return coveredSeek(to: clampedReq, inside: hit)
            }
            return .seek(target: clampedReq, adjusted: false, sceneID: nil)

        case .intro:
            // Merge Skip Intro with any scene at the intro's end into a single seek.
            if let hit = scene(at: clampedReq) {
                if let safe = safeForwardTarget(past: hit, duration: duration), allowSkip {
                    attemptedScenes.insert(hit.id)
                    return .seek(target: safe, adjusted: true, sceneID: hit.id)
                }
                return coveredSeek(to: clampedReq, inside: hit)
            }
            return .seek(target: clampedReq, adjusted: false, sceneID: nil)

        case .user:
            guard let hit = scene(at: clampedReq) else {
                // If user deliberately sought earlier than an attempted scene, re-arm it.
                rearmScenes(afterConfirmedPosition: clampedReq)
                return .seek(target: clampedReq, adjusted: false, sceneID: nil)
            }
            let isBackward = requested < current
            if isBackward {
                if let before = safeBackwardTarget(before: hit) {
                    backwardArmedScene = hit.id
                    rearmScenes(afterConfirmedPosition: before)
                    return .seek(target: before, adjusted: true, sceneID: hit.id)
                }
                // Scene starts at 0:00: go past it if allowed, else stay at 0 under cover.
                if allowSkip, let after = safeForwardTarget(past: hit, duration: duration) {
                    attemptedScenes.insert(hit.id)
                    return .seek(target: after, adjusted: true, sceneID: hit.id)
                }
                return .seek(target: 0, adjusted: true, sceneID: hit.id)
            } else {
                if allowSkip, let after = safeForwardTarget(past: hit, duration: duration) {
                    attemptedScenes.insert(hit.id)
                    return .seek(target: after, adjusted: true, sceneID: hit.id)
                }
                return coveredSeek(to: clampedReq, inside: hit)
            }
        }
    }

    /// The viewer's own seek is never dropped: with no safe way past the scene it
    /// runs as asked and the scene plays out under blackout.
    private mutating func coveredSeek(to target: Double, inside scene: SceneInterval) -> PlannedAction {
        blackoutScenes.insert(scene.id)
        return .seek(target: target, adjusted: false, sceneID: scene.id)
    }

    /// Evaluates continuous playback position and decides whether to stay clear,
    /// issue an automatic skip, or hold blackout.
    public mutating func evaluate(
        displayTime: Double,
        renderedTime: Double?,
        duration: Double,
        canSeek: Bool,
        allowSkip: Bool,
        isSeeking: Bool,
        isRestoring: Bool,
        now: Double
    ) -> PlaybackStep {
        guard displayTime.isFinite else { return .clear }

        // If a filter skip or late-landing recovery is active, never uncover until
        // the rendered position is confirmed outside every protected scene.
        if let pending = pendingSkip {
            if let rendered = renderedTime, rendered.isFinite, !isSeeking, !isRestoring,
               rendered >= pending.target - 0.5, scene(at: rendered) == nil {
                pendingSkip = nil
                unfinishedSkip = nil
                filterRecoveryActive = false
                return .clear
            }
            return .coverBlackout(sceneID: pending.sceneID)
        }

        if filterRecoveryActive {
            let check = renderedTime ?? displayTime
            if check.isFinite, !isSeeking, !isRestoring, scene(at: check) == nil {
                filterRecoveryActive = false
                return .clear
            }
            return .coverBlackout(sceneID: scene(at: check)?.id ?? 0)
        }

        // Re-arm attempted scenes once playback is confirmed well before them.
        if let rendered = renderedTime, rendered.isFinite {
            rearmScenes(afterConfirmedPosition: rendered)
        }

        // Check whether we are inside or approaching a scene.
        let checkTime = displayTime
        if let skip = unfinishedSkip, !isSeeking, !isRestoring, checkTime >= skip.target, scene(at: checkTime) == nil {
            unfinishedSkip = nil
        }
        guard let hit = scenes.first(where: {
            checkTime + config.approachLead >= $0.protectedStart && checkTime < $0.protectedEnd
        }) else {
            return .clear
        }

        // If a backward seek landed ~3 s before this scene, wait until normal
        // forward playback actually enters the approach window.
        if backwardArmedScene == hit.id {
            if checkTime < hit.protectedStart - config.approachLead {
                return .clear
            }
            backwardArmedScene = nil
        }

        // Conditions that require blackout fallback instead of an automatic skip:
        // - scene starts at 0:00 (no pre-roll) and we are at the very start
        // - route doesn't allow automatic skip (e.g. software route default)
        // - scene already used its one automatic skip attempt or is marked blackout
        // - target would be clamped into the scene near EOF
        // A seek or restore in flight (or a source not ready to seek) only holds the
        // cover: it must not spend the scene's one skip.
        let startsAtZero = hit.protectedStart <= config.startZeroThreshold && checkTime <= config.startZeroThreshold
        if startsAtZero || !allowSkip || attemptedScenes.contains(hit.id) || blackoutScenes.contains(hit.id) {
            blackoutScenes.insert(hit.id)
            return .coverBlackout(sceneID: hit.id)
        }
        guard canSeek, !isSeeking, !isRestoring else { return .coverBlackout(sceneID: hit.id) }

        guard let target = safeForwardTarget(past: hit, duration: duration) else {
            blackoutScenes.insert(hit.id)
            return .coverBlackout(sceneID: hit.id)
        }

        attemptedScenes.insert(hit.id)
        let skip = PendingSkip(sceneID: hit.id, target: target, issuedAt: now)
        pendingSkip = skip
        unfinishedSkip = skip
        return .coverAndSkip(sceneID: hit.id, target: target)
    }

    /// Records the outcome of a filter-owned seek.
    /// Never tells the caller to fail over on timeout; enters blackout / late-landing watch instead.
    public mutating func handleFilterSeekResult(
        _ result: SeekTracker.Result,
        sceneID: Int,
        renderedTime: Double?
    ) -> Bool {
        switch result {
        case .stalled:
            filterRecoveryActive = true
            return true
        case .timedOut:
            pendingSkip = nil
            blackoutScenes.insert(sceneID)
            filterRecoveryActive = true
            return true
        case .rejected:
            pendingSkip = nil
            blackoutScenes.insert(sceneID)
            filterRecoveryActive = false
            return true
        case .superseded:
            pendingSkip = nil
            filterRecoveryActive = false
            return false
        case .landed(let reported):
            // Never trust `.landed` alone: Aether can report recovery within 5 s of target.
            // Confirm rendered position is past the scene before clearing cover.
            let actual = renderedTime ?? reported
            if actual.isFinite, scene(at: actual) == nil,
               let pending = pendingSkip, actual >= pending.target - 0.5 {
                pendingSkip = nil
                unfinishedSkip = nil
                filterRecoveryActive = false
                return false
            }
            // Landed short or rendered clock still inside scene -> stay covered under blackout.
            pendingSkip = nil
            blackoutScenes.insert(sceneID)
            filterRecoveryActive = false
            return true
        }
    }

    /// On the software route, a stalled reposition triggers `.softwarePipelineFailed`
    /// (the seek's own result arrives first and ends `pendingSkip`). A skip that never
    /// recovers leaves the transport frozen. Allow one same-source reopen at the safe
    /// target before normal failover applies.
    public mutating func shouldReopenSameSourceOnSoftwareFailure() -> Double? {
        guard !softwareReopenUsed, let pending = pendingSkip ?? unfinishedSkip else { return nil }
        softwareReopenUsed = true
        let target = pending.target
        pendingSkip = nil
        unfinishedSkip = nil
        blackoutScenes.insert(pending.sceneID)
        filterRecoveryActive = false
        return target
    }

    public mutating func noteConfirmedSafePosition(_ time: Double) {
        guard time.isFinite, scene(at: time) == nil else { return }
        if let pending = pendingSkip, time >= pending.target - 0.5 {
            pendingSkip = nil
            unfinishedSkip = nil
            filterRecoveryActive = false
        } else if filterRecoveryActive {
            filterRecoveryActive = false
        }
        rearmScenes(afterConfirmedPosition: time)
    }

    public mutating func resetForNewSource() {
        attemptedScenes.removeAll()
        blackoutScenes.removeAll()
        backwardArmedScene = nil
        pendingSkip = nil
        unfinishedSkip = nil
        filterRecoveryActive = false
        softwareReopenUsed = false
    }

    private mutating func rearmScenes(afterConfirmedPosition pos: Double) {
        for s in scenes where pos <= s.protectedStart - config.rearmClearance {
            attemptedScenes.remove(s.id)
            blackoutScenes.remove(s.id)
        }
    }
}
