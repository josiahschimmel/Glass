import XCTest
import GlassCore

final class HomeCatalogTests: XCTestCase {
    func testFastFirstUsableResultBypassesBatchWindowOnce() {
        var batch = HomeCatalogBatch(hasVisibleCatalog: false, now: 0)
        XCTAssertFalse(batch.shouldFlush(hasItems: false, now: 0.05))
        XCTAssertTrue(batch.shouldFlush(hasItems: true, now: 0.1))
        XCTAssertFalse(batch.shouldFlush(hasItems: true, now: 0.3))
        XCTAssertTrue(batch.shouldFlush(hasItems: true, now: 0.6))
    }

    func testCachedCatalogKeepsBatchingAndEmptyResponsesDoNotAdvanceClock() {
        var batch = HomeCatalogBatch(hasVisibleCatalog: true, now: 0)
        XCTAssertFalse(batch.shouldFlush(hasItems: true, now: 0.1))
        XCTAssertFalse(batch.shouldFlush(hasItems: false, now: 0.5))
        XCTAssertTrue(batch.shouldFlush(hasItems: true, now: 0.51))
    }

    func testHeroOnlySwitchesToPreferredOrFinalFallback() {
        let pick = HomeCatalogBatch.heroKey
        XCTAssertEqual(pick(["c"], "a", nil, false), "c")
        XCTAssertEqual(pick(["b", "c"], "a", "c", false), "c")
        XCTAssertEqual(pick(["a", "b", "c"], "a", "c", false), "a")
        XCTAssertEqual(pick(["b", "c"], "a", "c", true), "b")
        XCTAssertEqual(pick(["b", "c"], nil, "c", false), "c")
        XCTAssertNil(pick([], "a", "c", true))
    }

    func testDeduplicationPrecedesFilteringAndStopsAtLimit() {
        struct Row: Equatable { let id: Int; let visible: Bool }
        let rows = [Row(id: 1, visible: false), Row(id: 1, visible: true),
                    Row(id: 2, visible: true), Row(id: 2, visible: true),
                    Row(id: 3, visible: true), Row(id: 4, visible: true)]
        var visited: [Int] = []
        let output = HomeCatalogBatch.firstUnique(rows, limit: 2, id: \.id) { row in
            visited.append(row.id)
            return row.visible ? row : nil
        }
        XCTAssertEqual(output.map(\.id), [2, 3])
        XCTAssertEqual(visited, [1, 2, 3])
        XCTAssertTrue(HomeCatalogBatch.firstUnique(rows, limit: 0, id: \.id) { $0 }.isEmpty)
    }
}
