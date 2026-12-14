import XCTest
import GlassCore

final class SyncCadenceTests: XCTestCase {
    func testLaunchDelayAndForegroundFloor() {
        var policy = SyncCadence()
        XCTAssertEqual(SyncCadence.startDelay(constrained: false), .milliseconds(1500))
        XCTAssertEqual(SyncCadence.startDelay(constrained: true), .seconds(3))
        XCTAssertEqual(policy.action(for: .foreground, at: 0, presented: false, parked: false), .delayedFull)
        XCTAssertEqual(policy.action(for: .foreground, at: 14.99, presented: false, parked: false), .none)
        XCTAssertEqual(policy.action(for: .foreground, at: 15, presented: false, parked: false), .delayedFull)
    }

    func testTimerUsesMostRecentPullAndNeverPlansTrackers() {
        var policy = SyncCadence()
        policy.beganPull(at: 1.5)
        XCTAssertEqual(policy.action(for: .periodic, at: 600, presented: false, parked: false), .none)
        XCTAssertEqual(policy.action(for: .periodic, at: 601.5, presented: false, parked: false), .account)
        policy.beganPull(at: 610)
        XCTAssertEqual(policy.action(for: .periodic, at: 1201.5, presented: false, parked: false), .none)
        XCTAssertEqual(policy.action(for: .periodic, at: 1210, presented: false, parked: false), .account)
    }

    func testOneFullSyncWhenPlayerFinallyCloses() {
        for restore in [false, true] {
            var policy = SyncCadence()
            for (presented, parked) in [(true, false), (true, true), (false, true), (restore, true)] {
                for event in [SyncCadence.Event.playbackChanged, .foreground, .periodic, .manual] {
                    XCTAssertEqual(policy.action(for: event, at: 610, presented: presented, parked: parked), .none)
                }
            }
            if restore {
                XCTAssertEqual(policy.action(for: .playbackChanged, at: 620, presented: true, parked: false), .none)
            }
            policy.beganPull(at: 621)
            XCTAssertEqual(policy.action(for: .playbackChanged, at: 622, presented: false, parked: false), .full)
            XCTAssertEqual(policy.action(for: .playbackChanged, at: 623, presented: false, parked: false), .none)
        }
    }
}
