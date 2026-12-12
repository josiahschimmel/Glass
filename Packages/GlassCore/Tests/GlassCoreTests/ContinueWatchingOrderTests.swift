import XCTest
import GlassCore

final class ContinueWatchingOrderTests: XCTestCase {
    private struct Card {
        let id: String
        let time: Double

        init(_ id: String, _ time: Double) {
            self.id = id
            self.time = time
        }
    }

    private func ordered(_ local: [Card], _ next: [Card], streaming: Bool = false) -> [String] {
        ContinueWatchingOrder.merge(local: local, nextUp: next, streaming: streaming,
                                    titleID: { $0.id }, date: { Date(timeIntervalSince1970: $0.time) }).map(\.id)
    }

    func testLocalSliceAndEmptyHistory() {
        XCTAssertEqual(ordered([], []), [])
        XCTAssertEqual(ordered([Card("a", 1), Card("b", 3)], []), ["b", "a"])
        XCTAssertEqual(ordered([], [Card("a", 1), Card("b", 3)]), ["b", "a"])
    }

    func testRecentInterleavesWhileStreamingKeepsLocalFirst() {
        let local = [Card("a", 2), Card("b", 4)]
        let next = [Card("c", 3), Card("d", 5)]
        XCTAssertEqual(ordered(local, next), ["d", "b", "c", "a"])
        XCTAssertEqual(ordered(local, next, streaming: true), ["b", "a", "d", "c"])
    }

    func testLocalProgressOwnsTitleAndTiesStayStable() {
        let local = [Card("b", 1), Card("a", 1)]
        let next = [Card("a", 8), Card("c", 1), Card("d", 1), Card("c", 1)]
        XCTAssertEqual(ordered(local, next), ["b", "a", "c", "d"])
    }
}
