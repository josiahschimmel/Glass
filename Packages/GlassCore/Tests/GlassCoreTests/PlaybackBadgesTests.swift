import XCTest
@testable import GlassCore

final class PlaybackBadgesTests: XCTestCase {
    func testOnlyTrueHDWithALiveRendererGetsDolbySymbol() {
        let bed = PlaybackBadges.audio(codec: "truehd", layout: "7.1", delivery: "bridged", objectLayout: "5.1.2")
        XCTAssertEqual(bed?.text, "TrueHD Atmos · 5.1.2")
        XCTAssertEqual(bed?.isTrueHDAtmos, true)
        XCTAssertEqual(PlaybackBadges.audio(codec: "truehd", layout: "7.1", delivery: "bridged", objectLayout: "7.1.4")?.text,
                       "TrueHD Atmos · 7.1.4", "the experimental Atmos layout")
        for layout in [nil, "9.1.6"] as [String?] {
            let plain = PlaybackBadges.audio(codec: "TrueHD", layout: "7.1", delivery: "bridged",
                                             joc: true, objectLayout: layout)
            XCTAssertEqual(plain?.text, "TrueHD · 7.1")
            XCTAssertEqual(plain?.isTrueHDAtmos, false)
        }
        XCTAssertEqual(PlaybackBadges.audio(codec: "truehd", delivery: "decoded", objectLayout: "5.1.2")?.text, "TrueHD")
        XCTAssertEqual(PlaybackBadges.audio(codec: "dts", delivery: "bridged", objectLayout: "5.1.2")?.text, "DTS")
    }

    func testDDPlusAtmosRequiresJOCAndStreamCopy() {
        let joc = PlaybackBadges.audio(codec: "eac3", layout: "5.1(side)", delivery: "streamCopy", joc: true)
        XCTAssertEqual(joc?.text, "DD+ Atmos")
        XCTAssertEqual(joc?.isTrueHDAtmos, false)
        XCTAssertEqual(PlaybackBadges.audio(codec: "eac3", layout: "5.1", delivery: "bridged", joc: true)?.text, "DD+ · 5.1")
        XCTAssertEqual(PlaybackBadges.audio(codec: "E-AC-3", layout: "5.1(side)", delivery: "streamCopy")?.text, "DD+ · 5.1")
    }

    func testOtherAudioAndMissingDelivery() {
        XCTAssertEqual(PlaybackBadges.audio(codec: "ac3", layout: "5.1", delivery: "streamCopy")?.text, "AC-3 · 5.1")
        XCTAssertEqual(PlaybackBadges.audio(codec: "aac", layout: "stereo", delivery: "streamCopy", joc: true)?.text, "AAC · 2.0")
        XCTAssertEqual(PlaybackBadges.audio(codec: "pcm_s24le", delivery: "decoded")?.text, "PCM")
        XCTAssertEqual(PlaybackBadges.audio(codec: "flac", channels: 8, delivery: "decoded")?.text, "FLAC · 8 ch")
        XCTAssertNil(PlaybackBadges.audio(codec: "truehd", delivery: "droppedNoPipeline", objectLayout: "5.1.2"))
        XCTAssertNil(PlaybackBadges.audio(codec: "", delivery: "streamCopy"))
    }

    func testServedVideoAndProfileCompatibility() {
        let dv = "Dolby Vision"
        XCTAssertEqual(PlaybackBadges.picture(dynamicRange: dv, profile: 7, convertedTo81: true), "DV Profile 8.1")
        XCTAssertEqual(PlaybackBadges.picture(dynamicRange: dv, profile: 8, compatibilityID: 1), "DV Profile 8.1")
        XCTAssertEqual(PlaybackBadges.picture(dynamicRange: dv, profile: 8), "DV Profile 8")
        XCTAssertEqual(PlaybackBadges.picture(dynamicRange: dv, profile: 8, compatibilityID: 4), "DV Profile 8")
        for range in ["HDR10", "HDR10+", "HLG"] {
            XCTAssertEqual(PlaybackBadges.picture(dynamicRange: range, profile: 7), range)
        }
        XCTAssertNil(PlaybackBadges.picture(dynamicRange: "SDR", profile: 8))
    }

    func testAtmosBadgesSplitCodecAndLayoutForTheMark() {
        let bed = PlaybackBadges.audio(codec: "truehd", layout: "7.1", channels: 8, delivery: "bridged", objectLayout: "5.1.2")
        XCTAssertEqual(bed?.codecText, "TrueHD")
        XCTAssertEqual(bed?.layoutText, "5.1.2")
        XCTAssertEqual(bed?.isAtmos, true)
        XCTAssertEqual(bed?.text, "TrueHD Atmos · 5.1.2", "the one-line form stays for the transport and accessibility")

        let joc = PlaybackBadges.audio(codec: "eac3", layout: "5.1", delivery: "streamCopy", joc: true)
        XCTAssertEqual(joc?.codecText, "DD+")
        XCTAssertNil(joc?.layoutText)
        XCTAssertEqual(joc?.isAtmos, true)
    }

    func testPlainBadgesKeepTheirText() {
        let plain = PlaybackBadges.audio(codec: "eac3", layout: "5.1", delivery: "streamCopy")
        XCTAssertEqual(plain?.codecText, "DD+")
        XCTAssertEqual(plain?.layoutText, "5.1")
        XCTAssertEqual(plain?.isAtmos, false)
        XCTAssertEqual(plain?.text, "DD+ · 5.1")
        let pcm = PlaybackBadges.audio(codec: "pcm_s24le", delivery: "decoded")
        XCTAssertNil(pcm?.layoutText)
        XCTAssertEqual(pcm?.text, "PCM")
    }
}
