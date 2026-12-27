import XCTest
import GlassCore

final class CacheFarReadsTests: XCTestCase {
    private let mb = 1_048_576
    private func bytes(_ range: Range<Int>) -> Data { Data(range.map { UInt8($0 % 251) }) }

    func testOnlyAReadPastTheEndOfTheFileBelongsHere() {
        XCTAssertTrue(FarReadMemory.belongs(start: 16_971_211_445, fileEnd: 1_114_112))
        XCTAssertFalse(FarReadMemory.belongs(start: 4_096, fileEnd: 4_096), "it just continues the file")
        XCTAssertFalse(FarReadMemory.belongs(start: 0, fileEnd: 0))
    }

    func testHeldBytesReadBackFromAnywhereInside() {
        var memory = FarReadMemory()
        XCTAssertTrue(memory.hold(bytes(1_000..<2_000), at: 1_000))
        XCTAssertEqual(memory.end(from: 1_000), 2_000)
        XCTAssertEqual(memory.end(from: 1_999), 2_000)
        XCTAssertEqual(memory.end(from: 2_000), 2_000, "the end is not inside")
        XCTAssertEqual(memory.end(from: 999), 999)
        XCTAssertEqual(memory.read(at: 1_500, upTo: 100), bytes(1_500..<1_600))
        XCTAssertEqual(memory.read(at: 1_900, upTo: 4_096), bytes(1_900..<2_000), "never past what is held")
        XCTAssertNil(memory.read(at: 2_000, upTo: 1))
        XCTAssertNil(memory.read(at: 0, upTo: 1))
    }

    func testASliceOfALargerBufferReadsBackCorrectly() {
        var memory = FarReadMemory()
        XCTAssertTrue(memory.hold(bytes(0..<100)[40...], at: 5_040))
        XCTAssertEqual(memory.read(at: 5_050, upTo: 10), bytes(50..<60))
    }

    func testTheLargerIndexReadReplacesTheSmallerOne() {
        var memory = FarReadMemory()
        XCTAssertTrue(memory.hold(bytes(3_000..<4_000), at: 3_000))
        XCTAssertTrue(memory.hold(bytes(1_000..<4_000), at: 1_000))
        XCTAssertEqual(memory.bytes, 3_000)
        XCTAssertTrue(memory.hold(bytes(3_000..<3_500), at: 3_000), "already held")
        XCTAssertEqual(memory.bytes, 3_000)
        XCTAssertEqual(memory.read(at: 3_000, upTo: 500), bytes(3_000..<3_500))
    }

    func testOverlappingReadsUseTheOneThatRunsFurthest() {
        var memory = FarReadMemory()
        XCTAssertTrue(memory.hold(bytes(1_000..<2_000), at: 1_000))
        XCTAssertTrue(memory.hold(bytes(1_500..<3_000), at: 1_500))
        XCTAssertEqual(memory.end(from: 1_600), 3_000)
        XCTAssertEqual(memory.read(at: 1_600, upTo: 1_000), bytes(1_600..<2_600))
    }

    func testAReadThatDoesNotFitChangesNothing() {
        var memory = FarReadMemory()
        XCTAssertTrue(memory.hold(Data(count: 8 * mb), at: 100_000_000))
        XCTAssertTrue(memory.hold(Data(count: 8 * mb), at: 200_000_000))
        XCTAssertFalse(memory.hold(Data(count: 1), at: 300_000_000))
        XCTAssertEqual(memory.bytes, FarReadMemory.capBytes)
        memory.removeAll()
        XCTAssertTrue(memory.hold(Data(count: 1), at: 300_000_000))
        XCTAssertFalse(memory.hold(Data(), at: 1))
    }
}
