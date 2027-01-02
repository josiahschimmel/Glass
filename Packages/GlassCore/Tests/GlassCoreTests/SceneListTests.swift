import XCTest
@testable import GlassCore

final class SceneListTests: XCTestCase {
    private let releaseFile = SceneList(
        titleID: "tt1234567",
        title: "Example Movie",
        duration: 7200,
        filename: "Example.Movie.2025.2160p.REMUX.mkv",
        videoHash: "abc123def456",
        videoSize: 42_000_000_000
    )

    func testParseMCF110AndFilterVisualNudity() throws {
        let mcf = """
        WEBVTT MovieContentFilter 1.1.0

        NOTE
        TITLE Example Movie
        TYPE movie
        IMDB tt1234567
        RELEASE Example.Movie.2025.2160p.REMUX.mkv

        NOTE
        START 00:00:05.000
        END 01:59:50.000

        00:10:00.000 --> 00:10:15.000
        nudity=high # Brief scene

        00:10:16.000 --> 00:10:22.000
        toplessness=medium=video

        00:20:00.000 --> 00:20:05.000
        nudity=low=audio # Dialogue only
        """

        let parsed = try SceneList.parse(mcf, for: releaseFile)
        XCTAssertEqual(parsed.scenes.count, 3)
        XCTAssertTrue(parsed.scenes[0].visual)
        XCTAssertTrue(parsed.scenes[1].visual)
        XCTAssertFalse(parsed.scenes[2].visual)

        // Adjacent visual scenes (10:00–10:15 and 10:16–10:22) merge within 2 s gap.
        let intervals = parsed.visualIntervals(visualLead: 0.5, visualTail: 0.5, mergeGap: 2.0)
        XCTAssertEqual(intervals.count, 1)
        XCTAssertEqual(intervals[0].protectedStart, 599.5, accuracy: 0.01)
        XCTAssertEqual(intervals[0].protectedEnd, 622.5, accuracy: 0.01)
    }

    func testRejectsMismatchedReleaseAndMalformedMCF() {
        let wrongImdb = """
        WEBVTT MovieContentFilter 1.1.0

        NOTE
        TYPE movie
        IMDB tt9999999

        NOTE
        START 00:00:00.000
        END 01:59:00.000

        00:10:00.000 --> 00:10:15.000
        nudity=high
        """
        XCTAssertThrowsError(try SceneList.parse(wrongImdb, for: releaseFile)) { error in
            XCTAssertEqual(error as? SceneList.Invalid, .release)
        }

        let badFormat = "NOT A VALID FILE"
        XCTAssertThrowsError(try SceneList.parse(badFormat, for: releaseFile)) { error in
            XCTAssertEqual(error as? SceneList.Invalid, .format)
        }
    }

    func testGlassJSONRoundTripAndStrictReleaseMatching() throws {
        var list = releaseFile
        list.scenes = [SceneList.Scene(start: 1100, end: 1112.5, category: "nudity")]
        let json = try XCTUnwrap(list.exportJSON())

        let standalone = try XCTUnwrap(SceneList.parseStandaloneJSON(json).first)
        XCTAssertEqual(standalone.scenes.count, 1)
        XCTAssertTrue(standalone.matches(releaseFile))

        let bound = try SceneList.parse(json, for: releaseFile)
        XCTAssertEqual(bound.scenes, list.scenes)

        // Different runtime cut must not match.
        var extendedCut = releaseFile
        extendedCut.duration = 7500
        XCTAssertFalse(standalone.matches(extendedCut))

        // Different filename must not match.
        var otherFile = releaseFile
        otherFile.filename = "Different.Release.mkv"
        XCTAssertFalse(standalone.matches(otherFile))
    }

    func testFlexibleTimeParsingAndFormatting() {
        XCTAssertEqual(SceneList.parseFlexibleTime("1:02:03"), 3723)
        XCTAssertEqual(SceneList.parseFlexibleTime("12:34.5"), 754.5)
        XCTAssertEqual(SceneList.parseFlexibleTime("95"), 95)
        XCTAssertNil(SceneList.parseFlexibleTime("1:75"))
        XCTAssertNil(SceneList.parseFlexibleTime("bad"))
        XCTAssertEqual(SceneList.formatTime(3723), "1:02:03")
        XCTAssertEqual(SceneList.formatTime(754), "12:34")
    }

    func testExportOfEveryListImportsAgain() throws {
        var a = releaseFile
        a.scenes = [SceneList.Scene(start: 10, end: 20)]
        var b = a
        b.titleID = "tt7654321"
        let json = String(decoding: try JSONEncoder().encode([a, b]), as: UTF8.self)
        XCTAssertEqual(try SceneList.parseStandaloneJSON(json), [a, b])
        XCTAssertThrowsError(try SceneList.parseStandaloneJSON("[]"))
    }

    func testMCFForAReleaseWithoutFilenameStillMatchesPlayback() throws {
        let played = SceneList(titleID: "tt1234567", title: "Example Movie", duration: 7200,
                               filename: nil, videoHash: nil, videoSize: nil, release: "Example Movie 2160p")
        let mcf = """
        WEBVTT MovieContentFilter 1.1.0

        NOTE
        RELEASE Some.Other.Label

        NOTE
        START 00:00:05.000
        END 01:59:50.000

        00:10:00.000 --> 00:10:15.000
        nudity=high
        """
        XCTAssertTrue(try SceneList.parse(mcf, for: played).matches(played))
    }

    func testConflictingMCFFilenameIsNotReboundToTheSelectedRelease() {
        let input = """
        WEBVTT MovieContentFilter 1.1.0

        NOTE
        RELEASE Another.Cut.mkv

        NOTE
        START 00:00:00.000
        END 01:59:50.000

        00:10:00.000 --> 00:10:15.000
        nudity=high
        """
        XCTAssertThrowsError(try SceneList.parse(input, for: releaseFile)) {
            XCTAssertEqual($0 as? SceneList.Invalid, .release)
        }
        XCTAssertNil(SceneList.parseFlexibleTime("1::30"))
    }
}
