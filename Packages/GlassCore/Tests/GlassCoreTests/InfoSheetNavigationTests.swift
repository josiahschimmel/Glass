import XCTest
@testable import GlassCore

final class InfoSheetNavigationTests: XCTestCase {
    private let columns = [["track-1", "track-2"], ["sync", "speaker"]]

    func testLeftAndRightCrossTheColumns() {
        XCTAssertEqual(InfoSheetNavigation.target(from: "track-2", step: 1, columns: columns), "sync")
        XCTAssertEqual(InfoSheetNavigation.target(from: "speaker", step: -1, columns: columns), "track-1")
    }

    func testReturnsToTheRowLastUsedInTheColumn() {
        XCTAssertEqual(InfoSheetNavigation.target(from: "sync", step: -1, columns: columns,
                                                  lastInColumn: ["track-2", "gone"]), "track-2")
    }

    func testOuterColumnsStopAndSingleColumnsDoNothing() {
        XCTAssertNil(InfoSheetNavigation.target(from: "track-1", step: -1, columns: columns))
        XCTAssertNil(InfoSheetNavigation.target(from: "sync", step: 1, columns: columns))
        XCTAssertNil(InfoSheetNavigation.target(from: "sync", step: -1, columns: [[], ["sync"]]))
        XCTAssertNil(InfoSheetNavigation.target(from: "unknown", step: 1, columns: columns))
    }

    func testOnlyColumnHeadsAreTop() {
        XCTAssertTrue(InfoSheetNavigation.isTop("sync", columns: columns))
        XCTAssertFalse(InfoSheetNavigation.isTop("track-2", columns: columns))
    }
}
