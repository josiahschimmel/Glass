import XCTest
import GlassCore

final class SetupProfileTests: XCTestCase {
    private let gb: Int64 = 1_073_741_824

    // The same episode four ways, all cached 4K (fake release names).
    private var fixture: [(name: String, traits: StreamTraits)] {
        [
            ("TrueHD Atmos remux", StreamTraits(allText: "Show.S01E01.2160p.BluRay.REMUX.DV.HDR.TrueHD.Atmos.7.1 ⚡",
                                                name: "RD+", videoSize: 60 * gb)),
            ("DD+ Atmos WEB", StreamTraits(allText: "Show.S01E01.2160p.WEB-DL.DV.HDR.DDP5.1.Atmos ⚡",
                                           name: "RD+", videoSize: 18 * gb)),
            ("DD+ 5.1 WEB", StreamTraits(allText: "Show.S01E01.2160p.WEB-DL.HDR.DDP5.1 ⚡",
                                         name: "RD+", videoSize: 16 * gb)),
            ("AAC 2.0 small", StreamTraits(allText: "Show.S01E01.2160p.WEB-DL.HDR.AAC2.0 ⚡",
                                           name: "RD+", videoSize: 9 * gb))
        ]
    }

    private func order(_ setup: SetupProfile) -> [String] {
        fixture.map { ($0.name, $0.traits.sourceScore(isLowPower: false, setup: setup)) }
            .sorted { $0.1 > $1.1 }.map(\.0)
    }

    private func profile(_ audio: AudioTier) -> SetupProfile {
        SetupProfile(audio: audio, supportsDolbyVision: true, supportsHDR: true)
    }

    func testAtmosIsTodaysOrder() {
        for item in fixture {
            XCTAssertEqual(item.traits.sourceScore(isLowPower: false, setup: profile(.atmos)),
                           item.traits.sourceScore(isLowPower: false), item.name)
        }
        XCTAssertEqual(order(profile(.atmos)), ["TrueHD Atmos remux", "DD+ Atmos WEB", "DD+ 5.1 WEB", "AAC 2.0 small"])
    }

    func testSurroundDropsTheAtmosBonusButKeepsMultichannelAboveStereo() {
        let o = order(profile(.surround))
        XCTAssertEqual(o.first, "TrueHD Atmos remux")
        XCTAssertEqual(o.last, "AAC 2.0 small")
        let atmosWeb = fixture[1].traits, plainWeb = fixture[2].traits
        XCTAssertEqual(atmosWeb.surroundAudioScore, plainWeb.surroundAudioScore, "no Atmos bonus")
        XCTAssertGreaterThan(plainWeb.surroundAudioScore, fixture[3].traits.surroundAudioScore)
    }

    func testStereoPrefersTheSmallerFileWithinTheResolution() {
        // Same video, same release type: the smaller AAC file now leads the
        // DD+ 5.1 one (it trails it under Atmos). Resolution, release type
        // and Dolby Vision still count, so the remux stays first.
        let atmos = order(profile(.atmos)), stereo = order(profile(.stereo))
        XCTAssertGreaterThan(atmos.firstIndex(of: "AAC 2.0 small")!, atmos.firstIndex(of: "DD+ 5.1 WEB")!)
        XCTAssertLessThan(stereo.firstIndex(of: "AAC 2.0 small")!, stereo.firstIndex(of: "DD+ 5.1 WEB")!)
        XCTAssertEqual(stereo.first, "TrueHD Atmos remux")
        XCTAssertEqual(fixture[0].traits.sourceScore(isLowPower: false, setup: profile(.stereo))
                       - fixture[3].traits.sourceScore(isLowPower: false, setup: profile(.stereo)),
                       // remux +30 release, DV +35, cap-bounded size: 13 vs 30
                       30 + 35 + 13 - 30)
        // The size bonus is capped at today's 30.
        let floor = StreamTraits(allText: "Show 2160p WEB-DL ⚡", name: "RD+", videoSize: 8 * gb)
        let ceiling = StreamTraits(allText: "Show 2160p WEB-DL ⚡", name: "RD+", videoSize: 70 * gb)
        XCTAssertEqual(floor.sourceScore(isLowPower: false, setup: profile(.stereo))
                       - ceiling.sourceScore(isLowPower: false, setup: profile(.stereo)), 20)
    }

    func testNoDolbyVisionPanelSinksDVOnlyBelowHDR10() {
        let setup = SetupProfile(audio: .atmos, supportsDolbyVision: false, supportsHDR: true)
        let dvOnly = StreamTraits(allText: "Film.2160p.WEB-DL.DV.DDP5.1 ⚡", name: "RD+", videoSize: 15 * gb)
        let hdr10 = StreamTraits(allText: "Film.2160p.WEB-DL.HDR10.DDP5.1 ⚡", name: "RD+", videoSize: 15 * gb)
        let hybrid = StreamTraits(allText: "Film.2160p.WEB-DL.DV.HDR10.DDP5.1 ⚡", name: "RD+", videoSize: 15 * gb)
        XCTAssertGreaterThan(dvOnly.sourceScore(isLowPower: false), hdr10.sourceScore(isLowPower: false), "today")
        XCTAssertGreaterThan(hdr10.sourceScore(isLowPower: false, setup: setup), dvOnly.sourceScore(isLowPower: false, setup: setup))
        XCTAssertEqual(hybrid.sourceScore(isLowPower: false, setup: setup), hdr10.sourceScore(isLowPower: false, setup: setup))
    }

    func testSDRPanelRanksSDRCopiesUp() {
        let setup = SetupProfile(audio: .atmos, supportsDolbyVision: false, supportsHDR: false)
        let sdr = StreamTraits(allText: "Film.2160p.WEB-DL.DDP5.1 ⚡", name: "RD+", videoSize: 15 * gb)
        let hdr = StreamTraits(allText: "Film.2160p.WEB-DL.HDR10.DDP5.1 ⚡", name: "RD+", videoSize: 15 * gb)
        XCTAssertGreaterThan(hdr.sourceScore(isLowPower: false), sdr.sourceScore(isLowPower: false), "today")
        XCTAssertGreaterThan(sdr.sourceScore(isLowPower: false, setup: setup), hdr.sourceScore(isLowPower: false, setup: setup))
    }

    func testAutoMappingFromTheRoute() {
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: true, isHDMI: true, maxChannels: 8), .atmos, "Arc over eARC")
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: false, isHDMI: true, maxChannels: 6), .surround)
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: false, isHDMI: true, maxChannels: 2), .stereo, "TV speakers")
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: false, isHDMI: false, maxChannels: 2), .stereo, "AirPods")
        XCTAssertEqual(SetupProfile.audio(setting: .auto, detected: nil), .atmos, "before the first read: today's order")
        XCTAssertEqual(SetupProfile.audio(setting: .auto, detected: .stereo), .stereo)
        XCTAssertEqual(SetupProfile.audio(setting: .surround, detected: .atmos), .surround)
        XCTAssertEqual(SetupProfile.label(setting: .auto, tier: .atmos), "Auto: Atmos")
        XCTAssertEqual(SetupProfile.label(setting: .stereo, tier: .stereo), "Stereo")
    }

    func testHDMIChannelCountDecidesAuto() {
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: false, isHDMI: true, maxChannels: 32), .atmos,
                       "Sonos Arc over eARC: renderingMode stays notApplicable on HDMI")
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: false, isHDMI: true, maxChannels: 8), .surround, "7.1 LPCM receiver")
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: false, isHDMI: true, maxChannels: 6), .surround, "5.1 receiver")
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: false, isHDMI: true, maxChannels: 2), .stereo, "TV speakers")
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: false, isHDMI: false, maxChannels: 2), .stereo, "AirPods")
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: false, isHDMI: false, maxChannels: 32), .stereo,
                       "only HDMI channel counts are read as Atmos")
        XCTAssertEqual(SetupProfile.detectedAudio(renderingAtmos: true, isHDMI: false, maxChannels: 2), .atmos,
                       "AirPlay Atmos rendering is still a yes")
    }

    func testManualChoiceAlwaysWinsOverTheRoute() {
        let arc = SetupProfile.detectedAudio(renderingAtmos: false, isHDMI: true, maxChannels: 32)
        XCTAssertEqual(SetupProfile.audio(setting: .auto, detected: arc), .atmos)
        XCTAssertEqual(SetupProfile.audio(setting: .stereo, detected: arc), .stereo)
        XCTAssertEqual(SetupProfile.audio(setting: .surround, detected: arc), .surround)
        XCTAssertEqual(SetupProfile.audio(setting: .atmos, detected: .stereo), .atmos)
        XCTAssertEqual(SetupProfile.label(setting: .stereo, tier: .stereo, route: "HDMI, 32 channels"), "Stereo")
    }

    func testAutoLabelSaysWhy() {
        let kind = SetupProfile.routeKind(portTypes: ["HDMIOutput"])
        let summary = SetupProfile.routeSummary(kind: kind, maxChannels: 32)
        XCTAssertEqual(SetupProfile.label(setting: .auto, tier: .atmos, route: summary), "Auto: Atmos (HDMI, 32 channels)")
        XCTAssertEqual(SetupProfile.routeKind(portTypes: ["BluetoothA2DPOutput"]), "Bluetooth")
        XCTAssertEqual(SetupProfile.routeKind(portTypes: ["AirPlay"]), "AirPlay")
        XCTAssertEqual(SetupProfile.routeKind(portTypes: []), "No output")
        XCTAssertEqual(SetupProfile.routeSummary(kind: "Bluetooth", maxChannels: 2), "Bluetooth, 2 channels")
    }

    func testAMissingSettingDecodesAsAuto() throws {
        struct Settings: Codable { var audioSystem: AudioSystem = .auto }
        XCTAssertEqual(try JSONDecoder().decode(AudioSystem.self, from: Data("\"surround\"".utf8)), .surround)
        XCTAssertEqual(Settings().audioSystem, .auto)
    }
}
