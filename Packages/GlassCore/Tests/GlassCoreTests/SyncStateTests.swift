import XCTest
@testable import GlassCore

final class SyncStateTests: XCTestCase {
    private let earlier = Date(timeIntervalSince1970: 1_000)
    private let later = Date(timeIntervalSince1970: 2_000)

    func testAccountSyncPlan() {
        XCTAssertTrue(AccountSyncPlan.scopes(signedIn: false, busy: false, light: false).isEmpty)
        XCTAssertTrue(AccountSyncPlan.scopes(signedIn: true, busy: true, light: false).isEmpty)

        XCTAssertEqual(
            AccountSyncPlan.scopes(signedIn: true, busy: false, light: true),
            [.watchProgress, .watched, .library]
        )
        XCTAssertEqual(
            AccountSyncPlan.scopes(signedIn: true, busy: false, light: false),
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
