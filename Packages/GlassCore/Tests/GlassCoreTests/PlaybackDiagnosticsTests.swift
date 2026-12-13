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

    func testForegroundMarkerAndBoundedRotationAfterBackground() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = dir.appendingPathComponent("glass-playback.active")
        var first = PlaybackLogArchive(directory: dir)
        try first.begin(active: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        try first.setActive(true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        for _ in 0...PlaybackLog.defaultCapacity { first.append(String(repeating: "a", count: 1100)) }
        first.append("last event")
        try first.setActive(false)
        try first.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        var second = PlaybackLogArchive(directory: dir)
        try second.begin(active: true)
        XCTAssertFalse(second.log.text.contains("unclean exit"))
        let previous = try Data(contentsOf: dir.appendingPathComponent("glass-playback.previous.log"))
        XCTAssertLessThanOrEqual(previous.count, PlaybackLogArchive.maxFileBytes)
        XCTAssertTrue(String(decoding: previous, as: UTF8.self).hasSuffix("last event"))
    }

    func testUncleanRelaunchRecoversOnlySanitizedEventsAndDisableRemovesFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var first = PlaybackLogArchive(directory: dir)
        try first.begin(active: true)
        first.append("failure https://example.com/secret")
        try first.flush()
        var recovered = PlaybackLogArchive(directory: dir)
        try recovered.begin(active: true)
        XCTAssertTrue(recovered.log.text.contains("failure [URL]"))
        XCTAssertTrue(recovered.log.text.contains("unclean exit"))
        XCTAssertFalse(recovered.log.text.contains("secret"))
        recovered.end(discard: false)
        var clean = PlaybackLogArchive(directory: dir)
        try clean.begin(active: true)
        XCTAssertFalse(clean.log.text.contains("unclean exit"))
        XCTAssertFalse(clean.log.text.contains("failure"))
        clean.end(discard: true)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
}
