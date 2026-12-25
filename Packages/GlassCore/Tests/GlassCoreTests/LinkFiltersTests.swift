import XCTest
@testable import GlassCore

final class LinkFiltersTests: XCTestCase {
    private let mb: Int64 = 1_048_576

    private func passes(_ size: Int64, floor: Int64) -> Bool {
        StreamTraits(allText: "Show S01E01 1080p WEB-DL", name: nil, videoSize: size)
            .passesLinkFilters(isTorrent: false, minimumResolution: nil, hideAV1: false,
                               hdrOnly: false, dolbyVisionOnly: false, cachedOnly: false, minimumSizeBytes: floor)
    }

    func testFlatFloorForMoviesAndEpisodes() {
        for episode in [true, false] {
            for runtime in [nil, 0, 22, 148, Int.max] {
                let floor = LinkSizeFloor.minimumBytes(runtimeMinutes: runtime, isEpisode: episode)
                XCTAssertEqual(floor, 250 * mb)
                XCTAssertFalse(passes(250 * mb - 1, floor: floor))
                XCTAssertTrue(passes(250 * mb, floor: floor))
            }
        }
    }

    func testRuntimeOverflow() {
        XCTAssertNil(LinkSizeFloor.runtimeMinutes("\(Int.max)h"))
        XCTAssertNil(LinkSizeFloor.runtimeMinutes("1h \(Int.max)m"))
        XCTAssertNil(LinkSizeFloor.runtimeMinutes("\(Int.max)0 min"))
        XCTAssertNil(LinkSizeFloor.runtimeMinutes("-5 min"))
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
