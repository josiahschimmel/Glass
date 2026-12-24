import XCTest
@testable import GlassCore

final class SeekTrackerTests: XCTestCase {
    func testOnlyMatchingLandingAfterStallCompletes() {
        var seek = SeekTracker()
        XCTAssertNil(seek.receive(id: 4, result: .landed(1)))
        seek.began(id: 5, deferred: false)
        XCTAssertNil(seek.receive(id: 4, result: .superseded))
        XCTAssertEqual(seek.receive(id: 5, result: .stalled), .stalled)
        XCTAssertNil(seek.receive(id: 4, result: .landed(9)))
        XCTAssertEqual(seek.receive(id: 5, result: .landed(11)), .landed(11))
        XCTAssertNil(seek.receive(id: 5, result: .landed(12)))
    }

    func testDeferredReplayAndDiscard() {
        var seek = SeekTracker()
        seek.began(id: 1, deferred: true)
        XCTAssertNil(seek.receive(id: 1, result: .superseded))
        seek.began(id: 2, deferred: false)
        XCTAssertNil(seek.receive(id: 1, result: .landed(45)))
        XCTAssertEqual(seek.receive(id: 2, result: .landed(44)), .landed(44))

        var discarded = SeekTracker()
        discarded.began(id: 3, deferred: true)
        XCTAssertEqual(discarded.receive(id: 3, result: .rejected(noSession: true)), .rejected(noSession: true))
    }

    func testStandaloneRefusalAndSupersessionNeverLand() {
        var refused = SeekTracker()
        XCTAssertEqual(refused.receive(id: 1, result: .rejected(noSession: false)), .rejected(noSession: false))
        var replaced = SeekTracker()
        replaced.began(id: 2, deferred: false)
        XCTAssertEqual(replaced.receive(id: 2, result: .superseded), .superseded)
        XCTAssertNil(replaced.receive(id: 2, result: .landed(20)))
    }
}
