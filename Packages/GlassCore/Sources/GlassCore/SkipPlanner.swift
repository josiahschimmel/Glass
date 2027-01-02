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
    /// Where playback carried on after a redirected seek ended without landing.
    private var resumedFrom: Double?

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
        guard allowSkip, let hit = scene(at: startAt), hit.protectedStart > config.startZeroThreshold else { return startAt }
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
            backwardArmedScene = nil
            finishSkip()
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
            // An automatic intro may start on the same tick. Carry its end in this
            // ticket, unless that would put the landing inside another unsafe scene.
            var target = max(safe, clampedReq)
            if let next = scene(at: target) {
                target = safeForwardTarget(past: next, duration: duration) ?? safe
            }
            return .seek(target: target, adjusted: true, sceneID: id)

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
                return .seek(target: clampedReq, adjusted: false, sceneID: nil)
            }
            let isBackward = requested < current
            if isBackward {
                if let before = safeBackwardTarget(before: hit) {
                    backwardArmedScene = hit.id
                    attemptedScenes.insert(hit.id)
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

    /// A seek redirected to either side of a scene (including Skip Intro) has the
    /// same landing and failure rules as an automatic skip.
    public mutating func trackSceneSeek(sceneID: Int, target: Double, now: Double) {
        attemptedScenes.insert(sceneID)
        let skip = PendingSkip(sceneID: sceneID, target: target, issuedAt: now)
        pendingSkip = skip
        unfinishedSkip = skip
        resumedFrom = nil
    }

    /// The viewer's own seek is never dropped: with no safe way past the scene it
    /// runs as asked and the scene plays out under blackout.
    private mutating func coveredSeek(to target: Double, inside scene: SceneInterval) -> PlannedAction {
        blackoutScenes.insert(scene.id)
        return .seek(target: target, adjusted: false, sceneID: scene.id)
    }

    /// A same-source recovery may open on an earlier keyframe. Play out
    /// that encounter under cover instead of starting another seek loop.
    public mutating func resumeAfterFailedSkip(at time: Double) {
        if let hit = scenes.first(where: {
            time + config.approachLead >= $0.protectedStart && time < $0.protectedEnd
        }) {
            blackoutScenes.insert(hit.id)
        }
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
        // currentTime can already show the target while the picture is frozen.
        // A timeout, refusal or short landing spends the attempt but keeps the
        // original scene protected until a safe frame arrives.
        if let skip = unfinishedSkip {
            guard !isSeeking, !isRestoring,
                  hasCleared(skip, renderedTime: renderedTime) || hasResumedElsewhere(skip, renderedTime: renderedTime) else {
                return .coverBlackout(sceneID: skip.sceneID)
            }
            finishSkip()
        }
        guard displayTime.isFinite else { return .clear }
        if let rendered = renderedTime, rendered.isFinite, !isSeeking, !isRestoring {
            rearmScenes(afterConfirmedPosition: rendered)
        }

        let checkTime = renderedTime.flatMap { $0.isFinite ? $0 : nil } ?? displayTime
        guard let hit = scenes.first(where: {
            checkTime + config.approachLead >= $0.protectedStart && checkTime < $0.protectedEnd
        }) else {
            // The clock reaches a landing before its picture does. Cover it already,
            // without spending the scene's one skip.
            return scene(at: displayTime).map { .coverBlackout(sceneID: $0.id) } ?? .clear
        }

        // Conditions that require blackout fallback instead of an automatic skip:
        // - scene starts at 0:00 (no pre-roll)
        // - route doesn't allow automatic skip (e.g. software route default)
        // - scene already used its one automatic skip attempt or is marked blackout
        // - target would be clamped into the scene near EOF
        // A seek or restore in flight (or a source not ready to seek) only holds the
        // cover: it must not spend the scene's one skip.
        let startsAtZero = hit.protectedStart <= config.startZeroThreshold
        if startsAtZero || attemptedScenes.contains(hit.id) || blackoutScenes.contains(hit.id) {
            blackoutScenes.insert(hit.id)
            return .coverBlackout(sceneID: hit.id)
        }
        // The route isn't settled either while a source opens, so this comes before `allowSkip`.
        guard canSeek, !isSeeking, !isRestoring else { return .coverBlackout(sceneID: hit.id) }

        guard allowSkip, let target = safeForwardTarget(past: hit, duration: duration) else {
            blackoutScenes.insert(hit.id)
            return .coverBlackout(sceneID: hit.id)
        }

        trackSceneSeek(sceneID: hit.id, target: target, now: now)
        return .coverAndSkip(sceneID: hit.id, target: target)
    }

    /// Records the outcome of a filter-owned seek.
    /// Never tells the caller to fail over on timeout; enters blackout / late-landing watch instead.
    public mutating func handleFilterSeekResult(
        _ result: SeekTracker.Result,
        sceneID: Int,
        renderedTime: Double?
    ) -> Bool {
        guard let skip = unfinishedSkip, skip.sceneID == sceneID else {
            return unfinishedSkip != nil
        }
        if case .landed(let reported) = result,
           hasCleared(skip, renderedTime: reported), hasCleared(skip, renderedTime: renderedTime) {
            finishSkip()
            return false
        }
        // Refused with the session intact: the picture never left where it was.
        if result == .rejected(noSession: false), isSafeDeparture(skip, renderedTime) {
            finishSkip()
            return false
        }
        if result != .stalled {
            pendingSkip = nil
            blackoutScenes.insert(sceneID)
        }
        filterRecoveryActive = true
        return true
    }

    private func hasCleared(_ skip: PendingSkip, renderedTime: Double?) -> Bool {
        guard let time = renderedTime, time.isFinite,
              let scene = scenes.first(where: { $0.id == skip.sceneID }) else { return false }
        guard self.scene(at: time) == nil else { return false }
        // A backwards redirect must reach the earlier side. The frozen departure
        // frame beyond the scene is not evidence that the seek landed.
        return skip.target < scene.protectedStart ? time < scene.protectedStart : time >= scene.protectedEnd
    }

    private func isSafeDeparture(_ skip: PendingSkip, _ renderedTime: Double?) -> Bool {
        guard let time = renderedTime, time.isFinite,
              let scene = scenes.first(where: { $0.id == skip.sceneID }) else { return false }
        guard self.scene(at: time) == nil else { return false }
        return skip.target < scene.protectedStart
            ? time >= scene.protectedEnd
            : time <= scene.protectedStart - config.rearmClearance
    }

    /// A viewer's seek can start minutes away from a scene. If that seek ends without
    /// landing and playback carries on from there, the picture is safe: covering it all the
    /// way to the scene would hide the film. Needs real progress, since a frozen picture is
    /// still a failed skip that may have to reopen the source.
    private mutating func hasResumedElsewhere(_ skip: PendingSkip, renderedTime: Double?) -> Bool {
        guard pendingSkip == nil, let time = renderedTime, isSafeDeparture(skip, time) else {
            resumedFrom = nil
            return false
        }
        guard let from = resumedFrom, time >= from else {
            resumedFrom = time
            return false
        }
        return time - from >= 0.5
    }

    private mutating func finishSkip() {
        pendingSkip = nil
        unfinishedSkip = nil
        resumedFrom = nil
        filterRecoveryActive = false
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
        if let skip = unfinishedSkip {
            guard hasCleared(skip, renderedTime: time) else { return }
            finishSkip()
        }
        rearmScenes(afterConfirmedPosition: time)
    }

    public mutating func resetForNewSource() {
        attemptedScenes.removeAll()
        blackoutScenes.removeAll()
        backwardArmedScene = nil
        finishSkip()
        softwareReopenUsed = false
    }

    private mutating func rearmScenes(afterConfirmedPosition pos: Double) {
        for s in scenes where pos <= s.protectedStart - config.rearmClearance {
            if backwardArmedScene == s.id { backwardArmedScene = nil }
            attemptedScenes.remove(s.id)
            blackoutScenes.remove(s.id)
        }
    }
}
