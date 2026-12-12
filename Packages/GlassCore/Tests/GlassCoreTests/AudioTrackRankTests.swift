import XCTest
@testable import GlassCore

final class AudioTrackRankTests: XCTestCase {
    private let plain = AudioTrackRank(codec: "truehd", isAtmos: false, channels: 8, isDefault: false)
    private let confirmed = AudioTrackRank(codec: "truehd", isAtmos: true, channels: 8, isDefault: false)
    private let joc = AudioTrackRank(codec: "eac3", isAtmos: true, channels: 6, isDefault: true)

    func testLateTrueHDAtmosOvertakesDDPlusAtmosOnlyOnce() {
        var selection = AudioTrackSelection()
        XCTAssertEqual(selection.pick(from: [plain, joc]) { $0 }, joc)
        XCTAssertNil(selection.pick(from: [plain, joc]) { $0 })
        XCTAssertEqual(selection.pick(from: [confirmed, joc]) { $0 }, confirmed)
        XCTAssertNil(selection.pick(from: [plain, joc]) { $0 })
        XCTAssertNil(selection.pick(from: [confirmed, joc]) { $0 })
    }

    func testManualChoiceBlocksLateUpgrade() {
        var selection = AudioTrackSelection()
        XCTAssertEqual(selection.pick(from: [plain, joc]) { $0 }, joc)
        selection.didSelectManually()
        XCTAssertNil(selection.pick(from: [confirmed, joc]) { $0 })
    }

    func testInitiallyConfirmedTrackNeverTriggersAnotherPick() {
        var selection = AudioTrackSelection()
        XCTAssertEqual(selection.pick(from: [joc, confirmed]) { $0 }, confirmed)
        XCTAssertNil(selection.pick(from: [joc, confirmed]) { $0 })
    }

    func testCodecOrderOutweighsChannelCountAndDefaultFlag() {
        let order = [("truehd", true), ("eac3", true), ("truehd", false), ("eac3", false), ("ac3", false)]
        for (higher, lower) in zip(order, order.dropFirst()) {
            let preferred = AudioTrackRank(codec: higher.0, isAtmos: higher.1, channels: nil, isDefault: false)
            let other = AudioTrackRank(codec: lower.0, isAtmos: lower.1, channels: 12, isDefault: true)
            XCTAssertGreaterThan(preferred, other)
        }
    }

    func testAliasesAndUnknownCodecs() {
        func rank(_ codec: String?) -> AudioTrackRank {
            AudioTrackRank(codec: codec, isAtmos: true, channels: 6, isDefault: false)
        }
        XCTAssertEqual(rank("TrueHD"), rank("truehd"))
        for alias in ["E-AC-3", "EC-3", "ddp"] { XCTAssertEqual(rank(alias), rank("eac3")) }
        XCTAssertLessThan(rank(nil), rank("eac3"))
        XCTAssertLessThan(rank("aac"), rank("eac3"))
    }

    func testChannelsAndDefaultBreakTiesWithinTier() {
        func rank(_ channels: Int, _ flag: Bool) -> AudioTrackRank {
            AudioTrackRank(codec: "truehd", isAtmos: true, channels: channels, isDefault: flag)
        }
        XCTAssertGreaterThan(rank(8, false), rank(6, true))
        XCTAssertGreaterThan(rank(6, true), rank(6, false))
    }
}
