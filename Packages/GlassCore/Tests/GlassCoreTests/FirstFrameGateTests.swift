import XCTest
import GlassCore

final class FirstFrameGateTests: XCTestCase {
    func testPresentingAnnouncesOnce() {
        var gate = FirstFrameGate()
        XCTAssertTrue(gate.shouldAnnounce(presenting: true, isPlaying: false, currentTime: 0))
        XCTAssertFalse(gate.shouldAnnounce(presenting: true, isPlaying: true, currentTime: 5))
        XCTAssertTrue(gate.announced)
    }

    func testPlayingAloneIsNotAFrame() {
        var gate = FirstFrameGate()
        XCTAssertFalse(gate.shouldAnnounce(presenting: false, isPlaying: true, currentTime: 0))
        XCTAssertFalse(gate.shouldAnnounce(presenting: false, isPlaying: true, currentTime: 0.49))
        XCTAssertFalse(gate.announced)
    }

    func testFallbackWhenTheClockMovesHalfASecond() {
        var gate = FirstFrameGate()
        XCTAssertTrue(gate.shouldAnnounce(presenting: false, isPlaying: true, currentTime: 0.5))
    }

    func testFallbackCountsFromTheResumePosition() {
        var gate = FirstFrameGate(startPosition: 1200)
        XCTAssertFalse(gate.shouldAnnounce(presenting: false, isPlaying: true, currentTime: 0), "clock not at the resume point yet")
        XCTAssertFalse(gate.shouldAnnounce(presenting: false, isPlaying: true, currentTime: 1200.2))
        XCTAssertTrue(gate.shouldAnnounce(presenting: false, isPlaying: true, currentTime: 1200.6))
    }

    func testAMovingClockWhilePausedIsNotAFrame() {
        var gate = FirstFrameGate()
        XCTAssertFalse(gate.shouldAnnounce(presenting: false, isPlaying: false, currentTime: 3))
    }

    func testNonFiniteValuesAreIgnored() {
        var gate = FirstFrameGate(startPosition: .nan)
        XCTAssertEqual(gate.startPosition, 0)
        XCTAssertFalse(gate.shouldAnnounce(presenting: false, isPlaying: true, currentTime: .infinity))
    }
}
