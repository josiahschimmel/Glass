import XCTest
import GlassCore

final class TopShelfLinkTests: XCTestCase {
    func testNextUpTargetsExactEpisodeWithoutShowHistory() throws {
        let link = TopShelfLink(type: "series", metaID: "tt123", videoID: "tt123:1:3",
                                season: 1, episode: 3, title: "A Show", episodeTitle: "Third")
        let url = try XCTUnwrap(URL(string: link.playURL))
        XCTAssertEqual(url.scheme, "glass2")
        XCTAssertEqual(url.host, "play")
        let parsed = try XCTUnwrap(TopShelfLink(url: url, bundleID: "resigned.app"))
        XCTAssertEqual(parsed, link)
        let progress = ["tt123:1:2": 120, "tt123": 15]
        XCTAssertNil(progress[parsed.progressKey])
        XCTAssertEqual(parsed.progressKey, "tt123:1:3")
    }

    func testMovieAndDisplayURLsUseMetadataID() throws {
        let link = TopShelfLink(type: "movie", metaID: "tt42", title: "Movie")
        let play = try XCTUnwrap(TopShelfLink(url: XCTUnwrap(URL(string: link.playURL))))
        XCTAssertEqual(play.progressKey, "tt42")
        XCTAssertNil(play.videoID)
        XCTAssertEqual(link.displayURL, "glass2://meta/movie/tt42")
        let detail = try XCTUnwrap(TopShelfLink(url: XCTUnwrap(URL(string: link.displayURL))))
        XCTAssertEqual(detail.metaID, play.metaID)
        XCTAssertEqual(detail.type, play.type)
    }

    func testReservedCharactersAndUnicodeAreDecodedExactlyOnce() throws {
        let link = TopShelfLink(type: "series", metaID: "tmdb:1/2%2F#?", videoID: "v/+&=%2F ?",
                                season: 0, episode: 2, title: "A+B & Café #1? 100% 🎬",
                                episodeTitle: "manifest.json & a=b")
        XCTAssertEqual(TopShelfLink(url: try XCTUnwrap(URL(string: link.playURL))), link)
        let detail = try XCTUnwrap(TopShelfLink(url: XCTUnwrap(URL(string: link.displayURL))))
        XCTAssertEqual(detail.metaID, link.metaID)
    }

    func testServerEpisodeAndMovieKeepServerIdentifiers() throws {
        for prefix in ["plex:", "jellyfin:"] {
            let movie = TopShelfLink(type: "movie", metaID: prefix + "movie")
            let episode = TopShelfLink(type: "series", metaID: prefix + "show", videoID: "file/123")
            for link in [movie, episode] {
                XCTAssertEqual(TopShelfLink(url: try XCTUnwrap(URL(string: link.playURL))), link)
            }
        }
    }

    func testLegacySchemesAndOldResumeLinks() throws {
        for scheme in ["orivio", "stremio", "com.example.install", "GLASS"] {
            let url = try XCTUnwrap(URL(string: "\(scheme)://resume/series/tt123"))
            let link = try XCTUnwrap(TopShelfLink(url: url, bundleID: "com.example.install"))
            XCTAssertEqual(link.metaID, "tt123")
            XCTAssertNil(link.videoID)
        }
    }

    func testMalformedRoutesAreRejectedBeforeHandoff() throws {
        for raw in ["https://play/movie/tt1", "glass://unknown/movie/tt1",
                    "glass://play/movie/", "glass://play/series/id/extra",
                    "glass://play/series/id?v=", "glass://play/series/id?v=a&v=b",
                    "glass://play/series/id?s=2&e=3", "glass://play/series/id?v=a&s=-1",
                    "glass://play/series/id?v=a&e=bad"] {
            XCTAssertNil(TopShelfLink(url: try XCTUnwrap(URL(string: raw))), raw)
        }
    }
}
