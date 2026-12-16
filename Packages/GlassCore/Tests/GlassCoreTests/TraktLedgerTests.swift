import XCTest
@testable import GlassCore

final class TraktHistoryLedgerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testSpecialTraktNeverListsBackIsSentOnce() {
        let special = TraktHistoryLedger.Mark(id: "tt1:0:1", watchedAt: t0)
        var sent: [String: Date] = [:]
        let first = TraktHistoryLedger.toSend(local: [special], remoteIDs: [], sent: sent)
        XCTAssertEqual(first, [special])
        sent = TraktHistoryLedger.updated(sent: sent, posted: first, local: [special])
        // Five minutes later Trakt still doesn't list it.
        XCTAssertTrue(TraktHistoryLedger.toSend(local: [special], remoteIDs: [], sent: sent).isEmpty)
    }

    func testRewatchIsSentAgain() {
        let mark = TraktHistoryLedger.Mark(id: "tt2", watchedAt: t0)
        let sent = TraktHistoryLedger.updated(sent: [:], posted: [mark], local: [mark])
        let again = TraktHistoryLedger.Mark(id: "tt2", watchedAt: t0.addingTimeInterval(86_400))
        XCTAssertEqual(TraktHistoryLedger.toSend(local: [again], remoteIDs: [], sent: sent), [again])
    }

    func testMarksTraktHasAreNeverSent() {
        let mark = TraktHistoryLedger.Mark(id: "tt3", watchedAt: t0)
        XCTAssertTrue(TraktHistoryLedger.toSend(local: [mark], remoteIDs: ["tt3"], sent: [:]).isEmpty)
    }

    func testLedgerForgetsMarksNoLongerHere() {
        let mark = TraktHistoryLedger.Mark(id: "tt4", watchedAt: t0)
        let sent = TraktHistoryLedger.updated(sent: ["tt4": t0, "gone": t0], posted: [], local: [mark])
        XCTAssertEqual(sent, ["tt4": t0])
    }
}

final class TraktWatchlistMergeTests: XCTestCase {
    func testRemovalOnTraktRemovesHereInsteadOfRePosting() {
        let plan = TraktWatchlistMerge.plan(local: ["tt1", "tt2"], remote: ["tt2"], known: ["tt1", "tt2"])
        XCTAssertEqual(plan.removeHere, ["tt1"])
        XCTAssertTrue(plan.push.isEmpty)
    }

    func testAdditionHereIsPushed() {
        let plan = TraktWatchlistMerge.plan(local: ["tt1", "tt9", "tmdb:5"], remote: ["tt1"], known: ["tt1"])
        XCTAssertEqual(plan.push, ["tt9"], "only IMDb ids can be posted")
        XCTAssertTrue(plan.removeHere.isEmpty)
    }

    func testFirstPassRemovesNothing() {
        let plan = TraktWatchlistMerge.plan(local: ["tt1"], remote: [], known: nil)
        XCTAssertEqual(plan.push, ["tt1"])
        XCTAssertTrue(plan.removeHere.isEmpty)
    }

    func testKnownAfterPass() {
        let known = TraktWatchlistMerge.known(remote: ["tt1", "tt2"], pushed: ["tt9"], removedThere: ["tt2"])
        XCTAssertEqual(known, ["tt1", "tt9"])
        // Re-adding tt2 here later is an addition, not a removal on Trakt.
        let plan = TraktWatchlistMerge.plan(local: ["tt2"], remote: ["tt1", "tt9"], known: known)
        XCTAssertEqual(plan.push, ["tt2"])
    }
}

final class TraktRatingsMergeTests: XCTestCase {
    func testEditOnTraktWins() {
        let r = TraktRatingsMerge.reconcile(local: ["tt1": 6], remote: ["tt1": 9], agreed: ["tt1": 6])
        XCTAssertEqual(r.merged, ["tt1": 9])
        XCTAssertTrue(r.push.isEmpty)
    }

    func testRemovalOnTraktWins() {
        let r = TraktRatingsMerge.reconcile(local: ["tt1": 6], remote: [:], agreed: ["tt1": 6])
        XCTAssertTrue(r.merged.isEmpty)
        XCTAssertTrue(r.push.isEmpty)
    }

    func testEditHereIsPushed() {
        let r = TraktRatingsMerge.reconcile(local: ["tt1": 8], remote: ["tt1": 6], agreed: ["tt1": 6])
        XCTAssertEqual(r.merged, ["tt1": 8])
        XCTAssertEqual(r.push, ["tt1": 8])
    }

    func testNewRatingHereIsPushedAndTraktsFillIn() {
        let r = TraktRatingsMerge.reconcile(local: ["tt1": 7], remote: ["tt2": 5], agreed: [:])
        XCTAssertEqual(r.merged, ["tt1": 7, "tt2": 5])
        XCTAssertEqual(r.push, ["tt1": 7])
    }

    func testFirstPassKeepsOldLocalWins() {
        let r = TraktRatingsMerge.reconcile(local: ["tt1": 8], remote: ["tt1": 6], agreed: nil)
        XCTAssertEqual(r.merged, ["tt1": 8])
        XCTAssertEqual(r.push, ["tt1": 8])
    }

    func testRatingTraktCantHoldIsNeverTakenForARemoval() {
        let first = TraktRatingsMerge.reconcile(local: ["tmdb:5": 7], remote: [:], agreed: nil)
        XCTAssertEqual(first.merged, ["tmdb:5": 7])
        XCTAssertTrue(first.push.isEmpty)
        let agreed = first.agreed(remote: [:])
        XCTAssertTrue(agreed.isEmpty)
        let second = TraktRatingsMerge.reconcile(local: ["tmdb:5": 7], remote: [:], agreed: agreed)
        XCTAssertEqual(second.merged, ["tmdb:5": 7])
    }

    func testAgreedAfterPass() {
        let r = TraktRatingsMerge.reconcile(local: ["tt1": 8, "tt3": 4], remote: ["tt1": 6, "tt2": 5], agreed: ["tt1": 6])
        XCTAssertEqual(r.agreed(remote: ["tt1": 6, "tt2": 5]), ["tt1": 8, "tt2": 5, "tt3": 4])
    }
}
