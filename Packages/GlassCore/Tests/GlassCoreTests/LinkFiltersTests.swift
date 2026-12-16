import XCTest
@testable import GlassCore

final class LinkFiltersTests: XCTestCase {
    private let mb: Int64 = 1_048_576

    private func passes(_ size: Int64, floor: Int64) -> Bool {
        StreamTraits(allText: "Show S01E01 1080p WEB-DL", name: nil, videoSize: size)
            .passesLinkFilters(isTorrent: false, minimumResolution: nil, hideAV1: false,
                               hdrOnly: false, dolbyVisionOnly: false, cachedOnly: false, minimumSizeBytes: floor)
    }

    // S1
    func testAShortEpisodeIsNoLongerHiddenBySize() {
        let floor = LinkSizeFloor.minimumBytes(runtimeMinutes: 22, isEpisode: true)
        XCTAssertEqual(floor, 44 * mb)
        XCTAssertTrue(passes(180 * mb, floor: floor))
        // A sample file is still hidden.
        XCTAssertFalse(passes(20 * mb, floor: floor))
        // The old flat floor hid it.
        XCTAssertFalse(passes(180 * mb, floor: LinkSizeFloor.defaultBytes))
    }

    func testTheFloorScalesWithRuntimeAndKeepsTheOldCap() {
        XCTAssertEqual(LinkSizeFloor.minimumBytes(runtimeMinutes: 45, isEpisode: true), 90 * mb)
        XCTAssertEqual(LinkSizeFloor.minimumBytes(runtimeMinutes: 10, isEpisode: true), 40 * mb)
        XCTAssertEqual(LinkSizeFloor.minimumBytes(runtimeMinutes: 148, isEpisode: false), LinkSizeFloor.defaultBytes)
        XCTAssertEqual(LinkSizeFloor.minimumBytes(runtimeMinutes: nil, isEpisode: false), LinkSizeFloor.defaultBytes)
        XCTAssertEqual(LinkSizeFloor.minimumBytes(runtimeMinutes: nil, isEpisode: true), 50 * mb)
    }

    func testTheDefaultFloorIsUnchangedForCallersThatPassNone() {
        let traits = StreamTraits(allText: "Movie 1080p", name: nil, videoSize: 200 * mb)
        XCTAssertFalse(traits.passesLinkFilters(isTorrent: false, minimumResolution: nil, hideAV1: false,
                                                hdrOnly: false, dolbyVisionOnly: false, cachedOnly: false))
    }

    func testRuntimeText() {
        XCTAssertEqual(LinkSizeFloor.runtimeMinutes("45 min"), 45)
        XCTAssertEqual(LinkSizeFloor.runtimeMinutes("2h 10min"), 130)
        XCTAssertEqual(LinkSizeFloor.runtimeMinutes("1h"), 60)
        XCTAssertEqual(LinkSizeFloor.runtimeMinutes("1 h 5 m"), 65)
        XCTAssertEqual(LinkSizeFloor.runtimeMinutes("120"), 120)
        XCTAssertNil(LinkSizeFloor.runtimeMinutes(""))
        XCTAssertNil(LinkSizeFloor.runtimeMinutes(nil))
        XCTAssertNil(LinkSizeFloor.runtimeMinutes("N/A"))
    }
}
