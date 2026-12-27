import XCTest
import GlassCore

final class CacheStallTests: XCTestCase {
    // MARK: Watching the queue

    func testAHealthyQueueIsProbedAndSaysNothing() {
        var probe = QueueStallProbe()
        XCTAssertEqual(probe.tick(at: 0), .send)
        XCTAssertNil(probe.answered(at: 0.01))
        XCTAssertEqual(probe.tick(at: 1), .send)
    }

    func testAStuckQueueIsReportedWhileItIsStuck() {
        var probe = QueueStallProbe()
        XCTAssertEqual(probe.tick(at: 0), .send)
        XCTAssertEqual(probe.tick(at: 1), .report(1))
        XCTAssertEqual(probe.tick(at: 2), .wait, "one probe out, never a second")
        XCTAssertEqual(probe.tick(at: 5), .report(5))
        XCTAssertEqual(probe.tick(at: 9), .wait)
        XCTAssertEqual(probe.tick(at: 13), .wait)
        XCTAssertEqual(probe.tick(at: 15), .report(15))
        XCTAssertEqual(probe.answered(at: 16), 16)
        XCTAssertEqual(probe.tick(at: 17), .send)
    }

    func testASlowAnswerIsReported() {
        var probe = QueueStallProbe()
        _ = probe.tick(at: 0)
        XCTAssertEqual(probe.answered(at: 0.5), 0.5)
        XCTAssertNil(probe.answered(at: 9), "nothing was out")
    }

    func testSuspensionIsNotAStall() {
        var probe = QueueStallProbe()
        _ = probe.tick(at: 0)
        XCTAssertEqual(probe.tick(at: 3_600), .wait)
        XCTAssertNil(probe.answered(at: 3_600.1))
    }
}
