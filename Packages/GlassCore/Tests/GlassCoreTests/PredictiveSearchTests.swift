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
        XCTAssertEqual(box.sources, [.tooShort])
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
        XCTAssertEqual(box.sources, [.fresh, .cached])
        let started = await gate.started()
        XCTAssertEqual(started, ["dune"])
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
    private var waiting: [String: CheckedContinuation<[SearchHit], Never>] = [:]

    func fetch(_ query: String) async -> [SearchHit] {
        seen.append(query)
        return await withCheckedContinuation { waiting[query] = $0 }
    }

    func started() -> [String] { seen }

    func startedContains(_ query: String) -> Bool { seen.contains(query) }

    func finish(_ query: String, hits: [SearchHit]) {
        waiting.removeValue(forKey: query)?.resume(returning: hits)
    }
}

private actor SleepLog {
    private var recorded: [Duration] = []
    func add(_ duration: Duration) { recorded.append(duration) }
    func values() -> [Duration] { recorded }
}
