import XCTest
import GlassCore

final class DisplayResyncTests: XCTestCase {
    private final class Criteria {}

    @MainActor
    func testMissingCriteriaDoesNothing() async {
        let task = DisplayResync.begin(read: { nil as Criteria? }, write: { _ in XCTFail("Unexpected write") })
        XCTAssertNil(task)
    }

    @MainActor
    func testClearsImmediatelyAndRestoresExactObject() async throws {
        let original = Criteria()
        var current: Criteria? = original
        let task = try XCTUnwrap(DisplayResync.begin(delay: .zero, read: { current }, write: { current = $0 }))
        XCTAssertNil(current)
        await task.value
        XCTAssertTrue(current === original)
    }

    @MainActor
    func testNewCriteriaWinDuringDelay() async throws {
        var current: Criteria? = Criteria()
        let task = try XCTUnwrap(DisplayResync.begin(delay: .zero, read: { current }, write: { current = $0 }))
        let replacement = Criteria()
        current = replacement
        await task.value
        XCTAssertTrue(current === replacement)
    }

    @MainActor
    func testRetiredSessionCannotRestoreItsCriteria() async throws {
        var current: Criteria? = Criteria()
        let task = try XCTUnwrap(DisplayResync.begin(read: { current }, write: { current = $0 }))
        task.cancel()
        await task.value
        XCTAssertNil(current)
    }
}
