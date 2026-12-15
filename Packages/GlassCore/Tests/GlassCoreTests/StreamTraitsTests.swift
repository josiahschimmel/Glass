import XCTest
import GlassCore

final class StreamTraitsTests: XCTestCase {
    func testExternalOnlyOrBlankInputsHaveNoPlaybackTarget() {
        XCTAssertFalse(StreamTraits.hasPlaybackTarget(url: nil, infoHash: nil, ytId: nil))
        XCTAssertFalse(StreamTraits.hasPlaybackTarget(url: " \n", infoHash: "", ytId: "\t"))
    }

    func testEachInternalResolverInputQualifiesIndependently() {
        XCTAssertTrue(StreamTraits.hasPlaybackTarget(url: "https://example.org/video", infoHash: nil, ytId: nil))
        XCTAssertTrue(StreamTraits.hasPlaybackTarget(url: "", infoHash: "abc123", ytId: nil))
        XCTAssertTrue(StreamTraits.hasPlaybackTarget(url: nil, infoHash: nil, ytId: "video-id"))
    }

    func testPreviewMatchesStableSortAcrossTiesAndLateArrivals() {
        struct Link: Equatable { let id: Int; let score: Int }
        let links = [3, 3, 2, 3, 3, 4, -1, 4, 4, 4].enumerated().map { Link(id: $0.offset, score: $0.element) }
        for count in 0...links.count {
            let batch = Array(links.prefix(count))
            let expected = batch.sorted { $0.score > $1.score }.prefix(3)
            XCTAssertEqual(SourceRanking(score: \Link.score).preview(batch), Array(expected))
        }
    }

    // Expected values from the pre-extraction rules, with the audio part
    // re-tuned to AudioTrackRank's order (TrueHD Atmos first).
    func testCachedTrueHDRemux() {
        let t = StreamTraits(allText: "[RD+]\nMovie.2160p.REMUX.DV.HEVC.TrueHD.Atmos\n💾 45 GiB 👤 0", name: "[RD+]")
        XCTAssertEqual(t.resolution, "2160p")
        XCTAssertEqual(t.resolutionTag, "4K")
        XCTAssertEqual(t.debridShort, "RD")
        XCTAssertTrue(t.isCached)
        XCTAssertTrue(t.hasTrueHD)
        XCTAssertTrue(t.hasAtmos)
        XCTAssertTrue(t.isDolbyVision)
        XCTAssertTrue(t.isHDR)
        XCTAssertEqual(t.sourceScore(isLowPower: false), 1310)
        XCTAssertEqual(t.sourceScore(isLowPower: true), 1150)
    }

    func testInterlacedDDPWithDecimalCommaAndUnicode() {
        let t = StreamTraits(allText: "[PM download]\n1080i WEB-DL DD+ Atmos HDR10+ AV1 💾 2,5 GB 👤 20",
                             name: "[PM download]")
        XCTAssertEqual(t.resolution, "1080p")
        XCTAssertEqual(t.resolutionTag, "1080i")
        XCTAssertEqual(t.debridShort, "PM")
        XCTAssertTrue(t.isMarkedUncached)
        XCTAssertFalse(t.isCached)
        XCTAssertTrue(t.hasDDP)
        XCTAssertTrue(t.hasAtmos)
        XCTAssertFalse(t.hasTrueHD)
        XCTAssertFalse(t.isDolbyVision)
        XCTAssertTrue(t.isHDR10Plus)
        XCTAssertEqual(t.sizeBytes, 2_684_354_560)
        XCTAssertEqual(t.seeders, 20)
        XCTAssertEqual(t.sourceScore(isLowPower: false), 70)
        XCTAssertEqual(t.sourceScore(isLowPower: true), -80)
    }

    func testWrappedResolutionAndFilenameSizeOverride() {
        let t = StreamTraits(allText: "Atmosphere.72-\n0p.x264.WEBRip.DTS-HD 50 GB 👤5", name: nil,
                             videoSize: 1_342_177_280)
        XCTAssertEqual(t.sizeBytes, 1_342_177_280)
        XCTAssertFalse(t.hasAtmos)
        XCTAssertTrue(t.hasDTS)
        XCTAssertEqual(t.resolution, "720p")
        XCTAssertEqual(t.resolutionTag, "720p")
        XCTAssertEqual(t.sourceScore(isLowPower: false), 150)
        XCTAssertEqual(t.sourceScore(isLowPower: true), 175)
    }

    func testFractionalBytesTruncateBeforeExactConversion() {
        XCTAssertEqual(StreamTraits.byteCount(42.99), 42)
        XCTAssertEqual(StreamTraits(allText: "1.1 MB", name: nil).sizeBytes, 1_153_433)
        XCTAssertEqual(StreamTraits(allText: "Movie-2GB", name: nil).sizeBytes, 2_147_483_648)
        XCTAssertEqual(StreamTraits(allText: "0 GB", name: nil).sizeBytes, 0)
    }

    func testOverflowingAndHugeSizesAreUnknown() {
        // 2^23 TiB is 2^63 bytes, the first value beyond the signed range.
        XCTAssertEqual(StreamTraits(allText: "8388607 TiB", name: nil).sizeBytes, 8_388_607 * Int64(1_099_511_627_776))
        XCTAssertNil(StreamTraits(allText: "8388608 TiB", name: nil).sizeBytes)
        XCTAssertNil(StreamTraits(allText: String(repeating: "9", count: 400) + " TB", name: nil).sizeBytes)
        XCTAssertNil(StreamTraits.byteCount(.greatestFiniteMagnitude))
    }

    func testNonfiniteAndNegativeSizesAreUnknown() {
        for bytes in [Double.infinity, -Double.infinity, Double.nan, -0.1] {
            XCTAssertNil(StreamTraits.byteCount(bytes))
        }
        XCTAssertNil(StreamTraits(allText: "Size: -1 GB", name: nil).sizeBytes)
        XCTAssertNil(StreamTraits(allText: "", name: nil, videoSize: -1).sizeBytes)
    }

    func testUncachedZeroSeedBluRay() {
        let t = StreamTraits(allText: "FHD Blu-ray DoVi H.265 TrueHD 20GB 👤0", name: nil)
        XCTAssertTrue(t.isDolbyVision)
        XCTAssertTrue(t.hasTrueHD)
        XCTAssertFalse(t.hasAtmos)
        XCTAssertEqual(t.sourceScore(isLowPower: false), -50)
        XCTAssertEqual(t.sourceScore(isLowPower: true), -210)
    }

    func testGradingAndReleaseTagHaveIndependentPriority() {
        let cases: [(String, String?, String?)] = [
            ("720p 1440p 1080p", "1440p", "1440p"), ("1080p UHD", "1080p", "1080p"), ("UHD", "2160p", "4K"),
            ("4k", "2160p", "4K"), ("576p", "480p", "576p"), ("SD", "480p", "SD"),
            ("480i", nil, "480i"), ("DVD rip", nil, "480p"), ("", nil, nil)
        ]
        for (text, tier, tag) in cases {
            let t = StreamTraits(allText: text, name: nil)
            XCTAssertEqual(t.resolution, tier, text)
            XCTAssertEqual(t.resolutionTag, tag, text)
        }
    }

    func testProviderAndAudioPrecedence() {
        let t = StreamTraits(allText: "TorBox [RD] 576p CAM E-AC-3 TrueHD DTS", name: "TorBox [RD]")
        XCTAssertEqual(t.debridShort, "RD")
        XCTAssertTrue(t.hasDDP)
        XCTAssertTrue(t.hasTrueHD)
        XCTAssertTrue(t.hasDTS)
        XCTAssertEqual(t.sourceScore(isLowPower: false), -380)
        let plain = StreamTraits(allText: "DVDrip AD Atmosphere", name: nil)
        XCTAssertNil(plain.debridShort)
        XCTAssertFalse(plain.isDolbyVision)
        XCTAssertFalse(plain.hasAtmos)
        XCTAssertEqual(plain.sourceScore(isLowPower: false), 40)
    }

    // S2
    func testExplicit1080pBeatsUHD() {
        let t = StreamTraits(allText: "Movie.2019.1080p.UHD.BluRay.DDP7.1.HDR.x265", name: nil)
        XCTAssertEqual(t.resolution, "1080p")
        XCTAssertEqual(t.resolutionTag, "1080p")
        let hd = StreamTraits(allText: "Movie 720p UHD BluRay", name: nil)
        XCTAssertEqual(hd.resolution, "720p")
    }

    func testUHDAloneAnd2160pStayFourK() {
        XCTAssertEqual(StreamTraits(allText: "Movie.UHD.BluRay.REMUX.HEVC", name: nil).resolutionTag, "4K")
        XCTAssertEqual(StreamTraits(allText: "Movie 2160p UHD BluRay", name: nil).resolution, "2160p")
        XCTAssertEqual(StreamTraits(allText: "Movie 4K 1080p", name: nil).resolutionTag, "4K")
    }

    // MARK: - Audio order matches AudioTrackRank

    private func score(_ audio: String, size: String = "40 GB") -> Int {
        StreamTraits(allText: "Movie.2160p.REMUX.HEVC.\(audio) \(size)", name: nil).sourceScore(isLowPower: false)
    }

    func testAudioOrderFollowsAudioTrackRank() {
        let order = ["TrueHD.Atmos", "DDP5.1.Atmos", "TrueHD.7.1", "DDP5.1", "DTS-HD.MA.7.1", "AAC2.0"]
        let scores = order.map { score($0) }
        for i in 1..<scores.count {
            XCTAssertGreaterThan(scores[i - 1], scores[i], "\(order[i - 1]) should outrank \(order[i])")
        }
    }

    func testTrueHDAtmosNowOutranksDDPlusAtmos() {
        // Before: DD+ +15 and TrueHD +10, so DD+ Atmos won.
        XCTAssertGreaterThan(score("TrueHD.Atmos"), score("DD+.Atmos"))
        XCTAssertGreaterThan(score("TrueHD.Atmos"), score("EAC3.Atmos"))
    }

    func testDTSSitsBelowEAC3AndAboveNothing() {
        XCTAssertGreaterThan(score("EAC3"), score("DTS-X"))
        XCTAssertGreaterThan(score("DTS"), score("AAC"))
        // A release that also carries TrueHD is graded on the TrueHD.
        XCTAssertEqual(score("TrueHD.DTS"), score("TrueHD"))
    }

    func testAudioRankAndSourceScoreAgreeOnTheTopTwo() {
        let trueHD = AudioTrackRank(codec: "truehd", isAtmos: true, channels: 8, isDefault: false)
        let eac3 = AudioTrackRank(codec: "eac3", isAtmos: true, channels: 6, isDefault: false)
        XCTAssertGreaterThan(trueHD, eac3)
        XCTAssertGreaterThan(score("TrueHD.Atmos"), score("DDP.Atmos"))
    }

    // MARK: - 4K size band

    func testRemuxUpToTheAIOStreamsCapIsNotPenalized() {
        let at65 = score("TrueHD.Atmos", size: "65 GB")
        let at40 = score("TrueHD.Atmos", size: "40 GB")
        XCTAssertEqual(at65, at40, "65 GB is inside the 4K band now")
        XCTAssertLessThan(score("TrueHD.Atmos", size: "75 GB"), at40, "past 70 GB is still marked down")
    }

    // MARK: - 1440p

    func testAIOStreams1440PAnd2KAre1440p() {
        for text in ["Movie 1440P WEB-DL", "Movie.1440p.WEB-DL", "Movie 2K WEB-DL", "Movie.2k.HDR"] {
            let t = StreamTraits(allText: text, name: nil)
            XCTAssertEqual(t.resolution, "1440p", text)
            XCTAssertEqual(t.resolutionTag, "1440p", text)
        }
        XCTAssertEqual(StreamTraits.resolutionValue("1440p"), 1440)
    }

    func test1440pSitsBetween1080pAnd4KInFilters() {
        let t = StreamTraits(allText: "Movie 1440P", name: nil)
        XCTAssertTrue(t.passesLinkFilters(isTorrent: false, minimumResolution: "1080p", hideAV1: false,
                                          hdrOnly: false, dolbyVisionOnly: false, cachedOnly: false))
        XCTAssertFalse(t.passesLinkFilters(isTorrent: false, minimumResolution: "2160p", hideAV1: false,
                                           hdrOnly: false, dolbyVisionOnly: false, cachedOnly: false))
    }

    func testNear2KWordsAreNot1440p() {
        for text in ["Movie 2K22 1080p", "Movie.x2k.720p", "Movie 12K"] {
            XCTAssertNotEqual(StreamTraits(allText: text, name: nil).resolution, "1440p", text)
        }
    }

    func testS2StillHoldsAlongside1440p() {
        XCTAssertEqual(StreamTraits(allText: "Movie 1080p UHD BluRay", name: nil).resolution, "1080p")
        XCTAssertEqual(StreamTraits(allText: "Movie 1440p UHD", name: nil).resolution, "1440p")
        XCTAssertEqual(StreamTraits(allText: "Movie UHD BluRay", name: nil).resolution, "2160p")
        XCTAssertEqual(StreamTraits(allText: "Movie 2160p 2K", name: nil).resolution, "2160p")
    }
}
