import XCTest
import GlassCore

final class PrewarmPolicyTests: XCTestCase {
    func testSearchStartsTwoMinutesBeforeTheTrigger() {
        // 60 min episode, Up Next 30 s before the end.
        XCTAssertEqual(PrewarmPolicy.searchStart(trigger: 3570, duration: 3600), 3450)
    }

    func testSearchNeverStartsBeforeEightyFivePercent() {
        // Credits chapter early in a 22 min episode.
        XCTAssertEqual(PrewarmPolicy.searchStart(trigger: 1200, duration: 1320)!, 0.85 * 1320, accuracy: 0.001)
    }

    func testNoStartWithoutADuration() {
        XCTAssertNil(PrewarmPolicy.searchStart(trigger: 100, duration: 0))
        XCTAssertNil(PrewarmPolicy.searchStart(trigger: 100, duration: .nan))
    }

    private func candidate(cached: Bool = true, uncached: Bool = false,
                           external: Bool = false, rejected: Bool = false) -> PrewarmPolicy.Candidate {
        .init(isCached: cached, isMarkedUncached: uncached, isExternal: external, isRejected: rejected)
    }

    func testWarmsACachedDirectLink() {
        XCTAssertTrue(PrewarmPolicy.shouldPrewarm(candidate(), hybridCache: false))
    }

    func testDeclines() {
        XCTAssertFalse(PrewarmPolicy.shouldPrewarm(candidate(), hybridCache: true), "proxy URL can't match")
        XCTAssertFalse(PrewarmPolicy.shouldPrewarm(candidate(cached: false), hybridCache: false))
        XCTAssertFalse(PrewarmPolicy.shouldPrewarm(candidate(uncached: true), hybridCache: false))
        XCTAssertFalse(PrewarmPolicy.shouldPrewarm(candidate(external: true), hybridCache: false))
        XCTAssertFalse(PrewarmPolicy.shouldPrewarm(candidate(rejected: true), hybridCache: false))
    }
}
