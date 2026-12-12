import XCTest
@testable import GlassCore

final class EnglishSubtitlesTests: XCTestCase {
    func testAcceptsEnglishCodesAndLabels() {
        for tag in ["en", "EN", "eng", "Eng", "english", "English", " en "] {
            XCTAssertTrue(EnglishSubtitles.isEnglish(tag), tag)
        }
        XCTAssertTrue(EnglishSubtitles.isEnglish("en-US"))
        XCTAssertTrue(EnglishSubtitles.isEnglish("en_GB"))
        XCTAssertTrue(EnglishSubtitles.isEnglish("eng-US"))
        XCTAssertTrue(EnglishSubtitles.isEnglish("English (SDH)"))
        XCTAssertTrue(EnglishSubtitles.isEnglish("English [CC]"))
    }

    func testRejectsOtherLanguagesAndUnknown() {
        for tag in ["es", "spa", "fr", "fra", "de", "pt-BR", "pb", "ja", "zh", "chi", "und", "unknown", "", "  ", "Bengali", "French"] as [String?] {
            XCTAssertFalse(EnglishSubtitles.isEnglish(tag), String(describing: tag))
        }
        XCTAssertFalse(EnglishSubtitles.isEnglish(nil))
    }

    func testFilterKeepsEnglishTracksOnly() {
        let tracks = [
            (id: "1", lang: "eng"),
            (id: "2", lang: "es"),
            (id: "3", lang: "en-US"),
            (id: "4", lang: "fr"),
            (id: "5", lang: "English"),
            (id: "6", lang: "pt-BR"),
        ]
        let kept = EnglishSubtitles.filter(tracks) { $0.lang }.map(\.id)
        XCTAssertEqual(kept, ["1", "3", "5"])
    }
}
