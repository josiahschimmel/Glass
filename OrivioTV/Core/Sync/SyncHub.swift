import Combine
import Foundation
import GlassCore

/// Pull account changes every 10 minutes while idle. Never start a pull while
/// the player is presented or parked. Activation and the final player close
/// each schedule one full account and Trakt sync after a short delay.
@MainActor
final class SyncHub: ObservableObject {
    static let shared = SyncHub()

    @Published private(set) var isSyncing = false
    @Published var lastError: String?
    @Published var lastSync: Date?
    @Published private(set) var isSignedIn = false
    @Published private(set) var accountEmail: String?

    private let account = OrivioAccount.shared
    private var cadence = SyncCadence()
    private var scheduled: Task<Void, Never>?
    private var pendingFull = false
    private var started = false
    private var player: PlayerPresenter { .shared }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        isSignedIn = account.isSignedIn
        accountEmail = account.email
        // Equality-guarded: every successful sync AND every debounced push
        // reports `nil`, and @Published fires on each write — re-rendering
        // every screen showing sync status for no change.
        OrivioSync.shared.onError = { [weak self] e in
            guard let self, self.lastError != e else { return }
            self.lastError = e
        }
        account.onSignedIn = { [weak self] uid, interactive in
            guard let self else { return }
            self.isSignedIn = true
            self.accountEmail = self.account.email
            if interactive {
                OrivioSync.shared.accountChanged(to: uid)
                Task { await self.syncNow() }
            }
        }
        account.onSignedOut = { [weak self] in
            self?.isSignedIn = false
            self?.accountEmail = nil
            OrivioSync.shared.signedOut()
        }
        if let uid = account.userID { OrivioSync.shared.accountChanged(to: uid) }
        player.onPlaybackChanged = { [weak self] in self?.playbackChanged() }
        appBecameActive()
    }

    private func decision(_ event: SyncCadence.Event) -> SyncCadence.Action {
        cadence.action(for: event, at: now, presented: player.isPresenting, parked: player.parkedModel != nil)
    }

    func appBecameActive() {
        guard decision(.foreground) == .delayedFull else { return }
        schedule(after: SyncCadence.startDelay(constrained: PerformanceProfile.isConstrained), full: true)
    }

    private func playbackChanged() {
        let action = decision(.playbackChanged)
        if player.hasPlayback {
            scheduled?.cancel()
            pendingFull = false
        } else if action == .full {
            // Give HDMI mode switching and the Home redraw time to finish.
            schedule(after: SyncCadence.playbackEndDelay, full: true)
        }
    }

    private func schedule(after delay: Duration, full: Bool) {
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, !self.player.hasPlayback else { return }
            self.scheduled = nil
            if full {
                await self.pull(trackers: true)
            } else if self.decision(.periodic) == .account {
                await self.pull(trackers: false)
            } else {
                self.scheduleIdle()
            }
        }
    }

    private func scheduleIdle() {
        guard !player.hasPlayback, scheduled == nil else { return }
        schedule(after: .seconds(SyncCadence.interval), full: false)
    }

    /// Explicit account sync (Settings or interactive sign-in).
    func syncNow() async {
        guard decision(.manual) == .account else { return }
        await pull(trackers: false)
    }

    private func pull(trackers: Bool) async {
        guard !player.hasPlayback else { return }
        guard !isSyncing else {
            // A short playback session can end while an older pull is suspended.
            if trackers { pendingFull = true }
            return
        }
        isSyncing = true
        var includeTrackers = trackers
        repeat {
            pendingFull = false
            cadence.beganPull(at: now)
            if account.isSignedIn {
                await OrivioSync.shared.syncNow()
                if lastError == nil { lastSync = Date() }
            }
            if includeTrackers, !pendingFull, !player.hasPlayback { await TraktSync.sync() }
            includeTrackers = true
        } while pendingFull && !player.hasPlayback
        isSyncing = false
        scheduleIdle()
    }

    func signOut() { account.signOut() }
}
