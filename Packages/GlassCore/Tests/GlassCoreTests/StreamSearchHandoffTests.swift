import XCTest
import GlassCore

final class StreamSearchHandoffTests: XCTestCase {
    func testUpNextRefreshesExhaustedOrStaleSearches() {
        XCTAssertTrue(UpNextPrefetch.canReuse(age: .seconds(2), complete: false, usable: false))
        XCTAssertTrue(UpNextPrefetch.canReuse(age: .seconds(1799), complete: true, usable: true))
        XCTAssertFalse(UpNextPrefetch.canReuse(age: .seconds(2), complete: true, usable: false))
        XCTAssertFalse(UpNextPrefetch.canReuse(age: .seconds(1800), complete: true, usable: true))
        XCTAssertFalse(UpNextPrefetch.canReuse(age: .seconds(1801), complete: false, usable: true))
    }

    private typealias Key = StreamSearchKey<String>
    private final class Search {
        var activeKey: Key?
        init(_ key: Key) { activeKey = key }
    }

    private func key(title: String = "show", type: String = "series", video: String? = "v1",
                     season: Int? = 1, episode: Int? = 1, profile: Int = 1,
                     providers: [String] = ["a", "b"], patience: Int = 45) -> Key {
        Key(titleID: title, type: type, imdbID: nil, videoID: video, season: season,
            episode: episode, profile: profile, providers: providers, patience: patience)
    }

    @MainActor
    func testExactMatchTransfersSameProducerOnlyOnce() async {
        for target in [key(), key(type: "movie", video: nil, season: nil, episode: nil)] {
            let search = Search(target)
            let route = StreamSearchHandoff(key: target, search: search)
            let copy = route
            let routes = Set([route])
            XCTAssertTrue(route.take(matching: target, activeKey: \.activeKey) === search)
            XCTAssertNil(copy.take(matching: target, activeKey: \.activeKey))
            XCTAssertTrue(routes.contains(copy))
        }
    }

    @MainActor
    func testOtherTitleShuffleOrConfigurationRequiresFreshSearch() async {
        let target = key()
        let search = Search(target)
        for mismatch in [key(title: "other"), key(type: "movie"), key(video: "v2"),
                         key(video: nil), key(season: 2), key(episode: 2), key(profile: 2),
                         key(providers: ["b", "a"]), key(providers: ["c"]), key(patience: 15)] {
            let route = StreamSearchHandoff(key: target, search: search)
            XCTAssertNil(route.take(matching: mismatch, activeKey: \.activeKey))
        }
    }

    @MainActor
    func testCancellationOrReplacementDuringNavigation() async {
        let target = key()
        let search = Search(target)
        let route = StreamSearchHandoff(key: target, search: search)
        search.activeKey = nil
        XCTAssertNil(route.take(matching: target, activeKey: \.activeKey))
        search.activeKey = target
        XCTAssertNil(route.take(matching: target, activeKey: \.activeKey))
        let replaced = StreamSearchHandoff(key: target, search: search)
        search.activeKey = key(video: "v2")
        XCTAssertNil(replaced.take(matching: target, activeKey: \.activeKey))
    }

    @MainActor
    func testCompletedResultSurvivesNavigationUntilClaim() async {
        let target = key()
        var search: Search? = Search(target)
        weak var observed = search
        let route = StreamSearchHandoff(key: target, search: search!)
        search = nil
        XCTAssertNotNil(observed)
        var claimed = route.take(matching: target, activeKey: \.activeKey,
                                 completedAge: { _ in .milliseconds(1_799_999) })
        XCTAssertTrue(claimed === observed)
        XCTAssertNil(route.take(matching: target, activeKey: \.activeKey))
        claimed = nil
        XCTAssertNil(observed)
    }

    @MainActor
    func testStaleEmptyOrMismatchedCompletionRequiresNewLookup() async {
        let target = key()
        for (requested, seconds, usable) in [(target, 1800, true), (target, 2000, true),
                                               (target, 5, false), (key(episode: 2), 5, true)] {
            let route = StreamSearchHandoff(key: target, search: Search(target))
            XCTAssertNil(route.take(matching: requested, activeKey: \.activeKey,
                                    completedAge: { _ in .seconds(seconds) }, usable: { _ in usable }))
        }
    }

    @MainActor
    func testRunningProducerCanBeClaimedBeforeFirstBatch() async {
        let target = key()
        let route = StreamSearchHandoff(key: target, search: Search(target))
        XCTAssertNotNil(route.take(matching: target, activeKey: \.activeKey,
                                   completedAge: { _ in nil }, usable: { _ in false }))
    }
}
