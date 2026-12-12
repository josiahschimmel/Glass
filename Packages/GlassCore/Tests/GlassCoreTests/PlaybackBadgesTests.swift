import XCTest
@testable import GlassCore

final class PlaybackBadgesTests: XCTestCase {
    func testTrueHDAtmosMatBed() {
        let labels = PlaybackBadges.labels(PlaybackSignals(
            audioCodec: "truehd", atmos: true, delivery: "bridged"
        ))
        XCTAssertEqual(labels, ["TrueHD Atmos", "Dolby MAT 5.1.2"])
    }

    func testDDPlusAtmosStreamCopy() {
        XCTAssertEqual(
            PlaybackBadges.labels(PlaybackSignals(audioCodec: "eac3", atmos: true, delivery: "streamCopy")),
            ["DD+ Atmos"]
        )
        XCTAssertEqual(
            PlaybackBadges.labels(PlaybackSignals(atmos: true, delivery: "streamCopy")),
            ["DD+ Atmos"]
        )
    }

    func testDolbyVisionProfile81AndHDR10() {
        XCTAssertEqual(
            PlaybackBadges.labels(PlaybackSignals(dynamicRange: "HDR10", isDolbyVision: true, dvProfile: 7, convertedToProfile81: true)),
            ["DV Profile 8.1"]
        )
        XCTAssertEqual(
            PlaybackBadges.labels(PlaybackSignals(isDolbyVision: true, dvProfile: 8)),
            ["DV Profile 8.1"]
        )
        XCTAssertEqual(
            PlaybackBadges.labels(PlaybackSignals(dynamicRange: "HDR10")),
            ["HDR10"]
        )
        XCTAssertEqual(
            PlaybackBadges.labels(PlaybackSignals(dynamicRange: "HDR10+", audioCodec: "truehd", atmos: true, delivery: "bridged")),
            ["HDR10+", "TrueHD Atmos", "Dolby MAT 5.1.2"]
        )
    }

    func testSDRWithoutAtmosHasNoBadge() {
        XCTAssertTrue(PlaybackBadges.labels(PlaybackSignals(dynamicRange: "SDR", audioCodec: "aac")).isEmpty)
    }
}
