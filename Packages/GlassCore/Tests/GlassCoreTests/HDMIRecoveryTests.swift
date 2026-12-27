import XCTest
import GlassCore

final class HDMIRecoveryTests: XCTestCase {
    private func hdmi(_ channels: Int) -> HDMIRecovery.Route {
        .init(isHDMI: true, hasOutput: true, maxChannels: channels)
    }
    private let none = HDMIRecovery.Route(isHDMI: false, hasOutput: false, maxChannels: 2)
    private let airPods = HDMIRecovery.Route(isHDMI: false, hasOutput: true, maxChannels: 2)

    func testTheCapturedDropStopsTheLoadAndWaitsForAll32Channels() {
        var recovery = HDMIRecovery()
        XCTAssertFalse(recovery.dropped(hdmi(32)))
        XCTAssertTrue(recovery.dropped(none))
        XCTAssertFalse(recovery.isBack(none))
        XCTAssertFalse(recovery.isBack(hdmi(8)), "HDMI is back, Atmos isn't")
        XCTAssertTrue(recovery.isBack(hdmi(32)))
    }

    func testOnlyOnceForEachOpen() {
        var recovery = HDMIRecovery()
        _ = recovery.dropped(hdmi(32))
        XCTAssertTrue(recovery.dropped(none))
        XCTAssertFalse(recovery.dropped(none))
        XCTAssertFalse(recovery.dropped(hdmi(32)))
        XCTAssertFalse(recovery.dropped(none))
    }

    func testARouteWithoutAtmosIsLeftAlone() {
        var recovery = HDMIRecovery()
        XCTAssertFalse(recovery.dropped(hdmi(8)))
        XCTAssertFalse(recovery.dropped(none))
        var unread = HDMIRecovery()
        XCTAssertFalse(unread.dropped(none), "nothing known from before")
    }

    func testAChangeOfOutputIsNotADrop() {
        var recovery = HDMIRecovery()
        _ = recovery.dropped(hdmi(32))
        XCTAssertFalse(recovery.dropped(airPods))
        XCTAssertFalse(recovery.dropped(hdmi(8)), "a smaller route with no drop")
        XCTAssertTrue(recovery.dropped(none))
        XCTAssertTrue(recovery.isBack(airPods), "no point waiting for HDMI any more")
    }
}
