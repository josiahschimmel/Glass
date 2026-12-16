import XCTest
import GlassCore

final class PlaybackDiagnosticsTests: XCTestCase {
    func testRingWrapsInOrderAndBoundsIndividualLines() {
        var log = PlaybackLog(capacity: 2)
        for text in ["old", "first", "second\r\nline"] { log.append(text) }
        XCTAssertEqual(log.text, "first\nsecond  line")
        log.append(String(repeating: "a", count: 5000))
        XCTAssertEqual(log.text.split(separator: "\n").last?.utf8.count, 1024)
    }

    func testNoURLPathsOrCredentialsInSnapshot() {
        let inputs = [
            "https://user:secret@host/config/manifest.json",
            "http://100.64.0.1:3000/movie%20name?token=secret",
            #"https:\/\/example.org\/secret"#,
            "https%3A%2F%2Fhost%2Fsecret",
            "HTTPS%253a%252f%252fhost%252fsecret",
            "stremio://host/secret/manifest.json", "magnet:?xt=secret"
        ]
        for input in inputs {
            XCTAssertEqual(PlaybackLog.redact("open \(input) done"), "open [URL] done")
        }
        XCTAssertFalse(PlaybackLog.redact(String(repeating: "x", count: 17000) + "secret").contains("secret"))
    }

    func testLooseCredentialsAreRemovedBeforeStorage() {
        var log = PlaybackLog()
        for line in ["Authorization: Bearer abc123", "Cookie: a=abc123; other=abc123",
                     "access_token=abc123", #"{"apiKey":"abc123"}"#, "password: abc123", "Bearer abc123"] {
            log.append(line)
        }
        XCTAssertFalse(log.text.contains("abc123"))
        XCTAssertTrue(log.text.contains("[credential]"))
    }

    private func tempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func readAll(_ archive: inout PlaybackLogArchive, chunkSize: Int = 1024) -> String {
        let reader = archive.reader(chunkSize: chunkSize)
        var data = Data()
        while let chunk = reader.next() { data.append(chunk) }
        return String(decoding: data, as: UTF8.self)
    }

    private func rawDisk(_ dir: URL) throws -> String {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
            .map { String(decoding: try Data(contentsOf: dir.appendingPathComponent($0)), as: UTF8.self) }
            .joined()
    }

    func testForegroundMarkerAndBackgroundFlush() throws {
        let dir = try tempDirectory()
        let marker = dir.appendingPathComponent("capture.active")
        var archive = PlaybackLogArchive(directory: dir)
        try archive.begin(active: false, fresh: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        try archive.setActive(true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        archive.append("last event")
        XCTAssertFalse(try rawDisk(dir).contains("last event"))
        try archive.setActive(false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(try rawDisk(dir).contains("last event\n"))
    }

    func testRelaunchKeepsHistoryWithLaunchMarkersAndFreshStartClears() throws {
        let dir = try tempDirectory()
        var first = PlaybackLogArchive(directory: dir)
        try first.begin(active: true, fresh: true)
        first.append("before relaunch")
        first.end(discard: false)
        var second = PlaybackLogArchive(directory: dir)
        try second.begin(active: true, fresh: false)
        second.append("after relaunch")
        let text = readAll(&second)
        let order = ["[capture] started", "before relaunch", PlaybackLogArchive.launchMarker, "after relaunch"]
            .map { text.range(of: $0)?.lowerBound }
        XCTAssertFalse(order.contains(nil), text)
        XCTAssertEqual(order.compactMap { $0 }, order.compactMap { $0 }.sorted())
        XCTAssertFalse(second.log.text.contains("before relaunch"), "a clean relaunch starts an empty ring")
        second.end(discard: false)
        var fresh = PlaybackLogArchive(directory: dir)
        try fresh.begin(active: true, fresh: true)
        XCTAssertFalse(readAll(&fresh).contains("relaunch"))
    }

    func testUncleanRelaunchRecoversOnlySanitizedEventsAndDisableRemovesFiles() throws {
        let dir = try tempDirectory()
        var first = PlaybackLogArchive(directory: dir)
        try first.begin(active: true, fresh: true)
        first.append("failure https://example.com/secret")
        try first.flush()
        var recovered = PlaybackLogArchive(directory: dir)
        try recovered.begin(active: true, fresh: false)
        XCTAssertTrue(recovered.log.text.contains("failure [URL]"))
        XCTAssertTrue(recovered.log.text.contains("unclean exit"))
        XCTAssertFalse(recovered.log.text.contains("secret"))
        recovered.end(discard: false)
        var clean = PlaybackLogArchive(directory: dir)
        try clean.begin(active: true, fresh: false)
        XCTAssertFalse(clean.log.text.contains("unclean exit"))
        XCTAssertFalse(clean.log.text.contains("failure"))
        clean.end(discard: true)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    func testRedactionHappensBeforeAnythingIsWritten() throws {
        let dir = try tempDirectory()
        var archive = PlaybackLogArchive(directory: dir)
        try archive.begin(active: true, fresh: true)
        archive.append("open https://user:fakepass@aio.example.org/stremio/fake-uuid/stream.json done")
        archive.append("GET aio.example.org/stremio/fakeconfig/manifest.json Authorization: Bearer fake123token")
        archive.append("resolve /stremio/fake-uuid/fakeconfig/stream/movie/tt0000001.json")
        archive.append("key=AbCdEf0123456789AbCdEf0123456789xyz")
        archive.append(String(repeating: "x", count: 17_000) + "fakeoversizesecret")
        try archive.flush()
        let disk = try rawDisk(dir)
        for secret in ["fakepass", "aio.example.org", "fake-uuid", "fakeconfig", "fake123token",
                       "AbCdEf0123456789", "fakeoversizesecret", "tt0000001"] {
            XCTAssertFalse(disk.contains(secret), secret)
        }
        XCTAssertTrue(disk.contains("open [URL] done"))
        XCTAssertTrue(disk.contains("[credential]"))
        XCTAssertTrue(disk.contains("[oversize line omitted]"))
        // Disk holds exactly what the ring holds.
        XCTAssertTrue(disk.hasSuffix(archive.log.text.split(separator: "\n").suffix(5).joined(separator: "\n") + "\n"))
    }

    func testPrunesSegmentsAndLinesOlderThanTwentyFourHours() throws {
        let dir = try tempDirectory()
        let start = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00 UTC
        var clock = start
        var archive = PlaybackLogArchive(directory: dir, now: { clock })
        try archive.begin(active: true, fresh: true)
        archive.append("day-old event", at: start.addingTimeInterval(60))
        archive.append("straddling event", at: start.addingTimeInterval(1800))
        archive.append("recent event", at: start.addingTimeInterval(3 * 3600))
        try archive.flush()
        XCTAssertEqual(archive.segments().count, 2)

        clock = start.addingTimeInterval(24 * 3600 + 900) // 08:15 next day: the 08:00 hour straddles the cutoff
        var text = readAll(&archive, chunkSize: 1024)
        XCTAssertFalse(text.contains("day-old event"))
        XCTAssertTrue(text.contains("straddling event"))
        XCTAssertTrue(text.contains("recent event"))
        XCTAssertEqual(archive.segments().count, 2, "the straddling hour is kept and filtered by line")

        clock = start.addingTimeInterval(25 * 3600) // the first hour has fully aged out
        archive.prune()
        XCTAssertEqual(archive.segments().count, 1)
        text = readAll(&archive)
        XCTAssertFalse(text.contains("straddling event"))
        XCTAssertTrue(text.contains("recent event"))

        clock = start.addingTimeInterval(28 * 3600)
        archive.append("next day")
        try archive.flush()
        XCTAssertEqual(archive.segments().map { $0.lastPathComponent }, ["glass-20270116-12.log"])
    }

    func testSizeCapDropsOldestSegmentsFirst() throws {
        let dir = try tempDirectory()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var clock = start
        let cap = 16 * 1024
        var archive = PlaybackLogArchive(directory: dir, byteCap: cap, now: { clock })
        try archive.begin(active: true, fresh: true)
        let filler = String(repeating: "a", count: 900)
        for hour in 0..<6 {
            clock = start.addingTimeInterval(Double(hour) * 3600)
            for n in 0..<8 { archive.append("hour \(hour) line \(n) \(filler)") }
            try archive.flush()
            let total = archive.segments().reduce(0) { $0 + ((try? Data(contentsOf: $1).count) ?? 0) }
            XCTAssertLessThanOrEqual(total, cap)
        }
        let text = readAll(&archive)
        XCTAssertFalse(text.contains("hour 0 line"))
        XCTAssertTrue(text.contains("hour 5 line 7"))
        XCTAssertEqual(archive.segments().last?.lastPathComponent, "glass-20270115-13.log")

        // One hour alone over the cap keeps its newest whole lines.
        for n in 0..<40 { archive.append("burst \(n) \(filler)") }
        try archive.flush()
        XCTAssertEqual(archive.segments().count, 1)
        let only = try String(decoding: Data(contentsOf: archive.segments()[0]), as: UTF8.self)
        XCTAssertLessThanOrEqual(only.utf8.count, cap)
        XCTAssertTrue(only.hasSuffix("burst 39 \(filler)\n"))
        XCTAssertTrue(only.split(separator: "\n").allSatisfy { $0.hasPrefix("18000") })
    }
}
