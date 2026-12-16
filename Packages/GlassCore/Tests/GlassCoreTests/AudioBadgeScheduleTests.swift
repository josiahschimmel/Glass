import XCTest
@testable import GlassCore

final class AudioBadgeScheduleTests: XCTestCase {
    func testFirstFrameShowsForFifteenSeconds() {
        let s = AudioBadgeSchedule()
        XCTAssertFalse(s.held)
        XCTAssertEqual(s.hideAfter, 15)
        XCTAssertEqual(s.generation, 0)
    }

    func testPauseHoldsWithNoDeadline() {
        var s = AudioBadgeSchedule()
        s.paused()
        XCTAssertTrue(s.held)
        XCTAssertNil(s.hideAfter)
    }

    func testResumeGivesFifteenSecondsAndRestartsTheTimer() {
        var s = AudioBadgeSchedule()
        s.paused()
        let pausedKey = s
        s.resumed()
        XCTAssertFalse(s.held)
        XCTAssertEqual(s.hideAfter, 15)
        XCTAssertNotEqual(s, pausedKey)
        // A second pause/resume while the badge is still up starts a fresh timer.
        let firstResume = s
        s.paused()
        s.resumed()
        XCTAssertEqual(s.hideAfter, 15)
        XCTAssertNotEqual(s, firstResume)
        XCTAssertEqual(s.generation, 4)
    }

    func testRepeatedEventsForTheSameStateDoNotRestart() {
        var s = AudioBadgeSchedule()
        s.resumed()
        XCTAssertEqual(s, AudioBadgeSchedule())
        s.paused()
        let held = s
        s.paused()
        XCTAssertEqual(s, held)
    }
}
