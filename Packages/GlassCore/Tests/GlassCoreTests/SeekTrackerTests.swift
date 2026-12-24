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

    func testBufferingAndActiveRecoveryRestartOnlyIdleLimit() {
        var seek = stalledSeek()
        XCTAssertNil(seek.tick(0))
        XCTAssertNil(seek.tick(30, buffering: true))
        XCTAssertNil(seek.tick(59, working: true))
        XCTAssertEqual(seek.tick(60), .timedOut)
    }

    func testContinuousBufferingTimesOutAtCap() {
        var seek = stalledSeek()
        for second in 0..<60 {
            XCTAssertNil(seek.tick(Double(second), buffering: true))
        }
        XCTAssertEqual(seek.tick(60, buffering: true), .timedOut)
        XCTAssertNil(seek.tick(61, buffering: true))
    }

    func testContinuousRecoveryIncludingReconnectTimesOutAtCap() {
        var seek = stalledSeek()
        // The first sample can have any system uptime.
        XCTAssertNil(seek.tick(100, working: true))
        XCTAssertNil(seek.tick(130, working: true))
        XCTAssertNil(seek.tick(159.99, working: true))
        XCTAssertEqual(seek.tick(160, working: true), .timedOut)
    }

    func testSlowSourceResumesBeforeCapAndLandsAfterIt() {
        var seek = stalledSeek()
        XCTAssertNil(seek.tick(0, buffering: true))
        XCTAssertNil(seek.tick(58, buffering: true))
        XCTAssertNil(seek.tick(59, clock: 501))
        XCTAssertNil(seek.tick(60, clock: 502))
        XCTAssertEqual(seek.tick(61, clock: 503), .landed(503))
    }

    func testMovementRestartsBothDeadlines() {
        var seek = stalledSeek()
        XCTAssertNil(seek.tick(0))
        XCTAssertNil(seek.tick(29, clock: 501))
        XCTAssertNil(seek.tick(58, clock: 501))
        XCTAssertNil(seek.tick(60, clock: 501, buffering: true))
        XCTAssertNil(seek.tick(88.99, clock: 501, working: true))
        XCTAssertEqual(seek.tick(89, clock: 501, working: true), .timedOut)
    }

    func testPauseAndOfflineRestartCapDuringBuffering() {
        var seek = stalledSeek()
        XCTAssertNil(seek.tick(0, buffering: true))
        XCTAssertNil(seek.tick(59, paused: true))
        XCTAssertNil(seek.tick(100, buffering: true))
        XCTAssertNil(seek.tick(159, online: false))
        XCTAssertNil(seek.tick(200, buffering: true))
        XCTAssertNil(seek.tick(259.99, buffering: true))
        XCTAssertEqual(seek.tick(260, buffering: true), .timedOut)
    }

    func testRepeatedStallForSameTicketDoesNotExtendCap() {
        var seek = stalledSeek()
        XCTAssertNil(seek.tick(0, buffering: true))
        XCTAssertNil(seek.tick(50, working: true))
        XCTAssertEqual(seek.receive(id: 7, result: .stalled), .stalled)
        XCTAssertEqual(seek.tick(60, working: true), .timedOut)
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
