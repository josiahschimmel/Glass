import XCTest
@testable import GlassCore

final class FilterSpeechTests: XCTestCase {
    func testCumulativeProfanityLevels() {
        XCTAssertTrue(FilterSpeech.matchesWord("fuck", level: .strong))
        XCTAssertTrue(FilterSpeech.matchesWord("motherfucker", level: .strong))
        XCTAssertTrue(FilterSpeech.matchesWord("nigger", level: .strong))

        XCTAssertFalse(FilterSpeech.matchesWord("damn", level: .strong))
        XCTAssertFalse(FilterSpeech.matchesWord("hell", level: .strong))
        XCTAssertTrue(FilterSpeech.matchesWord("damn", level: .mild))
        XCTAssertTrue(FilterSpeech.matchesWord("hell", level: .mild))
        XCTAssertTrue(FilterSpeech.matchesWord("damn", level: .religious))

        XCTAssertFalse(FilterSpeech.matchesWord("Jesus", level: .strong))
        XCTAssertFalse(FilterSpeech.matchesWord("Jesus", level: .mild))
        XCTAssertTrue(FilterSpeech.matchesWord("Jesus", level: .religious))
        XCTAssertTrue(FilterSpeech.matchesWord("Christ", level: .religious))
        XCTAssertTrue(FilterSpeech.matchesWord("God", level: .religious))
    }

    func testDisguisedRepeatedSpacedAndMaskedSpellings() {
        for sample in ["FUCKING", "fuuuuck", "sh1t", "f***", "f**k", "f**king", "f—", "a$$hole", "b*tch"] {
            XCTAssertTrue(FilterSpeech.matchesWord(sample, level: .strong), sample)
        }
        let spaced = FilterSpeech.mask("What the f u c k is that?", level: .strong)
        XCTAssertTrue(spaced.matched)
        XCTAssertEqual(spaced.text, "What the **** is that?")

        let bleep = FilterSpeech.mask("He said [bleep] to her.", level: .strong)
        XCTAssertTrue(bleep.matched)
        XCTAssertEqual(bleep.text, "He said **** to her.")

        // Already-masked output must not re-match.
        let again = FilterSpeech.mask(spaced.text, level: .strong)
        XCTAssertFalse(again.matched)
    }

    func testNoFalsePositives() {
        let cleanWords = [
            "class", "assess", "Scunthorpe", "cockpit", "Dickens", "hello",
            "he'll", "F-16", "W-what", "passage", "classic", "shell", "Christian", "butter"
        ]
        for word in cleanWords {
            for level in ProfanityLevel.allCases {
                XCTAssertFalse(FilterSpeech.matchesWord(word, level: level), "\(word) at \(level)")
            }
        }
    }

    func testWordTimingAgreementAndSpeakingSpeedDisagreement() throws {
        // Claude v2 agreement case: 3.0 s, 11 words -> estimates agree -> ~1 s word-only mute.
        let agreeLine = FilterLine(10.0, 13.0, "I told you to shut the damn door before we left")
        let agree = try XCTUnwrap(FilterSpeech.analyze(agreeLine, level: .mild, synced: true))
        XCTAssertFalse(agree.wholeCue)
        XCTAssertEqual(agree.caption.text, "I told you to shut the **** door before we left")
        XCTAssertEqual(agree.windows.count, 1)
        let w = agree.windows[0]
        XCTAssertGreaterThanOrEqual(w.upperBound - w.lowerBound, 0.9)
        XCTAssertLessThanOrEqual(w.upperBound - w.lowerBound, 1.5)
        XCTAssertTrue(w.contains(11.55))

        // Claude v2 disagreement case: 4.0 s linger -> proportion ~3.25 s vs speech-rate ~1.54 s -> whole cue.
        let lingerLine = FilterLine(20.0, 24.0, "Get out of my house, you damn fool")
        let linger = try XCTUnwrap(FilterSpeech.analyze(lingerLine, level: .mild, synced: true))
        XCTAssertTrue(linger.wholeCue)
        XCTAssertEqual(linger.windows, [19.7..<24.25])

        // Summary v2 disagreement case: 4.4 s -> proportion ~1.8 s vs speech-rate ~0.66 s -> whole cue.
        let slowLine = FilterLine(600.0, 604.4, "What the fuck are you doing?")
        let slow = try XCTUnwrap(FilterSpeech.analyze(slowLine, level: .strong, synced: true))
        XCTAssertTrue(slow.wholeCue)
    }

    func testWholeCueFallbackConditions() throws {
        // Short cue (< 2.0 s).
        let short = try XCTUnwrap(FilterSpeech.analyze(FilterLine(5, 6.5, "What the fuck is happening now"), level: .strong, synced: true))
        XCTAssertTrue(short.wholeCue)

        // Fewer than 4 words.
        let few = try XCTUnwrap(FilterSpeech.analyze(FilterLine(5, 8.0, "What the fuck"), level: .strong, synced: true))
        XCTAssertTrue(few.wholeCue)

        // Two speakers.
        let multi = try XCTUnwrap(FilterSpeech.analyze(FilterLine(5, 9.0, "- Did you see that?\n- No fucking way I did"), level: .strong, synced: true))
        XCTAssertTrue(multi.wholeCue)

        // Unconfirmed add-on sync always falls back to whole cue.
        let unsynced = try XCTUnwrap(FilterSpeech.analyze(FilterLine(10, 13.0, "I told you to shut the damn door before we left"), level: .mild, synced: false))
        XCTAssertTrue(unsynced.wholeCue)
    }

    func testSplitWordAcrossConsecutiveCues() {
        let lines = [
            FilterLine(10.0, 11.5, "You are a real mother-"),
            FilterLine(11.6, 13.0, "fucker for doing that"),
            FilterLine(20.0, 21.0, "What the fu-"),
            FilterLine(21.2, 22.2, "ck was that noise")
        ]
        let results = FilterSpeech.analyzeSequence(lines, level: .strong, synced: true)
        XCTAssertTrue(results.contains { $0.caption.start == 20.0 && $0.wholeCue })
        XCTAssertTrue(results.contains { $0.caption.start == 21.2 && $0.wholeCue })
    }

    func testHandMarkedWordTimingFixtureCoverageMeets95Percent() throws {
        // Hand-marked spoken word intervals (start, end) relative to cue start for realistic dialogue.
        struct Sample {
            let line: FilterLine
            let spokenStart: Double
            let spokenEnd: Double
            let level: ProfanityLevel
        }
        let samples: [Sample] = [
            Sample(line: FilterLine(0, 3.0, "I told you to shut the damn door before we left"), spokenStart: 1.45, spokenEnd: 1.75, level: .mild),
            Sample(line: FilterLine(10, 14.0, "Get out of my house, you damn fool"), spokenStart: 11.50, spokenEnd: 11.80, level: .mild),
            Sample(line: FilterLine(20, 24.4, "What the fuck are you doing?"), spokenStart: 20.55, spokenEnd: 20.85, level: .strong),
            Sample(line: FilterLine(30, 32.8, "We need to get the hell out of this building right now"), spokenStart: 31.10, spokenEnd: 31.35, level: .mild),
            Sample(line: FilterLine(40, 42.6, "That was the most bullshit story I ever heard"), spokenStart: 40.95, spokenEnd: 41.35, level: .strong),
            Sample(line: FilterLine(50, 51.4, "Oh shit!"), spokenStart: 50.30, spokenEnd: 50.70, level: .strong),
            Sample(line: FilterLine(60, 63.2, "Tell him I do not give a damn about the contract"), spokenStart: 61.50, spokenEnd: 61.80, level: .mild),
            Sample(line: FilterLine(70, 73.5, "No one here is going to listen to that asshole anymore"), spokenStart: 72.10, spokenEnd: 72.55, level: .strong),
            Sample(line: FilterLine(80, 82.4, "He walked right through the fucking door without knocking"), spokenStart: 81.10, spokenEnd: 81.50, level: .strong),
            Sample(line: FilterLine(90, 93.0, "Wait a second, where the hell did you park the car"), spokenStart: 91.25, spokenEnd: 91.50, level: .mild),
            Sample(line: FilterLine(100, 102.5, "Just stop talking about that crap and drive faster"), spokenStart: 101.20, spokenEnd: 101.55, level: .mild),
            Sample(line: FilterLine(110, 113.0, "You have got to be shitting me with this traffic"), spokenStart: 111.15, spokenEnd: 111.55, level: .strong),
            Sample(line: FilterLine(120, 122.8, "Nobody asked for your goddamn opinion on this matter"), spokenStart: 121.05, spokenEnd: 121.45, level: .mild),
            Sample(line: FilterLine(130, 132.6, "Come on man, this whole plan is completely fucked now"), spokenStart: 131.80, spokenEnd: 132.15, level: .strong),
            Sample(line: FilterLine(140, 143.0, "She looked at him and called him a total bastard"), spokenStart: 142.30, spokenEnd: 142.70, level: .strong),
            Sample(line: FilterLine(150, 152.8, "Why the fuck would anyone leave the keys inside"), spokenStart: 150.40, spokenEnd: 150.70, level: .strong),
            Sample(line: FilterLine(160, 163.0, "Honestly I think we should forget the whole bloody thing"), spokenStart: 162.10, spokenEnd: 162.45, level: .mild),
            Sample(line: FilterLine(170, 173.4, "Grab the bag and run before the crazy bitch wakes up"), spokenStart: 172.00, spokenEnd: 172.35, level: .strong),
            Sample(line: FilterLine(180, 182.8, "Please do not make a fucking scene in front of everyone"), spokenStart: 181.05, spokenEnd: 181.45, level: .strong),
            Sample(line: FilterLine(190, 193.0, "They told us to keep our damn mouths shut until morning"), spokenStart: 191.20, spokenEnd: 191.50, level: .mild)
        ]

        var covered = 0
        for s in samples {
            let result = try XCTUnwrap(FilterSpeech.analyze(s.line, level: s.level, synced: true))
            let hits = result.windows.contains { $0.lowerBound <= s.spokenStart && $0.upperBound >= s.spokenEnd }
            if hits { covered += 1 }
        }
        let ratio = Double(covered) / Double(samples.count)
        XCTAssertGreaterThanOrEqual(ratio, 0.95, "Expected >= 95% coverage, got \(covered)/\(samples.count)")
    }

    func testDoubledLettersDoNotCollapseOntoListedWords() {
        for word in ["good", "goods", "gooood", "Holly", "Shiite"] {
            XCTAssertFalse(FilterSpeech.matchesWord(word, level: .religious), word)
        }
        XCTAssertTrue(FilterSpeech.matchesWord("fuuck", level: .strong))
        XCTAssertFalse(FilterSpeech.mask("Sh- it's ok", level: .strong).matched)
    }

    func testMaskedAndHyphenatedCompounds() {
        for word in ["motherf***er", "bulls**t", "ass-hole"] {
            XCTAssertTrue(FilterSpeech.matchesWord(word, level: .strong), word)
        }
        XCTAssertEqual(FilterSpeech.mask("You ass-hole!", level: .strong).text, "You ****!")
    }

    func testSplitWordMasksTheRestOfBothCues() {
        let speech = FilterSpeech.analyzeSequence([
            FilterLine(1, 2, "Oh shit, what the fu-"),
            FilterLine(2.1, 3, "ck, you bitch")
        ], level: .strong, synced: true)
        XCTAssertEqual(speech.count, 2)
        XCTAssertEqual(speech.first?.caption.text, "Oh ****, what the ****")
        XCTAssertEqual(speech.last?.caption.text.contains("bitch"), false)
        XCTAssertEqual(speech.last?.caption.text.hasPrefix("****"), true)
        XCTAssertTrue(speech.allSatisfy(\.wholeCue))
    }

    func testAnalyzerReusedAcrossGrowingListMatchesFreshAnalysis() {
        let lines = [
            FilterLine(1, 3, "What the hell is this fu-"),
            FilterLine(3.2, 5, "ck doing in here"),
            FilterLine(6, 9, "I told you to shut the damn door before we left"),
            FilterLine(10, 12, "Nothing to see here")
        ]
        var analyzer = FilterAnalyzer()
        for level in [ProfanityLevel.strong, .mild, .strong] {
            for count in 1...lines.count {
                let grown = Array(lines.prefix(count))
                XCTAssertEqual(analyzer.analyze(grown, level: level, synced: true),
                               FilterSpeech.analyzeSequence(grown, level: level, synced: true))
            }
        }
    }

    func testPreRollBeforeZeroCannotCreateAnInvertedWindow() {
        XCTAssertNil(FilterSpeech.analyze(FilterLine(-2, -1, "Shit!"), level: .strong, synced: true))
        XCTAssertTrue(FilterSpeech.analyzeSequence([FilterLine(-3, -2, "fu-"), FilterLine(-2, -1, "ck")],
                                                  level: .strong, synced: true).isEmpty)
    }
}
