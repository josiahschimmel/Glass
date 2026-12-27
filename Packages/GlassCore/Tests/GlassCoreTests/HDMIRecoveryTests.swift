import XCTest
import GlassCore

final class HDMIRecoveryTests: XCTestCase {
    private func hdmi(_ channels: Int) -> HDMIRecovery.Route {
        .init(isHDMI: true, hasOutput: true, maxChannels: channels)
    }
    private let none = HDMIRecovery.Route(isHDMI: false, hasOutput: false, maxChannels: 2)
    private let airPods = HDMIRecovery.Route(isHDMI: false, hasOutput: true, maxChannels: 2)

    /// A recovery that has seen 32 channels and then the drop.
    private func afterDrop() -> HDMIRecovery {
        var recovery = HDMIRecovery()
        XCTAssertFalse(recovery.dropped(hdmi(32)))
        XCTAssertTrue(recovery.dropped(none))
        recovery.restartWait()
        return recovery
    }

    /// Check until it opens, or for 60 s.
    private func run(_ recovery: inout HDMIRecovery,
                     _ route: (Double) -> HDMIRecovery.Route?) -> HDMIRecovery.Step {
        while recovery.waited < 60 {
            let step = recovery.check(route(recovery.waited + HDMIRecovery.checkEvery))
            if step != .wait { return step }
        }
        return .wait
    }

    func testTheCapturedRecoveryIsWaitedOut() {
        // December 26, idle: gone at 0, 8 channels at 2.537 s, 32 at 8.371 s.
        var recovery = afterDrop()
        let step = run(&recovery) { $0 < 2.537 ? none : $0 < 8.371 ? hdmi(8) : hdmi(32) }
        XCTAssertEqual(step, .open(recovered: true))
        XCTAssertEqual(recovery.waited, 8.5)
    }

    func testHDMIThatNeverReturnsOpensAfterEightSeconds() {
        var recovery = afterDrop()
        XCTAssertEqual(run(&recovery) { _ in none }, .open(recovered: false))
        XCTAssertEqual(recovery.waited, 8)
    }

    func testChannelsThatNeverReturnOpenEightSecondsAfterHDMI() {
        var recovery = afterDrop()
        XCTAssertEqual(run(&recovery) { $0 < 2 ? none : hdmi(8) }, .open(recovered: false))
        XCTAssertEqual(recovery.waited, 10)
    }

    func testHDMIThatKeepsDroppingIsStillBounded() {
        var recovery = afterDrop()
        let step = run(&recovery) { Int($0 * 4) % 2 == 0 ? none : hdmi(8) }
        XCTAssertEqual(step, .open(recovered: false))
        XCTAssertLessThanOrEqual(recovery.waited, 16)
    }

    func testComingBackFromHomeStartsOverWithAFreshReading() {
        var recovery = afterDrop()
        for _ in 0..<30 { XCTAssertEqual(recovery.check(none), .wait) }
        recovery.restartWait()
        XCTAssertEqual(recovery.check(nil), .wait, "nothing read since coming back")
        let step = run(&recovery) { $0 < 6 ? hdmi(8) : hdmi(32) }
        XCTAssertEqual(step, .open(recovered: true))
        XCTAssertEqual(recovery.waited, 6)
    }

    func testOnlyOnceForEachOpen() {
        var recovery = afterDrop()
        XCTAssertFalse(recovery.dropped(none))
        XCTAssertFalse(recovery.dropped(hdmi(32)))
        XCTAssertFalse(recovery.dropped(none, hdmiWentAway: true))
    }

    func testARouteWithoutAtmosIsLeftAlone() {
        var recovery = HDMIRecovery()
        XCTAssertFalse(recovery.dropped(hdmi(8)))
        XCTAssertFalse(recovery.dropped(none, hdmiWentAway: true))
        var unread = HDMIRecovery()
        XCTAssertFalse(unread.dropped(none, hdmiWentAway: true), "nothing known from before")
    }

    func testAnAnnouncedLossCountsWhenTheReadingComesAfterTheReconnect() {
        var recovery = HDMIRecovery()
        _ = recovery.dropped(hdmi(32))
        XCTAssertFalse(recovery.dropped(hdmi(8)), "fewer channels, but no loss announced")
        XCTAssertFalse(recovery.dropped(hdmi(32), hdmiWentAway: true), "all of it is back already")
        XCTAssertTrue(recovery.dropped(hdmi(8), hdmiWentAway: true))
    }

    func testAChangeOfOutputIsNotADrop() {
        var recovery = HDMIRecovery()
        _ = recovery.dropped(hdmi(32))
        XCTAssertFalse(recovery.dropped(airPods, hdmiWentAway: true))
        XCTAssertTrue(recovery.dropped(none))
        recovery.restartWait()
        XCTAssertEqual(recovery.check(airPods), .open(recovered: true), "no point waiting for HDMI any more")
    }
}
