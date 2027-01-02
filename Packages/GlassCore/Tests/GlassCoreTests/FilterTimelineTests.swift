import XCTest
@testable import GlassCore

final class FilterTimelineTests: XCTestCase {
    func testShortMuteWindowKeepsFullCueCaptionAndHandlesOffsets() throws {
        let line = FilterLine(10.0, 13.0, "I told you to shut the damn door before we left")
        let speech = try XCTUnwrap(FilterSpeech.analyze(line, level: .mild, synced: true))
        XCTAssertFalse(speech.wholeCue)
        let timeline = FilterTimeline(entries: [speech])

        // At 10.2 s: caption is active (full cue), audio is not yet muted.
        XCTAssertFalse(timeline.isMuted(at: 10.2, audioOffset: 0, lead: 0))
        XCTAssertEqual(timeline.activeCaptions(at: 10.2, subtitleDelay: 0, audioOffset: 0).map(\.text),
                       ["I told you to shut the **** door before we left"])

        // Inside the ~1 s mute window around 11.5 s.
        XCTAssertTrue(timeline.isMuted(at: 11.5, audioOffset: 0, lead: 0))

        // Positive audio sync (+1.0 s) shifts mute forward by 1 s.
        XCTAssertFalse(timeline.isMuted(at: 10.5, audioOffset: 1.0, lead: 0))
        XCTAssertTrue(timeline.isMuted(at: 12.5, audioOffset: 1.0, lead: 0))

        // Lead triggers early mute but never early unmute.
        let win = speech.windows[0]
        XCTAssertTrue(timeline.isMuted(at: win.lowerBound - 0.12, audioOffset: 0, lead: 0.15))
        XCTAssertTrue(timeline.isMuted(at: win.upperBound - 0.05, audioOffset: 0, lead: 0.15))
        XCTAssertFalse(timeline.isMuted(at: win.upperBound + 0.01, audioOffset: 0, lead: 0.15))
    }

    func testCaptionStartsWithEarlyMuteEvenWithAudioSync() throws {
        let speech = try XCTUnwrap(FilterSpeech.analyze(FilterLine(10, 11, "Oh shit!"), level: .strong, synced: true))
        let timeline = FilterTimeline(entries: [speech])
        for offset in [-2.0, 0, 2] {
            let time = 9.5 + offset
            XCTAssertTrue(timeline.isMuted(at: time, audioOffset: offset, lead: 0.3))
            XCTAssertEqual(timeline.activeCaptions(at: time, audioOffset: offset, lead: 0.3).map(\.text), ["Oh ****!"])
        }
        XCTAssertTrue(timeline.activeCaptions(at: 9.3, lead: 0.3).isEmpty)
    }

    func testNextBoundaryLookup() throws {
        let s1 = try XCTUnwrap(FilterSpeech.analyze(FilterLine(10, 11.5, "Fuck that"), level: .strong, synced: true))
        let s2 = try XCTUnwrap(FilterSpeech.analyze(FilterLine(20, 21.5, "Shit happens"), level: .strong, synced: true))
        let timeline = FilterTimeline(entries: [s1, s2])

        let firstOn = try XCTUnwrap(timeline.nextBoundary(after: 5.0, audioOffset: 0, lead: 0.15))
        XCTAssertEqual(firstOn, 9.70 - 0.15, accuracy: 0.01)

        let firstOff = try XCTUnwrap(timeline.nextBoundary(after: 10.5, audioOffset: 0, lead: 0.15))
        XCTAssertEqual(firstOff, 11.75, accuracy: 0.01)

        let secondOn = try XCTUnwrap(timeline.nextBoundary(after: 15.0, audioOffset: 0, lead: 0.15))
        XCTAssertEqual(secondOn, 19.70 - 0.15, accuracy: 0.01)

        XCTAssertNil(timeline.nextBoundary(after: 25.0, audioOffset: 0, lead: 0.15))
    }

    func testMatchesLinearReferenceAcrossManyIntervals() {
        var entries: [FilterSpeech] = []
        for i in 0..<40 {
            let start = Double(i) * 5.0
            let w = (start + 0.5)..<(start + 1.8)
            entries.append(FilterSpeech(caption: FilterLine(start, start + 3.0, "Line \(i) ****"), windows: [w], wholeCue: false))
        }
        let timeline = FilterTimeline(entries: entries)
        let allWindows = entries.flatMap(\.windows)

        for step in 0..<400 {
            let t = Double(step) * 0.5
            let expected = allWindows.contains { t + 0.15 >= $0.lowerBound && t < $0.upperBound }
            XCTAssertEqual(timeline.isMuted(at: t, audioOffset: 0, lead: 0.15), expected, "Mismatch at t=\(t)")
        }
    }
}
