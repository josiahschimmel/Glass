import XCTest
import GlassCore

final class UncachedTraitTests: XCTestCase {
    func testCachedTorrentIsNotUncached() {
        let t = StreamTraits(allText: "[RD+] Show S01E01 2160p", name: "AIOStreams RD+")
        XCTAssertFalse(t.isUncached(isTorrent: true))
    }

    func testTorrentWithoutACacheHitIsUncached() {
        let t = StreamTraits(allText: "Show S01E01 2160p", name: "Torrentio")
        XCTAssertTrue(t.isUncached(isTorrent: true))
        XCTAssertFalse(t.isUncached(isTorrent: false), "a plain HTTP link is not judged by cache state")
    }

    func testMarkedDownloadingIsUncachedEvenOverHTTP() {
        let hourglass = StreamTraits(allText: "⏳ Show S01E01 1080p", name: "AIOStreams")
        XCTAssertTrue(hourglass.isUncached(isTorrent: false))
        let download = StreamTraits(allText: "Show S01E01 1080p", name: "[RD download] AIOStreams")
        XCTAssertTrue(download.isUncached(isTorrent: true))
    }
}
