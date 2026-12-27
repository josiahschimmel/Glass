import XCTest
import GlassCore

final class CacheReliabilityTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let gib: Int64 = 1 << 30

    // MARK: Demand clock

    /// Polls like `serve` does while a reader waits.
    private func wait(_ clock: inout CacheDemandClock, from: TimeInterval, to: TimeInterval, networkUp: Bool = true) {
        var t = from
        while t <= to {
            clock.readerWaiting(at: t0.addingTimeInterval(t), networkUp: networkUp)
            t += 0.08
        }
    }

    func testAQuietCacheIsNotADeadOne() {
        var clock = CacheDemandClock()
        clock.bytesArrived()
        // Idle for a minute, then a skip to an uncached spot.
        clock.readerWaiting(at: t0.addingTimeInterval(60), networkUp: true)
        XCTAssertFalse(clock.isDead(at: t0.addingTimeInterval(60), timeout: 12))
        XCTAssertFalse(clock.isDead(at: t0.addingTimeInterval(71), timeout: 12))
    }

    func testAnOldWaitDoesNotCondemnANewOne() {
        var clock = CacheDemandClock()
        wait(&clock, from: 0, to: 3)
        // The viewer went back to cached film; nothing was written since.
        clock.readerWaiting(at: t0.addingTimeInterval(90), networkUp: true)
        XCTAssertFalse(clock.isDead(at: t0.addingTimeInterval(90), timeout: 12))
    }

    func testReconnectsDoNotResetTheClock() {
        var clock = CacheDemandClock()
        wait(&clock, from: 0, to: 4)
        wait(&clock, from: 5.5, to: 9)
        wait(&clock, from: 10.5, to: 13)
        XCTAssertTrue(clock.isDead(at: t0.addingTimeInterval(13), timeout: 12))
    }

    func testBytesAnywhereClearIt() {
        var clock = CacheDemandClock()
        wait(&clock, from: 0, to: 11)
        clock.bytesArrived()
        XCTAssertFalse(clock.isDead(at: t0.addingTimeInterval(20), timeout: 12))
    }

    func testNoNetworkIsNotADeadSource() {
        var clock = CacheDemandClock()
        wait(&clock, from: 0, to: 30, networkUp: false)
        XCTAssertFalse(clock.isDead(at: t0.addingTimeInterval(30), timeout: 12))
        wait(&clock, from: 30.08, to: 43)
        XCTAssertTrue(clock.isDead(at: t0.addingTimeInterval(43), timeout: 12), "the source gets its 12 s once the network is back")
    }

    // MARK: Budget

    func testTheEnginesShareIsReserved() {
        XCTAssertEqual(CacheBudget.engineReserve(free: 40 * gib), 2 * gib)
        XCTAssertEqual(CacheBudget.engineReserve(free: 4 * gib), 1 * gib)
        // 40 free, 4 floor, 2 engine: 34 to use.
        XCTAssertEqual(CacheBudget.plan(total: 34 * gib, free: 40 * gib, rangeCapable: true), .wholeFile)
        XCTAssertEqual(CacheBudget.plan(total: 35 * gib, free: 40 * gib, rangeCapable: true), .window(34 * gib))
    }

    func testAFullWindowAndTheEngineStayAboveTheFloor() {
        for free in stride(from: 8 * gib, through: 100 * gib, by: Int(3 * gib)) {
            guard case .window(let budget) = CacheBudget.plan(total: 500 * gib, free: free, rangeCapable: true) else {
                return XCTFail("expected a window at \(free)")
            }
            XCTAssertGreaterThanOrEqual(free - budget - CacheBudget.engineReserve(free: free), CacheBudget.floorBytes)
        }
    }

    func testNoRoomAndNoRanges() {
        XCTAssertEqual(CacheBudget.plan(total: 60 * gib, free: 6 * gib, rangeCapable: true), .noRoom)
        XCTAssertEqual(CacheBudget.plan(total: 60 * gib, free: 40 * gib, rangeCapable: false), .needsRanges)
    }

    func testTrimming() {
        XCTAssertEqual(CacheBudget.trimmed(used: 20 * gib, budget: 30 * gib, shortfall: 2 * gib, headroom: gib), 17 * gib)
        XCTAssertEqual(CacheBudget.trimmed(used: 20 * gib, budget: 10 * gib, shortfall: gib, headroom: gib), 10 * gib, "never grows")
        XCTAssertNil(CacheBudget.trimmed(used: 2 * gib, budget: 30 * gib, shortfall: gib, headroom: gib))
    }

    // MARK: Response check

    func testContentRangeParsing() {
        XCTAssertEqual(ContentRange.parse("bytes 0-99/1000"), ContentRange(start: 0, end: 99, total: 1000))
        XCTAssertEqual(ContentRange.parse("Bytes 5-9/*"), ContentRange(start: 5, end: 9, total: nil))
        XCTAssertNil(ContentRange.parse("bytes */1000"))
        XCTAssertNil(ContentRange.parse("bytes 9-5/1000"))
        XCTAssertNil(ContentRange.parse(nil))
    }

    func testAnotherFileOrPlaceIsRefused() {
        func check(_ header: String?, start: Int64, total: Int64) -> CacheResponseCheck {
            CacheResponseCheck.check(contentRange: header, requestedStart: start, knownTotal: total)
        }
        XCTAssertEqual(check("bytes 100-199/1000", start: 100, total: 1000), .accept)
        XCTAssertEqual(check("bytes 100-199/1000", start: 100, total: -1), .accept, "length not known yet")
        XCTAssertEqual(check("bytes 100-199/555", start: 100, total: 1000), .otherFile)
        XCTAssertEqual(check("bytes 0-99/1000", start: 100, total: 1000), .wrongStart)
        XCTAssertEqual(check("bytes 100-199/*", start: 100, total: 1000), .accept)
        XCTAssertEqual(check(nil, start: 100, total: 1000), .accept)
    }

    // MARK: Recovery

    func testRecoveryDelays() {
        XCTAssertEqual((0...4).map(CacheRecovery.delay(attempt:)), [5, 5, 15, 45, 45])
    }
}
