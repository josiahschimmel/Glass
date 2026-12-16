import XCTest
import GlassCore

final class CacheReadRouteTests: XCTestCase {
    private let max = Int64(8 * 1_048_576)

    private func read(_ start: Int64, _ end: Int64, covered: Bool = false, cacheOnly: Bool = false,
                      rangeCapable: Bool = true, behind: Bool = false) -> CacheReadRoute {
        CacheReadRoute.decide(.init(start: start, endExclusive: end, total: 50_000_000_000, covered: covered,
                                    cacheOnly: cacheOnly, rangeCapable: rangeCapable, behindWindow: behind),
                              sideFetchMaxBytes: max)
    }

    func testCoveredReadsAreServed() {
        XCTAssertEqual(read(0, 50_000_000_000, covered: true), .serve)
    }

    func testSmallUncoveredReadIsASideFetchEvenBehindTheWindow() {
        XCTAssertEqual(read(49_000_000_000, 49_000_000_000 + 65_536), .sideFetch, "MKV cues at the tail")
        XCTAssertEqual(read(100, 100 + max), .sideFetch, "exactly the limit")
        XCTAssertEqual(read(100, 200, behind: true), .sideFetch)
    }

    func testOpenEndedUncoveredReadRepositionsAWorker() {
        XCTAssertEqual(read(20_000_000_000, 50_000_000_000), .repositionAndServe)
    }

    func testBehindTheWindowIsAPassThroughNeverARedirect() {
        XCTAssertEqual(read(1_000_000_000, 50_000_000_000, behind: true), .passThrough)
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
}
