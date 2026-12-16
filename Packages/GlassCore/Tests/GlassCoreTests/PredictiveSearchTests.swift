import XCTest
@testable import GlassCore

@MainActor
final class PredictiveSearchTests: XCTestCase {
    func testDefaultDebounceIsInsideTheWindow() {
        XCTAssertTrue((250...350).contains(PredictiveSearchSession.defaultDebounceMilliseconds))
        XCTAssertEqual(PredictiveSearchSession.minimumCharacters, 2)
    }

    func testShortQueryDoesNotFetch() async {
        let gate = FetchGate()
        let session = session(gate)
        let box = DeliveryBox()
        session.submit("a") { box.add($0) }
        session.submit("  e ") { box.add($0) }
        await Task.yield()
        XCTAssertEqual(box.sources, [.tooShort, .tooShort])
        let started = await gate.started()
        XCTAssertTrue(started.isEmpty)
    }

    func testDebounceIsRequestedBeforeFetch() async {
        let gate = FetchGate()
        let sleeps = SleepLog()
        let session = PredictiveSearchSession(sleep: { duration in
            await sleeps.add(duration)
            return !Task.isCancelled
        }, fetch: { await gate.fetch($0) })
        session.submit("ab") { _ in }
        await waitUntil { await gate.startedContains("ab") }
        await gate.finish("ab", hits: [])
        let recorded = await sleeps.values()
        XCTAssertEqual(recorded, [PredictiveSearchSession.defaultDebounce])
    }

    func testInFlightQueryIsCancelled() async {
        let gate = FetchGate()
        let session = session(gate)
        let box = DeliveryBox()
        session.submit("ab") { box.add($0) }
        await waitUntil { await gate.startedContains("ab") }
        session.submit("a") { box.add($0) }
        await gate.finish("ab", hits: [hit("ab")])
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(box.sources, [.pending, .tooShort])
        XCTAssertTrue(box.freshQueries.isEmpty)
    }

    func testStaleResponseIsIgnored() async {
        let gate = FetchGate()
        let session = session(gate)
        let box = DeliveryBox()
        session.submit("ab") { box.add($0) }
        await waitUntil { await gate.startedContains("ab") }
        session.submit("abc") { box.add($0) }
        await waitUntil { await gate.startedContains("abc") }
        await gate.finish("ab", hits: [hit("stale")])
        await Task.yield()
        XCTAssertTrue(box.freshQueries.isEmpty)
        await gate.finish("abc", hits: [hit("fresh")])
        await waitUntil { box.freshQueries.contains("abc") }
        XCTAssertEqual(box.freshQueries, ["abc"])
        XCTAssertEqual(box.hits(for: "abc").map(\.id), ["fresh"])
    }

    func testSessionCacheSkipsASecondFetch() async {
        let gate = FetchGate()
        let session = session(gate)
        let box = DeliveryBox()
        session.submit("dune") { box.add($0) }
        await waitUntil { await gate.startedContains("dune") }
        await gate.finish("dune", hits: [hit("dune")])
        await waitUntil { box.sources.contains(.fresh) }
        session.submit(" Dune ") { box.add($0) }
        await Task.yield()
        XCTAssertEqual(box.sources, [.pending, .fresh, .cached])
        let started = await gate.started()
        XCTAssertEqual(started, ["dune"])
    }

    func testPendingIsDeliveredAtOnceForAQueryThatNeedsTheNetwork() async {
        let gate = FetchGate()
        let session = session(gate)
        let box = DeliveryBox()
        session.submit("dune") { box.add($0) }
        // Before the debounce has even run: the screen shows Searching, not
        // "Type at least 2 letters".
        XCTAssertEqual(box.sources, [.pending])
        await waitUntil { await gate.startedContains("dune") }
        await gate.finish("dune", hits: [hit("dune")])
        await waitUntil { box.sources.contains(.fresh) }
    }

    func testFailedSearchIsReportedAndNeverCached() async {
        let gate = FetchGate()
        let session = session(gate)
        let box = DeliveryBox()
        session.submit("dune") { box.add($0) }
        await waitUntil { await gate.startedContains("dune") }
        await gate.fail("dune")
        await waitUntil { box.sources.contains(.failed) }
        XCTAssertTrue(session.cachedQueries.isEmpty)
        // The same query asks the network again.
        session.submit("dune") { box.add($0) }
        await waitUntil { await gate.startCount("dune") == 2 }
        await gate.finish("dune", hits: [hit("dune")])
        await waitUntil { box.sources.contains(.fresh) }
        XCTAssertEqual(box.sources, [.pending, .failed, .pending, .fresh])
        XCTAssertEqual(session.cachedQueries, ["dune"])
    }

    func testStaleFailureIsDropped() async {
        let gate = FetchGate()
        let session = session(gate)
        let box = DeliveryBox()
        session.submit("ab") { box.add($0) }
        await waitUntil { await gate.startedContains("ab") }
        session.submit("abc") { box.add($0) }
        await waitUntil { await gate.startedContains("abc") }
        await gate.fail("ab")
        await Task.yield()
        await Task.yield()
        XCTAssertFalse(box.sources.contains(.failed))
        await gate.finish("abc", hits: [hit("abc")])
        await waitUntil { box.freshQueries == ["abc"] }
    }

    private func session(_ gate: FetchGate) -> PredictiveSearchSession {
        PredictiveSearchSession(sleep: { _ in !Task.isCancelled }, fetch: { await gate.fetch($0) })
    }

    private func hit(_ id: String) -> SearchHit {
        SearchHit(id: id, title: id, kind: "movie")
    }

    private func waitUntil(_ predicate: @escaping @MainActor () async -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if await predicate() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out")
    }
}

private final class DeliveryBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SearchDelivery] = []

    func add(_ delivery: SearchDelivery) {
        lock.lock()
        items.append(delivery)
        lock.unlock()
    }

    var sources: [SearchDelivery.Source] {
        lock.lock()
        defer { lock.unlock() }
        return items.map(\.source)
    }

    var freshQueries: [String] {
        lock.lock()
        defer { lock.unlock() }
        return items.filter { $0.source == .fresh }.map(\.query)
    }

    func hits(for query: String) -> [SearchHit] {
        lock.lock()
        defer { lock.unlock() }
        return items.last { $0.query == query }?.hits ?? []
    }
}

private actor FetchGate {
    private var seen: [String] = []
    private var waiting: [String: CheckedContinuation<SearchFetchResult, Never>] = [:]

    func fetch(_ query: String) async -> SearchFetchResult {
        seen.append(query)
        return await withCheckedContinuation { waiting[query] = $0 }
    }

    func started() -> [String] { seen }

    func startedContains(_ query: String) -> Bool { seen.contains(query) }

    func startCount(_ query: String) -> Int { seen.filter { $0 == query }.count }

    func finish(_ query: String, hits: [SearchHit]) {
        waiting.removeValue(forKey: query)?.resume(returning: .found(hits))
    }

    func fail(_ query: String) {
        waiting.removeValue(forKey: query)?.resume(returning: .failed)
    }
}

private actor SleepLog {
    private var recorded: [Duration] = []
    func add(_ duration: Duration) { recorded.append(duration) }
    func values() -> [Duration] { recorded }
}

final class SearchSourceChainTests: XCTestCase {
    private struct Boom: Error {}
    private let tmdbHit = SearchHit(id: "tt0001", title: "Dune", kind: "movie")
    private let cinemetaHit = SearchHit(id: "tt0002", title: "Dune", kind: "series")

    func testTMDBAnswersWithoutAskingCinemeta() async {
        let asked = Counter()
        let out = await SearchSourceChain.run(query: "dune",
                                              primary: { [tmdbHit] _ in [tmdbHit] },
                                              fallback: { _ in await asked.bump(); return [] })
        XCTAssertEqual(out.result, .found([tmdbHit]))
        XCTAssertEqual(out.source, .tmdb)
        XCTAssertEqual(out.fallback, .skipped)
        let calls = await asked.value
        XCTAssertEqual(calls, 0)
    }

    func testAnEmptyTMDBAnswerIsARealNoResult() async {
        let out = await SearchSourceChain.run(query: "zzqx", primary: { _ in [] }, fallback: { [cinemetaHit] _ in [cinemetaHit] })
        XCTAssertEqual(out.result, .found([]))
        XCTAssertEqual(out.source, .tmdb)
    }

    func testTMDBErrorFallsBackToCinemeta() async {
        let out = await SearchSourceChain.run(query: "dune",
                                              primary: { _ in throw Boom() },
                                              fallback: { [cinemetaHit] _ in [cinemetaHit] })
        XCTAssertEqual(out.result, .found([cinemetaHit]))
        XCTAssertEqual(out.source, .cinemeta)
        XCTAssertEqual(out.primary, .failed)
    }

    func testSlowTMDBTimesOutToCinemeta() async {
        let out = await SearchSourceChain.run(query: "dune",
                                              primary: { [tmdbHit] _ in
                                                  try await Task.sleep(for: .seconds(5))
                                                  return [tmdbHit]
                                              },
                                              fallback: { [cinemetaHit] _ in [cinemetaHit] },
                                              primaryTimeout: .milliseconds(50))
        XCTAssertEqual(out.result, .found([cinemetaHit]))
        XCTAssertEqual(out.primary, .timedOut)
        XCTAssertLessThan(out.milliseconds, 2_000)
    }

    func testNoTMDBKeyGoesStraightToCinemeta() async {
        let out = await SearchSourceChain.run(query: "dune", primary: nil, fallback: { [cinemetaHit] _ in [cinemetaHit] })
        XCTAssertEqual(out.source, .cinemeta)
        XCTAssertEqual(out.primary, .skipped)
    }

    func testEverySourceFailingIsAFailureNotAnEmptyResult() async {
        let failed = await SearchSourceChain.run(query: "dune", primary: { _ in throw Boom() }, fallback: { _ in throw Boom() })
        XCTAssertEqual(failed.result, .failed)
        XCTAssertNil(failed.source)
        let slow = await SearchSourceChain.run(query: "dune", primary: nil,
                                               fallback: { _ in try await Task.sleep(for: .seconds(5)); return [] },
                                               fallbackTimeout: .milliseconds(50))
        XCTAssertEqual(slow.result, .failed)
        XCTAssertEqual(slow.fallback, .timedOut)
        XCTAssertTrue(slow.logLine.contains("source=none failed"))
    }
}

private actor Counter {
    private(set) var value = 0
    func bump() { value += 1 }
}
