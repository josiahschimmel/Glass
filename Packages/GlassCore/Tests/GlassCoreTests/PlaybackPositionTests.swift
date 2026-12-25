import XCTest
@testable import GlassCore

final class PlaybackPositionTests: XCTestCase {
    func testCreditsTargetAndOptimisticClockNeverCountAsWatched() {
        var p = PlaybackPosition(resume: 25)
        p.seek(to: 99)
        p.observe(99, playing: true)
        XCTAssertEqual(p.savedPosition(duration: 100, credits: 90), 25)
        XCTAssertEqual(p.wanted, 99)
        p.landed(at: 99)
        p.observe(99, playing: false)
        p.observe(99, playing: true)
        p.observe(99, playing: true)
        XCTAssertEqual(p.watched, 25)
        p.observe(99.25, playing: true)
        XCTAssertEqual(p.savedPosition(duration: 100, credits: 90), 100)
    }

    func testFailoverDuringBackwardSkipAndRejection() {
        var p = PlaybackPosition(resume: 85)
        p.seek(to: 70)
        p.seek(to: p.wanted - 10)
        p.observe(70, playing: true)
        XCTAssertEqual(p.wanted, 60)
        p.reopen(at: p.wanted)
        p.observe(60, playing: true)
        XCTAssertEqual(p.watched, 85)
        p.observe(60.25, playing: true)
        XCTAssertEqual(p.watched, 60.25)
        p.seek(to: 90)
        p.rejected()
        XCTAssertEqual(p.wanted, 60.25)
    }
}
