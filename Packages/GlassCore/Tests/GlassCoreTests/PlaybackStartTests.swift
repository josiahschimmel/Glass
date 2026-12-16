import XCTest
@testable import GlassCore

final class ChapterNamesTests: XCTestCase {
    func testOrdinaryChapterNamesAreNotCredits() {
        for title in ["The Locked Door", "Edward", "Endgame", "Legend of the Fall", "Chapter 12",
                      "The Ending of Summer", "Weekend", "Bedtime", "Opening Credits", "Post-Credits Scene",
                      "Mid-credits scene", "After Credits", "", "Ed's Return"] {
            XCTAssertFalse(ChapterNames.isCredits(title), title)
        }
    }

    func testGenuineCreditNamesAre() {
        for title in ["Credits", "End Credits", "Closing Credits", "Ending", "Ending Theme", "ED", "ED 2",
                      "ED1", "NCED", "Outro", "End", "The End", "Main Credits", "Outro: Song Title",
                      "Credits 01", "END CREDITS"] {
            XCTAssertTrue(ChapterNames.isCredits(title), title)
        }
    }
}

final class SubtitleTextDecoderTests: XCTestCase {
    private let srt = "1\n00:00:01,000 --> 00:00:02,000\nHéllo\n"

    func testUTF16LittleEndianWithBOM() {
        let data = Data([0xFF, 0xFE]) + srt.data(using: .utf16LittleEndian)!
        XCTAssertEqual(SubtitleTextDecoder.decode(data), srt)
    }

    func testUTF16BigEndianWithBOM() {
        let data = Data([0xFE, 0xFF]) + srt.data(using: .utf16BigEndian)!
        XCTAssertEqual(SubtitleTextDecoder.decode(data), srt)
    }

    func testUTF16WithoutBOM() {
        XCTAssertEqual(SubtitleTextDecoder.decode(srt.data(using: .utf16LittleEndian)!), srt)
        XCTAssertEqual(SubtitleTextDecoder.decode(srt.data(using: .utf16BigEndian)!), srt)
    }

    func testUTF8WithAndWithoutBOM() {
        XCTAssertEqual(SubtitleTextDecoder.decode(Data([0xEF, 0xBB, 0xBF]) + Data(srt.utf8)), srt)
        XCTAssertEqual(SubtitleTextDecoder.decode(Data(srt.utf8)), srt)
    }

    func testLatin1Fallback() {
        XCTAssertEqual(SubtitleTextDecoder.decode(srt.data(using: .isoLatin1)!), srt)
    }
}

final class ByteRangeRequestTests: XCTestCase {
    func testSuffixRangeIsTheTail() {
        let r = ByteRangeRequest.parse("-1048576")
        XCTAssertEqual(r, .suffix(length: 1_048_576))
        let resolved = r!.resolved(total: 10_000_000)
        XCTAssertEqual(resolved.start, 10_000_000 - 1_048_576)
        XCTAssertEqual(resolved.endInclusive, 9_999_999)
    }

    func testSuffixLongerThanFileIsWholeFile() {
        let resolved = ByteRangeRequest.parse("-500")!.resolved(total: 100)
        XCTAssertEqual(resolved.start, 0)
        XCTAssertEqual(resolved.endInclusive, 99)
    }

    func testOpenAndClosedRanges() {
        XCTAssertEqual(ByteRangeRequest.parse("100-"), .from(start: 100, endInclusive: nil))
        XCTAssertEqual(ByteRangeRequest.parse(" 100 - 199 "), .from(start: 100, endInclusive: 199))
        XCTAssertEqual(ByteRangeRequest.parse("0-99, 200-299"), .from(start: 0, endInclusive: 99))
    }

    func testMalformed() {
        XCTAssertNil(ByteRangeRequest.parse("-"))
        XCTAssertNil(ByteRangeRequest.parse("-0"))
        XCTAssertNil(ByteRangeRequest.parse("abc-"))
        XCTAssertNil(ByteRangeRequest.parse("200-100"))
        XCTAssertNil(ByteRangeRequest.parse("100"))
    }
}

final class ServeChunkRampTests: XCTestCase {
    func testRampsUpToSteady() {
        let steady = 8 << 20
        XCTAssertEqual(ServeChunkRamp.size(alreadySent: 0, steady: steady), 512 * 1024)
        XCTAssertEqual(ServeChunkRamp.size(alreadySent: 512 * 1024, steady: steady), 2 << 20)
        XCTAssertEqual(ServeChunkRamp.size(alreadySent: Int64(512 * 1024 + (2 << 20)), steady: steady), steady)
        XCTAssertEqual(ServeChunkRamp.size(alreadySent: 0, steady: 256 * 1024), 256 * 1024)
    }
}

final class SourceSwitchFailureTests: XCTestCase {
    func testManualPickKeepsCurrentLink() {
        XCTAssertEqual(SourceSwitchFailure.outcome(isManualPick: true), .keepCurrent)
        XCTAssertEqual(SourceSwitchFailure.outcome(isManualPick: false), .failOver)
    }
}

final class AudioAtOpenTests: XCTestCase {
    func testSettingsFirstThenRememberedDeduped() {
        XCTAssertEqual(AudioAtOpen.preferredLanguages(settings: "en", remembered: "ja"), ["en", "ja"])
        XCTAssertEqual(AudioAtOpen.preferredLanguages(settings: "en", remembered: "EN"), ["en"])
        XCTAssertEqual(AudioAtOpen.preferredLanguages(settings: "", remembered: nil), [])
    }

    func testEnginePickInTheAcceptablePoolIsKept() {
        let a1 = Track(id: "a1", codec: "eac3", atmos: false, channels: 6)
        let a2 = Track(id: "a2", codec: "eac3", atmos: false, channels: 6)
        let a3 = Track(id: "a3", codec: "eac3", atmos: false, channels: 6)
        XCTAssertTrue(keeps(a2, in: [a1, a2]))
        XCTAssertFalse(keeps(a3, in: [a1, a2]), "not in the language pool")
        XCTAssertFalse(keeps(nil, in: [a1]))
    }

    // MARK: - Within-language Atmos (item 4)

    struct Track: Equatable {
        var id: String
        var codec: String
        var atmos: Bool
        var channels: Int
        var isDefault = false
    }

    private func rank(_ t: Track) -> AudioTrackRank {
        AudioTrackRank(codec: t.codec, isAtmos: t.atmos, channels: t.channels, isDefault: t.isDefault)
    }

    private func keeps(_ selected: Track?, in pool: [Track]) -> Bool {
        AudioAtOpen.keepsEnginePick(selected: selected, pool: pool, id: { $0.id }, rank: rank)
    }

    func testAC3FirstUpgradesToDDPlusAtmos() {
        let ac3 = Track(id: "a1", codec: "ac3", atmos: false, channels: 6, isDefault: true)
        let ddpAtmos = Track(id: "a2", codec: "eac3", atmos: true, channels: 6)
        XCTAssertFalse(keeps(ac3, in: [ac3, ddpAtmos]), "the engine opened on AC-3: upgrade")
        var selection = AudioTrackSelection()
        XCTAssertEqual(selection.pick(from: [ac3, ddpAtmos], rank: rank), ddpAtmos)
    }

    func testTrueHDAtmosPickIsKept() {
        let truehd = Track(id: "a1", codec: "truehd", atmos: true, channels: 8)
        let ddpAtmos = Track(id: "a2", codec: "eac3", atmos: true, channels: 6)
        let ac3 = Track(id: "a3", codec: "ac3", atmos: false, channels: 6)
        XCTAssertTrue(keeps(truehd, in: [truehd, ddpAtmos, ac3]))
    }

    func testSameCodecDifferentChannelsIsKept() {
        let ddp51 = Track(id: "a1", codec: "eac3", atmos: false, channels: 6)
        let ddp71 = Track(id: "a2", codec: "eac3", atmos: false, channels: 8, isDefault: true)
        XCTAssertTrue(keeps(ddp51, in: [ddp51, ddp71]), "tier only, not channel tie-breaks")
    }

    func testAManualPickIsNeverOverridden() {
        let ac3 = Track(id: "a1", codec: "ac3", atmos: false, channels: 6)
        let ddpAtmos = Track(id: "a2", codec: "eac3", atmos: true, channels: 6)
        XCTAssertFalse(keeps(ac3, in: [ac3, ddpAtmos]))
        var selection = AudioTrackSelection()
        selection.didSelectManually()
        XCTAssertNil(selection.pick(from: [ac3, ddpAtmos], rank: rank), "the policy finds nothing to select")
    }
}
