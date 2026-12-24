import XCTest
@testable import GlassCore

final class SeekTrackerTests: XCTestCase {
    private func stalledSeek() -> SeekTracker {
        var seek = SeekTracker()
        seek.began(id: 7, deferred: false)
        XCTAssertEqual(seek.receive(id: 7, result: .stalled), .stalled)
        return seek
    }

    func testResumedElsewhereNeedsSteadyPlaybackAfterClockJump() {
        var seek = stalledSeek()
        XCTAssertNil(seek.tick(0, clock: 500))
        for i in 1...8 {
            let time = Double(i) / 4
            XCTAssertNil(seek.tick(time, clock: 20 + time))
        }
        XCTAssertEqual(seek.tick(2.25, clock: 22.25), .landed(22.25))
        XCTAssertNil(seek.receive(id: 7, result: .landed(500)))
        XCTAssertNil(seek.tick(80))
    }

    func testStoppedClockTimesOutOnce() {
        var seek = stalledSeek()
        XCTAssertNil(seek.tick(0))
        XCTAssertNil(seek.tick(29.99))
        XCTAssertEqual(seek.tick(30), .timedOut)
        XCTAssertNil(seek.tick(61))
    }

    func testBufferingAndActiveRecoveryRestartLimit() {
        var seek = stalledSeek()
        XCTAssertNil(seek.tick(0))
        XCTAssertNil(seek.tick(30, buffering: true))
        XCTAssertNil(seek.tick(60, working: true))
        XCTAssertNil(seek.tick(89))
        XCTAssertEqual(seek.tick(90), .timedOut)
    }

    func testLateLandingAndReplacementCancelFallback() {
        for result in [SeekTracker.Result.landed(499), .superseded] {
            var seek = stalledSeek()
            XCTAssertNil(seek.tick(0))
            XCTAssertEqual(seek.receive(id: 7, result: result), result)
            XCTAssertNil(seek.tick(31))
        }
    }

    func testPauseAndOfflineTimeDoNotCount() {
        var seek = stalledSeek()
        XCTAssertNil(seek.tick(0))
        XCTAssertNil(seek.tick(31, paused: true))
        XCTAssertNil(seek.tick(100))
        XCTAssertNil(seek.tick(135, online: false))
        XCTAssertNil(seek.tick(200))
        XCTAssertNil(seek.tick(229))
        XCTAssertEqual(seek.tick(230), .timedOut)
    }

    func testMovingClockWithoutPlayDoesNotLand() {
        var seek = stalledSeek()
        for i in 0...5 {
            XCTAssertNil(seek.tick(Double(i), clock: Double(i), playing: false))
        }
    }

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

private extension SeekTracker {
    mutating func tick(_ now: Double, clock: Double = 500, playing: Bool = true,
                       paused: Bool = false, online: Bool = true,
                       buffering: Bool = false, working: Bool = false) -> SeekTracker.Result? {
        checkStall(at: now, clock: clock, playing: playing, paused: paused,
                   online: online, buffering: buffering, working: working)
    }
}
