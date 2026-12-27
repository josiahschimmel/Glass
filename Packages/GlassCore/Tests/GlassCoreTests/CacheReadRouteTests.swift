import XCTest
import GlassCore

final class CacheReadRouteTests: XCTestCase {
    private let max = Int64(8 * 1_048_576)

    private func read(_ start: Int64, _ end: Int64, covered: Bool = false, cacheOnly: Bool = false,
                      rangeCapable: Bool = true) -> CacheReadRoute {
        CacheReadRoute.decide(.init(start: start, endExclusive: end, total: 50_000_000_000, covered: covered,
                                    cacheOnly: cacheOnly, rangeCapable: rangeCapable),
                              sideFetchMaxBytes: max)
    }

    func testCoveredReadsAreServed() {
        XCTAssertEqual(read(0, 50_000_000_000, covered: true), .serve)
    }

    func testSmallUncoveredReadIsASideFetch() {
        XCTAssertEqual(read(49_000_000_000, 49_000_000_000 + 65_536), .sideFetch, "MKV cues at the tail")
        XCTAssertEqual(read(100, 100 + max), .sideFetch, "exactly the limit")
        XCTAssertEqual(read(100, 200), .sideFetch)
    }

    func testOpenEndedUncoveredReadRepositionsAWorker() {
        XCTAssertEqual(read(20_000_000_000, 50_000_000_000), .repositionAndServe)
    }

    func testARewindBeforeTheResumePointIsCachedLikeAnyOtherSeek() {
        XCTAssertEqual(read(1_000_000_000, 1_000_000_000 + 32 * 1_048_576), .repositionAndServe)
    }

    func testCacheOnlyAndNonRangeOriginsAreServed() {
        XCTAssertEqual(read(20_000_000_000, 50_000_000_000, cacheOnly: true), .serve)
        XCTAssertEqual(read(20_000_000_000, 50_000_000_000, rangeCapable: false), .serve)
    }

    func testPassThroughChunks() {
        let chunk = PassThroughPlan.chunkBytes
        XCTAssertEqual(PassThroughPlan.nextChunk(from: 0, endExclusive: 10 * chunk)?.endExclusive, chunk)
        let last = PassThroughPlan.nextChunk(from: 9 * chunk + 10, endExclusive: 10 * chunk)
        XCTAssertEqual(last?.start, 9 * chunk + 10)
        XCTAssertEqual(last?.endExclusive, 10 * chunk)
        XCTAssertNil(PassThroughPlan.nextChunk(from: 10 * chunk, endExclusive: 10 * chunk))
    }

    // MARK: The rest of a small read

    private func missingTail(_ start: Int64, _ end: Int64, coveredTo: Int64, cacheOnly: Bool = false) -> Int64? {
        let mb: Int64 = 1_048_576
        return CacheReadRoute.missingTail(
            .init(start: start * mb, endExclusive: end * mb, total: 60_000 * mb,
                  covered: coveredTo > start, cacheOnly: cacheOnly, rangeCapable: true),
            coveredTo: coveredTo * mb, sideFetchMaxBytes: 8 * mb).map { $0 / mb }
    }

    func testASmallReadThatRunsPastItsCoverageFetchesTheRest() {
        XCTAssertEqual(missingTail(100, 102, coveredTo: 101), 101)
    }

    func testNothingMoreToFetchWhenItIsCoveredOrRoutedAlready() {
        XCTAssertNil(missingTail(100, 102, coveredTo: 102))
        XCTAssertNil(missingTail(100, 102, coveredTo: 200))
        XCTAssertNil(missingTail(100, 102, coveredTo: 100), "wholly missing: the side fetch covers it")
        XCTAssertNil(missingTail(100, 132, coveredTo: 101), "a playback read steers the pool itself")
        XCTAssertNil(missingTail(100, 102, coveredTo: 101, cacheOnly: true))
    }
}
