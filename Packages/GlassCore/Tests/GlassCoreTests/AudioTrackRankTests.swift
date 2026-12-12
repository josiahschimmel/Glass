import XCTest
@testable import GlassCore

final class AudioTrackRankTests: XCTestCase {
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
