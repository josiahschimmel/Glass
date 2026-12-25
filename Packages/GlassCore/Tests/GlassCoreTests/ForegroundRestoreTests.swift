import XCTest
@testable import GlassCore

final class ForegroundRestoreTests: XCTestCase {
    func testLateFlagAndPlayDuringReload() {
        var state = ForegroundRestore()
        XCTAssertEqual(state.request(needsRestore: false, play: false), .proceed)
        XCTAssertEqual(state.request(needsRestore: true, play: true), .reload(1))
        XCTAssertEqual(state.request(needsRestore: false, play: false), .wait)
        XCTAssertEqual(state.finish(1), true)
        XCTAssertNil(state.finish(1))
        XCTAssertEqual(state.request(needsRestore: true, play: false), .reload(2))
        XCTAssertEqual(state.request(needsRestore: false, play: true), .wait)
        XCTAssertEqual(state.finish(2), true)
    }

    func testPausedByDefaultAndOldCompletionIgnored() {
        var state = ForegroundRestore()
        XCTAssertEqual(state.request(needsRestore: true, play: true), .reload(1))
        state.cancel()
        XCTAssertEqual(state.request(needsRestore: true, play: false), .reload(2))
        XCTAssertNil(state.finish(1))
        XCTAssertEqual(state.finish(2), false)
        XCTAssertEqual(state.request(needsRestore: true, play: true), .reload(3))
        state.suspend()
        XCTAssertEqual(state.finish(3), false)
    }
}
