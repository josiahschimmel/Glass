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
        XCTAssertEqual(hex(RearSpeakerWire.welcome(.wrongCode)), "475253540102000001000000" + "01")
        XCTAssertEqual(hex(RearSpeakerWire.pong(sequence: 7, clientNanos: 1, received: 2, sent: 0x0102030405060708)),
                       "47525354010400001c000000" + "07000000" + "0100000000000000" + "0200000000000000" + "0807060504030201")
        XCTAssertEqual(hex(RearSpeakerWire.audio(item: 3, sourceTime: 1.5, discontinuity: true, channels: 3,
                                                 samples: [1, -1, 256, 0, 32_767, -32_767])),
                       "475253540105000020000000" + "03000000" + "02000000" + "03010000" + "000000000000f83f"
                       + "0100ffff00010000ff7f0180")
        XCTAssertEqual(hex(RearSpeakerWire.timeline(item: 3, hostNanos: 1_000_000_000, sourceTime: 1.5, rate: 1, axisShift: -0.5)),
                       "475253540106000024000000" + "03000000" + "00ca9a3b00000000" + "000000000000f83f"
                       + "000000000000f03f" + "000000000000e0bf")
        XCTAssertEqual(hex(RearSpeakerWire.event(.audioStatus, item: 3, hostNanos: 1, value: 512)),
                       "475253540107000018000000" + "03000000" + "08000000" + "0100000000000000" + "0000000000008040")
    }

    func testReaderTakesMessagesSplitAnywhere() throws {
        let stream = bytes("475253540101000007000000" + "01" + "303132333435"
                           + "47525354010300000c000000" + "09000000" + "0807060504030201")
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
        let bad = ["48545450010100000700000000303132333435",            // not GRST
                   "4752535402010000" + "07000000" + "00303132333435",  // another version
                   "4752535401010000" + "ffffff7f",                     // a huge body
                   "4752535401010000" + "07000000" + "05303132333435",  // no such role
                   "4752535401050000" + "00000000"]                     // a server message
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

    func testAtmosLayoutDefaultsTo512() {
        XCTAssertEqual(AtmosLayout(stored: nil), .l512)
        XCTAssertEqual(AtmosLayout(stored: "9.1.6"), .l512)
        XCTAssertEqual(AtmosLayout(stored: "7.1.4"), .l714)
    }
}
