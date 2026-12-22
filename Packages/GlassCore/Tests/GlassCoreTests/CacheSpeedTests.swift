import XCTest
import GlassCore

final class CacheSpeedTests: XCTestCase {
    private let mb: Int64 = 1_048_576
    /// 10 MB of film a second.
    private let rate: Double = 10 * 1_048_576

    // MARK: Film behind the viewer

    func testOneConnectionTurnsBackOnceThereIsRoadAhead() {
        func may(lead: Int64, allowed: Int = 2, behind: Int = 0) -> Bool {
            RewindFill.mayStartEarly(lead: lead, bytesPerSecond: rate,
                                     connectionsAllowed: allowed, connectionsBehind: behind)
        }
        XCTAssertFalse(may(lead: 299 * mb), "under 30 s ahead")
        XCTAssertTrue(may(lead: 300 * mb))
        XCTAssertFalse(may(lead: 300 * mb, allowed: 1), "never the only connection")
        XCTAssertFalse(may(lead: 300 * mb, allowed: 8, behind: 1), "never a second one")
    }

    func testNothingIsFetchedEarlyBeforeTheRuntimeIsKnown() {
        XCTAssertFalse(RewindFill.mayStartEarly(lead: 5_000 * mb, bytesPerSecond: 0,
                                                connectionsAllowed: 4, connectionsBehind: 0))
    }

    func testTheNearestFilmComesFirst() {
        let anchor = 10_000 * mb
        XCTAssertEqual(RewindFill.starts(anchor: anchor, bytesPerSecond: rate, margin: 2_400 * mb, full: false),
                       [anchor - 300 * mb, anchor - 1_200 * mb])
        XCTAssertEqual(RewindFill.starts(anchor: anchor, bytesPerSecond: rate, margin: 2_400 * mb, full: true),
                       [anchor - 300 * mb, anchor - 1_200 * mb, anchor - 2_400 * mb])
    }

    func testItStaysInsideTheMarginAndTheFile() {
        let anchor = 10_000 * mb
        XCTAssertEqual(RewindFill.starts(anchor: anchor, bytesPerSecond: rate, margin: 256 * mb, full: false),
                       [anchor - 256 * mb, anchor - 256 * mb])
        XCTAssertEqual(RewindFill.starts(anchor: 100 * mb, bytesPerSecond: rate, margin: 2_400 * mb, full: false), [0, 0])
        XCTAssertEqual(RewindFill.starts(anchor: 0, bytesPerSecond: rate, margin: 2_400 * mb, full: true), [])
    }

    func testAnUnknownRuntimeKeepsTheWholeMargin() {
        let anchor = 10_000 * mb
        XCTAssertEqual(RewindFill.starts(anchor: anchor, bytesPerSecond: 0, margin: 256 * mb, full: true),
                       [anchor - 256 * mb])
    }

    // MARK: Starting a film

    func testTheServerNamesTheSessionWhenItIsInTime() {
        let handoff = CacheStartHandoff()
        XCTAssertFalse(handoff.begin())
        XCTAssertFalse(handoff.leave(), "too late to leave: wait for the answer")
    }

    func testThePlayersNameStandsOnceItHasLeft() {
        let handoff = CacheStartHandoff()
        XCTAssertTrue(handoff.leave())
        XCTAssertTrue(handoff.begin())
    }

    func testBothSidesAlwaysAgree() {
        for _ in 0..<500 {
            let handoff = CacheStartHandoff()
            let answers = Answers()
            DispatchQueue.concurrentPerform(iterations: 2) { side in
                if side == 0 { answers.server(handoff.begin()) } else { answers.player(handoff.leave()) }
            }
            XCTAssertEqual(answers.serverSawLeft, answers.playerLeft)
        }
    }
}

private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Bool?
    private var seen: Bool?

    func server(_ value: Bool) { lock.lock(); seen = value; lock.unlock() }
    func player(_ value: Bool) { lock.lock(); left = value; lock.unlock() }

    var serverSawLeft: Bool? { lock.lock(); defer { lock.unlock() }; return seen }
    var playerLeft: Bool? { lock.lock(); defer { lock.unlock() }; return left }
}
