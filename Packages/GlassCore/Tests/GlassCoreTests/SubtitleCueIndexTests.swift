import XCTest
@testable import GlassCore

final class SubtitleCueIndexTests: XCTestCase {
    private func linear(_ cues: [(start: Double, end: Double)], _ t: Double) -> [Int] {
        cues.indices.filter { cues[$0].start <= t && t < cues[$0].end }
    }

    func testGapsAndBoundaries() {
        let cues: [(start: Double, end: Double)] = [(1, 2), (3, 4), (6, 8)]
        let index = SubtitleCueIndex(cues: cues)
        XCTAssertEqual(index.active(at: 0.5), [])      // before the first cue
        XCTAssertEqual(index.active(at: 1), [0])       // first cue, start inclusive
        XCTAssertEqual(index.active(at: 2), [])        // end exclusive
        XCTAssertEqual(index.active(at: 2.5), [])      // gap
        XCTAssertEqual(index.active(at: 3.5), [1])
        XCTAssertEqual(index.active(at: 7.99), [2])    // last cue
        XCTAssertEqual(index.active(at: 8), [])
        XCTAssertEqual(index.active(at: 100), [])      // after the last cue
    }

    func testOverlappingCuesKeepFileOrder() {
        // A long cue under short ones, listed out of start order in the file.
        let cues: [(start: Double, end: Double)] = [(10, 12), (0, 30), (11, 13), (5, 6)]
        let index = SubtitleCueIndex(cues: cues)
        XCTAssertEqual(index.active(at: 11.5), [0, 1, 2])
        XCTAssertEqual(index.active(at: 5.5), [1, 3])
        XCTAssertEqual(index.active(at: 20), [1])
        XCTAssertEqual(index.active(at: 12.5), [1, 2])
    }

    func testSeekingBackwardAndForwardMatchesLinear() {
        var cues: [(start: Double, end: Double)] = []
        var t = 0.0
        for i in 0..<400 {
            let length = Double(i % 7) * 0.4 + 0.8
            cues.append((t, t + length))
            if i % 25 == 0 { cues.append((t, t + 40)) }   // long overlapping cue
            t += Double(i % 5) * 0.3 + 0.9
        }
        let index = SubtitleCueIndex(cues: cues)
        let times: [Double] = [500, 3, 250.2, 0, 120.7, 119.9, 999, 61.05, 61.05, -4]
        for time in times { XCTAssertEqual(index.active(at: time), linear(cues, time), "t=\(time)") }
        var x = 0.0
        while x < t + 50 {
            XCTAssertEqual(index.active(at: x), linear(cues, x), "t=\(x)")
            x += 0.37
        }
    }

    func testEmptyAndSameStart() {
        XCTAssertEqual(SubtitleCueIndex(cues: []).active(at: 1), [])
        let cues: [(start: Double, end: Double)] = [(2, 3), (2, 5), (2, 2.5)]
        let index = SubtitleCueIndex(cues: cues)
        XCTAssertEqual(index.active(at: 2), [0, 1, 2])
        XCTAssertEqual(index.active(at: 2.7), [0, 1])
        XCTAssertEqual(index.active(at: 4), [1])
        XCTAssertEqual(index.active(at: .nan), [])
    }
}
