import XCTest
import GlassCore

final class NowPlayingTitleTests: XCTestCase {
    func testMovieAndSeries() {
        XCTAssertEqual(NowPlayingTitle.format("Movie"), "Movie")
        XCTAssertEqual(NowPlayingTitle.format("Series", season: 2, episode: 7, episodeTitle: "The Return"),
                       "Series · S02E07 · The Return")
    }

    func testSpecialsAndIncompleteMetadata() {
        XCTAssertEqual(NowPlayingTitle.format("Series", season: 0, episode: 101, episodeTitle: " "),
                       "Series · S00E101")
        XCTAssertEqual(NowPlayingTitle.format("Series", episodeTitle: "Pilot"), "Series · Pilot")
        XCTAssertEqual(NowPlayingTitle.format("Series", season: 1, episode: 1, episodeTitle: "S01E01"),
                       "Series · S01E01")
    }
}
