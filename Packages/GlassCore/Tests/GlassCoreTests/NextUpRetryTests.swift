import XCTest
import GlassCore

final class NextUpRetryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)

    func testNoRetryDuringInitialLookupOrAfterSuccessfulEmptyResult() {
        var retry = NextUpRetry()
        XCTAssertTrue(retry.isRunning)
        XCTAssertTrue(retry.beginRetry(at: now, explicit: true).isEmpty)
        retry.finish(failedIDs: [], at: now)
        XCTAssertFalse(retry.isRunning)
        XCTAssertTrue(retry.beginRetry(at: now, explicit: true).isEmpty)
        XCTAssertTrue(retry.beginRetry(at: now.addingTimeInterval(90), explicit: false).isEmpty)
    }

    func testTabsShareOneClaimAfterBackoffAndOnlyFailuresRemain() {
        var retry = NextUpRetry()
        retry.finish(failedIDs: ["a", "b"], at: now)
        XCTAssertTrue(retry.beginRetry(at: now.addingTimeInterval(44), explicit: false).isEmpty)
        let later = now.addingTimeInterval(45)
        XCTAssertEqual(retry.beginRetry(at: later, explicit: false), ["a", "b"])
        XCTAssertTrue(retry.isRunning)
        XCTAssertTrue(retry.beginRetry(at: later, explicit: true).isEmpty)
        XCTAssertTrue(retry.beginRetry(at: later.addingTimeInterval(90), explicit: false).isEmpty)

        let finish = later.addingTimeInterval(100)
        retry.finish(failedIDs: ["b"], at: finish)
        XCTAssertTrue(retry.beginRetry(at: finish, explicit: false).isEmpty)
        XCTAssertEqual(retry.beginRetry(at: finish.addingTimeInterval(45), explicit: false), ["b"])
        retry.finish(failedIDs: [], at: finish.addingTimeInterval(50))
        XCTAssertTrue(retry.failedIDs.isEmpty)
    }

    func testExplicitRetryBypassesDelayButRespectsCap() {
        var retry = NextUpRetry()
        for _ in 0..<2 {
            retry.finish(failedIDs: ["a"], at: now)
            XCTAssertEqual(retry.beginRetry(at: now, explicit: true), ["a"])
        }
        retry.finish(failedIDs: ["a"], at: now)
        XCTAssertTrue(retry.beginRetry(at: now, explicit: true).isEmpty)
        XCTAssertTrue(retry.beginRetry(at: now.addingTimeInterval(120), explicit: false).isEmpty)
        XCTAssertFalse(retry.isRunning)
        XCTAssertEqual(retry.retryCount, 2)
    }
}
