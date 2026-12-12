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

    func testDecoratedTagsAndEmbeddedFallback() {
        for tag in ["en (SDH)", "eng [Forced]", "en-US.forced", "eng_GB SDH", "English (CC)", "en-Latn-US"] {
            XCTAssertTrue(EnglishSubtitles.isEnglish(tag), tag)
        }
        for tag in ["fr-ENG", "French / English", "English + Spanish", "en / es", "English (French)", "und"] {
            XCTAssertFalse(EnglishSubtitles.isEnglish(tag), tag)
        }
        XCTAssertTrue(EnglishSubtitles.isEnglish(nil, embeddedTitle: "English (Forced)"))
        XCTAssertTrue(EnglishSubtitles.isEnglish("und", embeddedTitle: "EN [SDH]"))
        XCTAssertFalse(EnglishSubtitles.isEnglish("fra", embeddedTitle: "English"))
        XCTAssertFalse(EnglishSubtitles.isEnglish(nil, embeddedTitle: "Forced"))
    }

    func testLateResultsAndExplicitNone() {
        var state = SubtitleSelection()
        let first = state.beginLoad()
        XCTAssertTrue(state.canAutoPick(preferAddon: false))
        XCTAssertFalse(state.canAutoPick(preferAddon: true))
        XCTAssertTrue(state.accept(first))
        XCTAssertTrue(state.canAutoPick(preferAddon: true))

        let reload = state.beginLoad()
        state.didSelect() // The viewer chose None while OpenSubtitles was loading.
        XCTAssertTrue(state.accept(reload))
        XCTAssertFalse(state.canAutoPick(preferAddon: false))
    }

    func testEpisodeChangeAndOverlappingReloads() {
        var state = SubtitleSelection()
        let old = state.beginLoad()
        state.didSelect()
        state.reset()
        let next = state.beginLoad()
        let reload = state.beginLoad()
        XCTAssertFalse(state.accept(old))
        XCTAssertFalse(state.accept(next))
        XCTAssertFalse(state.canAutoPick(preferAddon: true))
        XCTAssertTrue(state.accept(reload))
        XCTAssertTrue(state.canAutoPick(preferAddon: true))
    }
}
