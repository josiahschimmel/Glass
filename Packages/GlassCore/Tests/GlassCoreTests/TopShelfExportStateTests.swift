import XCTest
import GlassCore

final class TopShelfExportStateTests: XCTestCase {
    private struct Card: Equatable {
        var id = "nu:show"
        var progress = 0.0
        var subtitle = "S01E02"
        var image = "old.jpg"
    }

    func testFirstEmptyShelfClearsPreviousSessionOnce() {
        var state = TopShelfExportState<Card>()
        var disk = [Card()]
        XCTAssertTrue(state.writeIfChanged(profileID: 1, pinEnabled: false, items: []) {
            disk = $0
            return true
        })
        XCTAssertTrue(disk.isEmpty)
        XCTAssertFalse(state.writeIfChanged(profileID: 1, pinEnabled: false, items: []) { _ in
            XCTFail("An unchanged shelf must not be rewritten")
            return true
        })
    }

    func testSameIDAndProgressStillCompareEpisodeArtworkOrderAndProfile() {
        var state = TopShelfExportState<Card>()
        var show = Card()
        let other = Card(id: "nu:other")
        func export(_ items: [Card], profile: Int = 1) -> Bool {
            state.writeIfChanged(profileID: profile, pinEnabled: false, items: items) { _ in true }
        }

        XCTAssertTrue(export([show, other]))
        show.subtitle = "S01E03"
        XCTAssertTrue(export([show, other]))
        show.image = "new.jpg"
        XCTAssertTrue(export([show, other]))
        XCTAssertTrue(export([other, show]))
        XCTAssertTrue(export([other, show], profile: 2))
        XCTAssertFalse(export([other, show], profile: 2))
    }

    func testPINClearNotifiesAndUnlockRestoresIdenticalItems() {
        var state = TopShelfExportState<Card>()
        var writes: [[Card]] = []
        func export(locked: Bool) -> Bool {
            state.writeIfChanged(profileID: 1, pinEnabled: locked, items: [Card()]) {
                writes.append($0)
                return true
            }
        }

        XCTAssertTrue(export(locked: false))
        XCTAssertTrue(export(locked: true))
        XCTAssertFalse(export(locked: true))
        XCTAssertTrue(export(locked: false))
        XCTAssertEqual(writes, [[Card()], [], [Card()]])
    }

    func testFailedWritesDoNotNotifyOrSuppressRetry() {
        var state = TopShelfExportState<Card>()
        func export(locked: Bool, success: Bool) -> Bool {
            state.writeIfChanged(profileID: 1, pinEnabled: locked, items: []) { items in
                XCTAssertTrue(items.isEmpty)
                return success
            }
        }

        XCTAssertFalse(export(locked: false, success: false))
        XCTAssertTrue(export(locked: false, success: true))
        XCTAssertFalse(export(locked: true, success: false))
        XCTAssertTrue(export(locked: true, success: true))
        XCTAssertFalse(export(locked: true, success: true))
    }
}
