import XCTest
import GlassCore

final class SkipRunTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testSinglePressSeeksAtOnce() {
        var run = SkipRun()
        XCTAssertEqual(run.press(seconds: 10, at: t0), .seekNow(10))
    }

    func testTriplePressIsOneNowAndOneFollowUp() {
        var run = SkipRun()
        XCTAssertEqual(run.press(seconds: 10, at: t0), .seekNow(10))
        XCTAssertEqual(run.press(seconds: 10, at: t0.addingTimeInterval(0.3)), .accumulate(10))
        XCTAssertEqual(run.press(seconds: 10, at: t0.addingTimeInterval(0.9)), .accumulate(10), "0.6 s after the previous press")
        XCTAssertEqual(run.count, 3)
    }

    func testAGapLongerThanTheWindowStartsANewRun() {
        var run = SkipRun()
        _ = run.press(seconds: 10, at: t0)
        XCTAssertEqual(run.press(seconds: 10, at: t0.addingTimeInterval(0.7)), .seekNow(10))
        XCTAssertEqual(run.count, 1)
    }

    func testDirectionChangeStartsANewRun() {
        var run = SkipRun()
        _ = run.press(seconds: 10, at: t0)
        XCTAssertEqual(run.press(seconds: -10, at: t0.addingTimeInterval(0.2)), .seekNow(-10))
        XCTAssertEqual(run.press(seconds: -10, at: t0.addingTimeInterval(0.4)), .accumulate(-10))
    }

    func testResetAndClockGoingBackwards() {
        var run = SkipRun()
        _ = run.press(seconds: 10, at: t0)
        run.reset()
        XCTAssertEqual(run.press(seconds: 10, at: t0.addingTimeInterval(0.1)), .seekNow(10))
        XCTAssertEqual(run.press(seconds: 10, at: t0), .seekNow(10), "an earlier timestamp never continues a run")
    }
}
