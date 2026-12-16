import XCTest
@testable import GlassCore

// Every URL, key and id below is made up.
final class SubtitleDedupeTests: XCTestCase {
    struct Sub: Equatable {
        var id: String
        var url: String
        var lang: String
        var addon: String
        var label: String? = nil
    }

    private func unique(_ subs: [Sub]) -> [Sub] {
        SubtitleDedupe.unique(subs, lang: { $0.lang }, id: { $0.id }, url: { $0.url }, label: { $0.label })
    }

    func testSameOpenSubtitlesFileFromTwoAddonsShowsOnce() {
        let subs = [
            Sub(id: "1954321", url: "https://subs.example.org/en/download/file/1954321", lang: "eng", addon: "OpenSubtitles v3"),
            Sub(id: "aio.os.1954321", url: "https://aio.example.org/subs/proxy/1954321.srt", lang: "en", addon: "AIOStreams"),
            Sub(id: "1888888", url: "https://subs.example.org/en/download/file/1888888", lang: "eng", addon: "OpenSubtitles v3")
        ]
        let out = unique(subs)
        XCTAssertEqual(out.map(\.addon), ["OpenSubtitles v3", "OpenSubtitles v3"], "first source in add-on order wins")
        XCTAssertEqual(out.map(\.id), ["1954321", "1888888"])
    }

    func testSameReleaseLabelIsOneRow() {
        let subs = [
            Sub(id: "a", url: "https://one.example.org/a.srt", lang: "English", addon: "A",
                label: "Movie.2019.1080p.BluRay.x264-GRP.srt"),
            Sub(id: "b", url: "https://two.example.org/b.srt", lang: "en-US", addon: "B",
                label: "movie 2019 1080p bluray x264 grp")
        ]
        XCTAssertEqual(unique(subs).map(\.addon), ["A"])
    }

    func testSameURLIsOneRow() {
        let subs = [Sub(id: "x", url: "https://one.example.org/a.srt", lang: "en", addon: "A"),
                    Sub(id: "y", url: "https://one.example.org/a.srt", lang: "eng", addon: "B")]
        XCTAssertEqual(unique(subs).count, 1)
    }

    func testDifferentReleasesStay() {
        let subs = [Sub(id: "11111", url: "https://one.example.org/11111", lang: "en", addon: "A"),
                    Sub(id: "22222", url: "https://one.example.org/22222", lang: "en", addon: "A"),
                    Sub(id: "c", url: "https://two.example.org/c.srt", lang: "en", addon: "B", label: "Other.Release.720p")]
        XCTAssertEqual(unique(subs).count, 3)
    }

    func testShortNumbersAreNotFileIDs() {
        // "1" and "2" from two add-ons are not the same file.
        let subs = [Sub(id: "1", url: "https://one.example.org/s/1", lang: "en", addon: "A"),
                    Sub(id: "1", url: "https://two.example.org/s/1", lang: "en", addon: "B")]
        XCTAssertEqual(unique(subs).count, 2)
    }

    func testEnglishOnlyStillAppliesBeforeDedupe() {
        let subs = [Sub(id: "33333", url: "https://one.example.org/33333", lang: "spa", addon: "A"),
                    Sub(id: "44444", url: "https://one.example.org/44444", lang: "eng", addon: "A")]
        let english = EnglishSubtitles.filter(subs) { $0.lang }
        XCTAssertEqual(unique(english).map(\.id), ["44444"])
    }
}

final class LogRedactionTests: XCTestCase {
    // Fake values shaped like the real ones.
    let uuid = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
    let blob = "eyJmYWtlIjoiY29uZmlnIiwia2V5IjoiMDAwMDAwMDAwMDAwMDAwMDAwMDAifQ"
    let debrid = "RkFLRURFQlJJREtFWTEyMzQ1Njc4OTBBQkNERUZHSA"

    func testAIOStreamsPathsWithAndWithoutHost() {
        for line in [
            "open https://aio.example.org/stremio/\(uuid)/\(blob)/stream/movie/tt0000001.json",
            "open aio.example.org/stremio/\(uuid)/\(blob)/manifest.json",
            "GET /stremio/\(uuid)/\(blob)/stream/series/tt0000001:1:2.json"
        ] {
            let out = PlaybackLog.redact(line)
            XCTAssertFalse(out.contains(uuid), out)
            XCTAssertFalse(out.contains(blob), out)
            XCTAssertTrue(out.hasPrefix("open ") || out.hasPrefix("GET "), out)
        }
    }

    func testDebridKeyInAThirdPartyPathSegment() {
        let line = "resolve cdn.example.net/resolve/realdebrid/\(debrid)/abc/1/file.mkv"
        XCTAssertFalse(PlaybackLog.redact(line).contains(debrid))
        // Even as a bare token in the middle of text.
        XCTAssertFalse(PlaybackLog.redact("segment \(debrid) refused").contains(debrid))
    }

    func testLocationHeaders() {
        for line in ["Location: https://cdn.example.net/x/\(debrid)", "location=/stremio/\(uuid)/x",
                     #"{"Location":"cdn.example.net/dl/abc"}"#] {
            let out = PlaybackLog.redact(line)
            XCTAssertTrue(out.contains("Location: [URL]"), out)
            XCTAssertFalse(out.contains("cdn.example.net"), out)
        }
    }

    func testLongQueryValues() {
        let out = PlaybackLog.redact("probe ?file=abc&sig=\(String(repeating: "Zz", count: 20))&n=1")
        XCTAssertFalse(out.contains("ZzZz"), out)
        XCTAssertTrue(out.contains("[redacted]"), out)
    }

    func testOrdinaryDiagnosticsStayReadable() {
        for line in [
            "[seek] #3 from=1200 target=1500 ms=840 route=proxy",
            "[cache] serve start=512MB hit firstByteMs=4 waitedForNetwork=no seek=#3",
            "[decision] audio TrueHD Atmos 7.1 kept engine pick",
            "Movie.2019.2160p.REMUX.DV.HEVC.TrueHD.Atmos-GROUP",
            "The_Extraordinarily_Long_Release_Name_Without_Any_Digits"
        ] {
            XCTAssertEqual(PlaybackLog.redact(line), line)
        }
    }

    func testFragmentsForEngineRegistration() {
        let url = "https://aio.example.org/stremio/\(uuid)/\(blob)/stream/movie/tt0000001.json?key=\(debrid)"
        let parts = LogSecrets.fragments(of: url)
        XCTAssertTrue(parts.contains(url))
        XCTAssertTrue(parts.contains(uuid))
        XCTAssertTrue(parts.contains(blob))
        XCTAssertTrue(parts.contains(debrid))
        XCTAssertTrue(parts.contains { $0.hasPrefix("/stremio/") }, "the path alone, as an engine might print it")
        XCTAssertFalse(parts.contains("stream"))
        XCTAssertFalse(parts.contains("movie"))
        XCTAssertTrue(parts.allSatisfy { $0.count >= 8 })
    }

    func testFragmentsOfAThirdPartyDebridPath() {
        let url = "https://addon.example.com/\(debrid)/resolve/realdebrid/abc/1/0/file.mkv"
        XCTAssertTrue(LogSecrets.fragments(of: url).contains(debrid))
        XCTAssertEqual(LogSecrets.fragments(of: "short"), [])
    }
}

final class EpisodeNumberingTests: XCTestCase {
    private func day(_ text: String) -> Date {
        let f = ISO8601DateFormatter()
        return f.date(from: text + "T00:00:00Z")!
    }

    // Shaped like The Office S7: a double episode numbered differently on
    // each side. Titles and dates are illustrative.
    private var cinemeta: [EpisodeNumbering.Episode] {
        [
            .init(id: "tt0000100:7:10", season: 7, episode: 10, released: day("2010-12-03"), title: "China"),
            .init(id: "tt0000100:7:11", season: 7, episode: 11, released: day("2010-12-10"), title: "Classy Christmas (1)"),
            .init(id: "tt0000100:7:12", season: 7, episode: 12, released: day("2010-12-10"), title: "Classy Christmas (2)"),
            .init(id: "tt0000100:7:13", season: 7, episode: 13, released: day("2011-01-21"), title: "Ultimatum")
        ]
    }

    func testMatchesByTitleAndDateNotByNumber() {
        // TMDB numbers "Ultimatum" as 12.
        let tmdb = EpisodeNumbering.Episode(id: "tmdb:2316:7:12", season: 7, episode: 12,
                                            released: day("2011-01-20"), title: "Ultimatum")
        XCTAssertEqual(EpisodeNumbering.metaVideoID(for: tmdb, in: cinemeta), "tt0000100:7:13")
    }

    func testAmbiguousSameDayWithoutATitleMatchIsNotGuessed() {
        let tmdb = EpisodeNumbering.Episode(id: "tmdb:2316:7:11", season: 7, episode: 11,
                                            released: day("2010-12-09"), title: "Classy Christmas")
        XCTAssertNil(EpisodeNumbering.metaVideoID(for: tmdb, in: cinemeta), "two candidates that day: keep the tmdb id")
    }

    func testSingleSameDayEpisodeMatchesEvenWithADifferentTitle() {
        let tmdb = EpisodeNumbering.Episode(id: "tmdb:2316:7:10", season: 7, episode: 10,
                                            released: day("2010-12-02"), title: "China!")
        XCTAssertEqual(EpisodeNumbering.metaVideoID(for: tmdb, in: cinemeta), "tt0000100:7:10")
    }

    func testNothingToGoOnMeansNoMatch() {
        let tmdb = EpisodeNumbering.Episode(id: "tmdb:2316:7:14", season: 7, episode: 14, released: nil, title: "Episode 14")
        XCTAssertNil(EpisodeNumbering.metaVideoID(for: tmdb, in: cinemeta))
        XCTAssertTrue(EpisodeNumbering.isTMDBNumbered("tmdb:2316:7:14"))
        XCTAssertFalse(EpisodeNumbering.isTMDBNumbered("tt0000100:7:13"))
    }
}
