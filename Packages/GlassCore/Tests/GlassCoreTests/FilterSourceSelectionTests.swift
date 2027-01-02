import XCTest
@testable import GlassCore

final class FilterSourceSelectionTests: XCTestCase {
    func testPrefersPrimaryThenSecondaryEmbeddedFullDialogue() {
        let embedded = [
            FilterSourceSelection.EmbeddedCandidate(index: 1, language: "en", name: "English Forced", isForced: true, isImage: false),
            FilterSourceSelection.EmbeddedCandidate(index: 2, language: "en", name: "English PGS", isForced: false, isImage: true),
            FilterSourceSelection.EmbeddedCandidate(index: 3, language: "en", name: "English SDH", isForced: false, isImage: false, isHearingImpaired: true),
            FilterSourceSelection.EmbeddedCandidate(index: 4, language: "en", name: "English", isForced: false, isImage: false),
            FilterSourceSelection.EmbeddedCandidate(index: 5, language: "en", name: "Director Commentary", isForced: false, isImage: false, isCommentary: true)
        ]

        // Primary usable English track is reused.
        XCTAssertEqual(
            FilterSourceSelection.choose(embedded: embedded, primaryEmbeddedIndex: 3, displayedAddonURL: nil, addons: [], failedAddonURLs: [], addonsLoaded: true),
            .primaryEmbedded(index: 3)
        )

        // With subtitles off, picks non-SDH full embedded English track via secondary channel.
        XCTAssertEqual(
            FilterSourceSelection.choose(embedded: embedded, primaryEmbeddedIndex: nil, displayedAddonURL: nil, addons: [], failedAddonURLs: [], addonsLoaded: true),
            .secondaryEmbedded(index: 4)
        )

        // If primary is forced or image, still picks full text secondary track.
        XCTAssertEqual(
            FilterSourceSelection.choose(embedded: embedded, primaryEmbeddedIndex: 1, displayedAddonURL: nil, addons: [], failedAddonURLs: [], addonsLoaded: true),
            .secondaryEmbedded(index: 4)
        )
    }

    func testExcludesNativeRenderedSignsAndNonEnglishAndFallsBackToAddon() {
        let embedded = [
            FilterSourceSelection.EmbeddedCandidate(index: 1, language: "es", name: "Spanish", isForced: false, isImage: false),
            FilterSourceSelection.EmbeddedCandidate(index: 2, language: "en", name: "Signs & Songs", isForced: false, isImage: false),
            FilterSourceSelection.EmbeddedCandidate(index: 3, language: "en", name: "English HLS", isForced: false, isImage: false, isNativelyRendered: true)
        ]
        let addons = [
            FilterSourceSelection.AddonCandidate(url: "https://subs.example/1.srt", language: "eng"),
            FilterSourceSelection.AddonCandidate(url: "https://subs.example/2.srt", language: "en")
        ]

        XCTAssertEqual(
            FilterSourceSelection.choose(embedded: embedded, primaryEmbeddedIndex: 3, displayedAddonURL: "https://subs.example/2.srt", addons: addons, failedAddonURLs: [], addonsLoaded: true),
            .displayedAddon(url: "https://subs.example/2.srt")
        )

        XCTAssertEqual(
            FilterSourceSelection.choose(embedded: embedded, primaryEmbeddedIndex: nil, displayedAddonURL: nil, addons: addons, failedAddonURLs: ["https://subs.example/1.srt"], addonsLoaded: true),
            .backgroundAddon(url: "https://subs.example/2.srt")
        )

        XCTAssertEqual(
            FilterSourceSelection.choose(embedded: embedded, primaryEmbeddedIndex: nil, displayedAddonURL: nil, addons: [], failedAddonURLs: [], addonsLoaded: false),
            .pending
        )

        XCTAssertEqual(
            FilterSourceSelection.choose(embedded: embedded, primaryEmbeddedIndex: nil, displayedAddonURL: nil, addons: [], failedAddonURLs: [], addonsLoaded: true),
            .unavailable
        )
    }

    func testPrimaryOnlyClosedCaptionsAndBitmapAliases() {
        XCTAssertTrue(FilterSourceSelection.requiresPrimaryChannel("eia_608"))
        XCTAssertTrue(FilterSourceSelection.requiresPrimaryChannel("CEA_708"))
        XCTAssertFalse(FilterSourceSelection.requiresPrimaryChannel("subrip"))
        for codec in ["PGS", "hdmv_pgs_subtitle", "vobsub", "dvdsub", "dvb_subtitle", "xsub"] {
            XCTAssertTrue(FilterSourceSelection.isBitmap(codec))
        }
        XCTAssertFalse(FilterSourceSelection.isBitmap("webvtt"))
        XCTAssertFalse(FilterSourceSelection.AddonCandidate(url: "bad link", language: "en").isUsableForFilter)
    }
}
