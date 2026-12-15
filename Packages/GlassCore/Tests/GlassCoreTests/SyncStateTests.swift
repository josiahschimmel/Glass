import XCTest
@testable import GlassCore

final class SyncStateTests: XCTestCase {
    private let earlier = Date(timeIntervalSince1970: 1_000)
    private let later = Date(timeIntervalSince1970: 2_000)

    func testAccountSyncPlan() {
        XCTAssertTrue(AccountSyncPlan.scopes(signedIn: false, busy: false).isEmpty)
        XCTAssertTrue(AccountSyncPlan.scopes(signedIn: true, busy: true).isEmpty)

        XCTAssertEqual(
            AccountSyncPlan.scopes(signedIn: true, busy: false),
            [.profiles, .addons, .collections, .homeCatalog, .profileSettings, .providerCredentials, .watchProgress, .watched, .library]
        )
    }

    func testContinueWatchingMerge() {
        XCTAssertTrue(ContinueWatchingMerge.shouldAdopt(incomingUpdatedAt: later, localUpdatedAt: earlier, removedAt: nil))
        XCTAssertFalse(ContinueWatchingMerge.shouldAdopt(incomingUpdatedAt: earlier, localUpdatedAt: later, removedAt: nil))
        XCTAssertFalse(ContinueWatchingMerge.shouldAdopt(incomingUpdatedAt: later, localUpdatedAt: later, removedAt: nil))
        XCTAssertFalse(ContinueWatchingMerge.shouldAdopt(incomingUpdatedAt: earlier, localUpdatedAt: nil, removedAt: later))
        XCTAssertTrue(ContinueWatchingMerge.shouldAdopt(incomingUpdatedAt: later, localUpdatedAt: nil, removedAt: earlier))
        XCTAssertTrue(ContinueWatchingMerge.shouldAdopt(incomingUpdatedAt: later, localUpdatedAt: nil, removedAt: nil))
    }

    private typealias Point = TrackerProgressMerge.Point

    func testTraktProgressFillsAMissingRow() {
        let trakt = Point(position: 900, duration: 2_700, updatedAt: later)
        XCTAssertEqual(TrackerProgressMerge.merge(incoming: trakt, local: nil, removedAt: nil), trakt)
        // A removal here newer than Trakt's row keeps it out.
        XCTAssertNil(TrackerProgressMerge.merge(incoming: trakt, local: nil, removedAt: later.addingTimeInterval(1)))
    }

    func testTraktEchoOfOurOwnScrobbleKeepsTheLocalRow() {
        // 52-minute file paused at 20:00; Trakt lists the episode at 45 minutes
        // and its paused_at is a moment after our save.
        let local = Point(position: 1_200, duration: 3_120, updatedAt: earlier)
        let echo = Point(position: 0.3846 * 2_700, duration: 2_700, updatedAt: earlier.addingTimeInterval(2))
        XCTAssertNil(TrackerProgressMerge.merge(incoming: echo, local: local, removedAt: nil))
        // Rounding on Trakt's side stays an echo.
        let rounded = Point(position: 0.39 * 2_700, duration: 2_700, updatedAt: later)
        XCTAssertNil(TrackerProgressMerge.merge(incoming: rounded, local: local, removedAt: nil))
    }

    func testTraktProgressFromAnotherDeviceMovesTheLocalResumePoint() {
        let local = Point(position: 1_200, duration: 3_120, updatedAt: earlier)
        // Watched on to 60 % elsewhere: Trakt's fraction on the real file's duration.
        let elsewhere = Point(position: 0.6 * 2_700, duration: 2_700, updatedAt: later)
        let merged = TrackerProgressMerge.merge(incoming: elsewhere, local: local, removedAt: nil)
        XCTAssertEqual(merged?.duration, 3_120)
        XCTAssertEqual(merged?.position ?? 0, 0.6 * 3_120, accuracy: 0.001)
        XCTAssertEqual(merged?.updatedAt, later)
    }

    func testOlderTraktProgressNeverReplacesTheLocalRow() {
        let local = Point(position: 1_200, duration: 3_120, updatedAt: later)
        let older = Point(position: 2_000, duration: 2_700, updatedAt: earlier)
        XCTAssertNil(TrackerProgressMerge.merge(incoming: older, local: local, removedAt: nil))
        XCTAssertNil(TrackerProgressMerge.merge(incoming: Point(position: 2_000, duration: 2_700, updatedAt: later),
                                                local: local, removedAt: nil))
    }

    func testTraktProgressReplacesALocalRowWithoutADuration() {
        let local = Point(position: 0, duration: 0, updatedAt: earlier)
        let trakt = Point(position: 900, duration: 2_700, updatedAt: later)
        XCTAssertEqual(TrackerProgressMerge.merge(incoming: trakt, local: local, removedAt: nil), trakt)
    }

    func testTraktRefreshFailureOnlySignsOutOnARefusedToken() {
        XCTAssertEqual(TraktRefreshFailure.classify(status: 400), .signedOut)
        XCTAssertEqual(TraktRefreshFailure.classify(status: 401), .signedOut)
        XCTAssertEqual(TraktRefreshFailure.classify(status: nil), .transient)
        for status in [403, 408, 429, 500, 502, 503, 504, 520] {
            XCTAssertEqual(TraktRefreshFailure.classify(status: status), .transient, "HTTP \(status)")
        }
    }

    func testWatchedAndWatchlistMerges() {
        XCTAssertTrue(WatchedMerge.shouldAdd(alreadyLocal: false, removed: false))
        XCTAssertFalse(WatchedMerge.shouldAdd(alreadyLocal: true, removed: false))
        XCTAssertFalse(WatchedMerge.shouldAdd(alreadyLocal: false, removed: true))

        XCTAssertTrue(WatchlistMerge.shouldAdd(inLibrary: false, removed: false))
        XCTAssertFalse(WatchlistMerge.shouldAdd(inLibrary: true, removed: false))
        XCTAssertFalse(WatchlistMerge.shouldAdd(inLibrary: false, removed: true))
    }

    func testTraktJobsRespectFlagsAndStayOffWhenSignedOut() {
        let flags = TrackerFlagsSnapshot(history: true, continueWatching: true, watchlist: true, ratings: true, scrobble: true)
        XCTAssertTrue(TrackerSyncPlan.jobs(signedIn: false, needsReconnect: false, busy: false, flags: flags).isEmpty)
        XCTAssertTrue(TrackerSyncPlan.jobs(signedIn: true, needsReconnect: true, busy: false, flags: flags).isEmpty)
        XCTAssertTrue(TrackerSyncPlan.jobs(signedIn: true, needsReconnect: false, busy: true, flags: flags).isEmpty)

        XCTAssertEqual(
            TrackerSyncPlan.jobs(signedIn: true, needsReconnect: false, busy: false, flags: flags),
            [.history, .continueWatching, .watchlist, .ratings, .dropped]
        )

        let watchlistOff = TrackerFlagsSnapshot(history: true, continueWatching: false, watchlist: false, ratings: false, scrobble: true)
        XCTAssertEqual(
            TrackerSyncPlan.jobs(signedIn: true, needsReconnect: false, busy: false, flags: watchlistOff),
            [.history, .dropped]
        )
    }

    func testScrobblePolicy() {
        XCTAssertTrue(ScrobblePolicy.allows(signedIn: true, enabled: true, isLive: false, isRecording: false, duration: 3600))
        XCTAssertFalse(ScrobblePolicy.allows(signedIn: false, enabled: true, isLive: false, isRecording: false, duration: 3600))
        XCTAssertFalse(ScrobblePolicy.allows(signedIn: true, enabled: false, isLive: false, isRecording: false, duration: 3600))
        XCTAssertFalse(ScrobblePolicy.allows(signedIn: true, enabled: true, isLive: true, isRecording: false, duration: 3600))
        XCTAssertFalse(ScrobblePolicy.allows(signedIn: true, enabled: true, isLive: false, isRecording: true, duration: 3600))
        XCTAssertFalse(ScrobblePolicy.allows(signedIn: true, enabled: true, isLive: false, isRecording: false, duration: 0))

        XCTAssertEqual(ScrobblePolicy.clampedPercent(0.5), 50)
        XCTAssertEqual(ScrobblePolicy.clampedPercent(1.4), 100)
        XCTAssertEqual(ScrobblePolicy.clampedPercent(-0.2), 0)
        XCTAssertEqual(ScrobblePolicy.clampedPercent(.nan), 0)
    }
}
