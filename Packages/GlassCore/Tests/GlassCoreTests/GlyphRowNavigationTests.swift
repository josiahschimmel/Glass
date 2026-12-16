import XCTest
@testable import GlassCore

final class GlyphRowNavigationTests: XCTestCase {
    private let withNext = ["subtitles", "audio", "speed", "next"]
    private let withoutNext = ["subtitles", "audio", "speed"]

    func testRightAndLeftStepThroughTheRow() {
        XCTAssertEqual(GlyphRowNavigation.target(from: "subtitles", step: 1, in: withNext), "audio")
        XCTAssertEqual(GlyphRowNavigation.target(from: "audio", step: 1, in: withNext), "speed")
        XCTAssertEqual(GlyphRowNavigation.target(from: "speed", step: 1, in: withNext), "next")
        XCTAssertEqual(GlyphRowNavigation.target(from: "next", step: -1, in: withNext), "speed")
        XCTAssertEqual(GlyphRowNavigation.target(from: "audio", step: -1, in: withNext), "subtitles")
    }

    func testEndsStopWithoutWrapping() {
        XCTAssertEqual(GlyphRowNavigation.target(from: "subtitles", step: -1, in: withNext), "subtitles")
        XCTAssertEqual(GlyphRowNavigation.target(from: "next", step: 1, in: withNext), "next")
        XCTAssertEqual(GlyphRowNavigation.target(from: "speed", step: 1, in: withoutNext), "speed")
    }

    func testUnknownStartAndEmptyRow() {
        // "next" gone after the last episode: start from the first glyph.
        XCTAssertEqual(GlyphRowNavigation.target(from: "next", step: 1, in: withoutNext), "audio")
        XCTAssertEqual(GlyphRowNavigation.target(from: nil, step: 1, in: withoutNext), "audio")
        XCTAssertNil(GlyphRowNavigation.target(from: "audio", step: 1, in: []))
    }
}
