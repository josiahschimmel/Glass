import XCTest
import GlassCore

final class RearSpeakerTests: XCTestCase {
    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    private func bytes(_ hex: String) -> Data {
        var out = Data()
        var rest = Substring(hex)
        while rest.count >= 2 {
            out.append(UInt8(rest.prefix(2), radix: 16)!)
            rest = rest.dropFirst(2)
        }
        return out
    }

    /// The same strings are checked by tools/rear-speaker-test/tests.cpp, so the
    /// two programs cannot drift apart.
    func testMessagesMatchTheLaptopByteForByte() {
        XCTAssertEqual(hex(RearSpeakerWire.welcome(.wrongCode)), "47525354010200000100000001")
        XCTAssertEqual(hex(RearSpeakerWire.pong(sequence: 7, clientNanos: 1, received: 2, sent: 0x0102030405060708)),
                       "47525354010400001c00000007000000010000000000000002000000000000000807060504030201")
        XCTAssertEqual(hex(RearSpeakerWire.audio(item: 3, sourceTime: 1.5, discontinuity: true, channels: 3,
                                                 samples: [1, -1, 256, 0, 32_767, -32_767])),
                       "475253540105000020000000030000000200000003010000000000000000f83f0100ffff00010000ff7f0180")
        XCTAssertEqual(hex(RearSpeakerWire.timeline(item: 3, hostNanos: 1_000_000_000, sourceTime: 1.5, rate: 1, axisShift: -0.5)),
                       "4752535401060000240000000300000000ca9a3b00000000000000000000f83f000000000000f03f000000000000e0bf")
        XCTAssertEqual(hex(RearSpeakerWire.event(.audioStatus, item: 3, hostNanos: 1, value: 512)),
                       "475253540107000018000000030000000800000001000000000000000000000000008040")
    }

    func testReaderTakesMessagesSplitAnywhere() throws {
        let stream = bytes("4752535401010000070000000130313233343547525354010300000c000000090000000807060504030201")
        for cut in 0...stream.count {
            var reader = RearSpeakerReader()
            var got: [RearSpeakerReader.Message] = []
            for part in [Data(stream.prefix(cut)), Data(stream.dropFirst(cut))] {
                reader.append(part)
                while let message = try reader.next() { got.append(message) }
            }
            XCTAssertEqual(got, [.hello(role: .clock, code: "012345"),
                                 .ping(sequence: 9, clientNanos: 0x0102030405060708)], "cut at \(cut)")
        }
    }

    func testReaderRefusesAnythingElse() {
        let bad: [String] = [
            "48545450010100000700000000303132333435",  // not GRST
            "47525354020100000700000000303132333435",  // another version
            "4752535401010000ffffff7f",                // a huge body
            "47525354010100000700000005303132333435",  // no such role
            "475253540105000000000000",                // a server message
        ]
        for text in bad {
            var reader = RearSpeakerReader()
            reader.append(bytes(text))
            XCTAssertThrowsError(try reader.next(), text)
        }
    }

    func testSamplesClipAndNeverTrap() {
        XCTAssertEqual(RearSpeakerWire.int16(0), 0)
        XCTAssertEqual(RearSpeakerWire.int16(1), 32_767)
        XCTAssertEqual(RearSpeakerWire.int16(-4), -32_767)
        XCTAssertEqual(RearSpeakerWire.int16(.nan), 0)
        XCTAssertEqual(RearSpeakerWire.int16(.infinity), 0)
    }

    func testGateLocksAfterFiveWrongCodes() {
        var gate = RearSpeakerGate(code: "123456")
        for _ in 0..<4 { XCTAssertEqual(gate.check("000000", now: 10), .wrongCode) }
        XCTAssertEqual(gate.check("123456", now: 10), .accepted, "a right code clears the count")
        for _ in 0..<5 { XCTAssertEqual(gate.check("000000", now: 20), .wrongCode) }
        XCTAssertEqual(gate.check("123456", now: 21), .tryLater)
        XCTAssertEqual(gate.check("123456", now: 81), .accepted)
        XCTAssertTrue(RearSpeakerGate.isCode(RearSpeakerGate.makeCode()))
        XCTAssertFalse(RearSpeakerGate.isCode("12345"))
        XCTAssertFalse(RearSpeakerGate.isCode("12345a"))
    }

    func testBudgetDropsInsteadOfGrowing() {
        var budget = RearSpeakerBudget(limit: 100)
        XCTAssertTrue(budget.take(60))
        XCTAssertFalse(budget.take(60))
        XCTAssertEqual(budget.inFlight, 60)
        XCTAssertEqual(budget.takeDropped(), 1)
        XCTAssertEqual(budget.takeDropped(), 0)
        budget.give(60)
        XCTAssertTrue(budget.take(100))
        budget.give(1_000)
        XCTAssertEqual(budget.inFlight, 0)
    }

    func testClockSampleRejectsAHeldUpThread() {
        XCTAssertEqual(RearSpeakerClockSample.host(before: 5, after: 5.0001) ?? 0, 5.00005, accuracy: 1e-9)
        XCTAssertNil(RearSpeakerClockSample.host(before: 5, after: 5.01))
        XCTAssertNil(RearSpeakerClockSample.host(before: 5, after: 4.9))
        XCTAssertEqual(RearSpeakerClockSample.nanos(1.5), 1_500_000_000)
        XCTAssertEqual(RearSpeakerClockSample.nanos(-1), 0)
    }

    func testAtmosLayoutIs512UnlessTheTestIsOnAndSays714() {
        XCTAssertEqual(AtmosLayout(stored: nil, testOn: true), .l512)
        XCTAssertEqual(AtmosLayout(stored: "9.1.6", testOn: true), .l512)
        XCTAssertEqual(AtmosLayout(stored: "7.1.4", testOn: true), .l714)
        XCTAssertEqual(AtmosLayout(stored: "7.1.4", testOn: false), .l512)
    }

    func testBedIsHeldThroughAGapButNotATrackChange() {
        var bed = RearSpeakerBed()
        XCTAssertNil(bed.update(reported: nil, now: 0))
        XCTAssertEqual(bed.update(reported: "5.1.2", now: 1), .l512)
        XCTAssertEqual(bed.update(reported: nil, now: 5), .l512, "a missed report")
        XCTAssertNil(bed.update(reported: nil, now: 6.5))
        XCTAssertEqual(bed.update(reported: "7.1.4", now: 7), .l714)
        bed.trackChanged(now: 8)
        XCTAssertNil(bed.update(reported: nil, now: 8.1), "the old track's bed is gone at once")
        XCTAssertNil(bed.update(reported: "7.1.4", now: 9), "still the old track's report")
        XCTAssertEqual(bed.update(reported: "5.1.2", now: 9.6), .l512)
    }
}
