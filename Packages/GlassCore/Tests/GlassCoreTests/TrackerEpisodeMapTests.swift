import XCTest
import GlassCore

final class TrackerEpisodeMapTests: XCTestCase {
    private let show = "tt0000100"

    private func day(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text + "T00:00:00Z")!
    }

    // Shaped like The Office S7 (illustrative titles and dates): the meta
    // add-on splits a double episode, TMDB/Trakt number it once.
    private var meta: [EpisodeNumbering.Episode] {
        [
            .init(id: "tt0000100:7:10", season: 7, episode: 10, released: day("2010-12-03"), title: "China"),
            .init(id: "tt0000100:7:11", season: 7, episode: 11, released: day("2010-12-10"), title: "Classy Christmas (1)"),
            .init(id: "tt0000100:7:12", season: 7, episode: 12, released: day("2010-12-10"), title: "Classy Christmas (2)"),
            .init(id: "tt0000100:7:13", season: 7, episode: 13, released: day("2011-01-21"), title: "Ultimatum")
        ]
    }

    private var trakt: [EpisodeNumbering.Episode] {
        [
            .init(id: "7:10", season: 7, episode: 10, released: day("2010-12-03"), title: "China"),
            .init(id: "7:11", season: 7, episode: 11, released: day("2010-12-10"), title: "Classy Christmas"),
            .init(id: "7:12", season: 7, episode: 12, released: day("2011-01-20"), title: "Ultimatum")
        ]
    }

    func testTraktNumbersNeverLandOnTheNeighbour() {
        let map = TrackerEpisodeMap(show: show, tracker: trakt, meta: meta, now: Date())
        XCTAssertEqual(map.videoID(show: show, season: 7, episode: 10), "tt0000100:7:10")
        XCTAssertEqual(map.videoID(show: show, season: 7, episode: 12), "tt0000100:7:13", "Trakt 7x12 is meta 7x13")
        XCTAssertNil(map.videoID(show: show, season: 7, episode: 11), "the double episode is unsure: no row")
        XCTAssertNil(map.videoID(show: show, season: 7, episode: 13), "not looked at yet")
        XCTAssertTrue(map.covers(season: 7, episode: 12))
        XCTAssertFalse(map.covers(season: 7, episode: 13))
        XCTAssertFalse(map.covers(season: 8, episode: 1))
    }

    func testOnlyTheExceptionsAreStored() {
        let map = TrackerEpisodeMap(show: show, tracker: trakt, meta: meta, now: Date())
        XCTAssertEqual(map.exceptions, ["7:11": "", "7:12": "tt0000100:7:13"])
    }

    func testRemovalsGoBackInTraktNumbers() {
        let map = TrackerEpisodeMap(show: show, tracker: trakt, meta: meta, now: Date())
        XCTAssertEqual(map.trackerNumbers(show: show, videoID: "tt0000100:7:13").map { [$0.season, $0.episode] }, [7, 12])
        XCTAssertEqual(map.trackerNumbers(show: show, videoID: "tt0000100:7:10").map { [$0.season, $0.episode] }, [7, 10])
        XCTAssertNil(map.trackerNumbers(show: show, videoID: "tt0000100:7:12"), "no Trakt episode is meta 7x12 for sure")
    }

    func testFreshness() {
        let now = Date()
        let map = TrackerEpisodeMap(show: show, tracker: trakt, meta: meta, now: now)
        XCTAssertTrue(map.isFresh(now: now.addingTimeInterval(6 * 24 * 3600)))
        XCTAssertFalse(map.isFresh(now: now.addingTimeInterval(8 * 24 * 3600)))
    }

    func testRoundTripsThroughCodable() throws {
        let map = TrackerEpisodeMap(show: show, tracker: trakt, meta: meta, now: Date(timeIntervalSince1970: 1_000))
        let decoded = try JSONDecoder().decode(TrackerEpisodeMap.self, from: JSONEncoder().encode(map))
        XCTAssertEqual(decoded, map)
    }

    func testDetailStillsPairOnlyCertainEpisodes() {
        let tmdb = trakt.map { EpisodeNumbering.Episode(id: "tmdb:\($0.id)", season: $0.season, episode: $0.episode,
                                                        released: $0.released, title: $0.title) }
        let pairs = EpisodeNumbering.pairs(tmdb: tmdb, meta: meta)
        XCTAssertEqual(pairs["tt0000100:7:13"], "tmdb:7:12", "Ultimatum gets Ultimatum's still")
        XCTAssertEqual(pairs["tt0000100:7:10"], "tmdb:7:10")
        XCTAssertNil(pairs["tt0000100:7:11"])
        XCTAssertNil(pairs["tt0000100:7:12"], "no neighbour's still on either half of the double")
    }

    func testTMDBNumberedMetaPairsByNumber() {
        let tmdbMeta: [EpisodeNumbering.Episode] = [
            .init(id: "tmdb:2316:1:1", season: 1, episode: 1, released: nil, title: "Episode 1")
        ]
        let tmdb: [EpisodeNumbering.Episode] = [.init(id: "1:1", season: 1, episode: 1, released: nil, title: "Pilot")]
        XCTAssertEqual(EpisodeNumbering.pairs(tmdb: tmdb, meta: tmdbMeta), ["tmdb:2316:1:1": "1:1"])
    }
}
