import Foundation

/// The LAN response and the on-disk snapshot both use this sanitized, chronological view.
public struct PlaybackLog {
    private var lines: [String]
    private var next = 0
    private var count = 0

    public static let defaultCapacity = 768

    public init(capacity: Int = PlaybackLog.defaultCapacity) {
        lines = Array(repeating: "", count: max(1, capacity))
    }

    /// Returns the stored line: the archive writes exactly this sanitized text to disk.
    @discardableResult
    public mutating func append(_ message: String) -> String {
        let safe = String(decoding: Self.redact(message).utf8.prefix(1024), as: UTF8.self)
        lines[next] = safe
        next = (next + 1) % lines.count
        count = min(count + 1, lines.count)
        return safe
    }

    public var text: String {
        let start = count == lines.count ? next : 0
        return (0..<count).map { lines[(start + $0) % lines.count] }.joined(separator: "\n")
    }

    /// Drop whole URLs, including paths, query strings, escaped JSON and encoded redirects.
    /// Reject oversized lines before parsing so truncation cannot split a credential.
    public static func redact(_ message: String) -> String {
        guard message.utf8.count <= 16_384 else { return "[oversize line omitted]" }
        var line = message.replacingOccurrences(of: #"\/"#, with: "/")
        // A Location header carries the redirect target, scheme or not.
        line = replace(location, in: line, with: "Location: [URL]")
        line = replace(urls, in: line, with: "[URL]")
        // host/path with no scheme ("aio.example.org/stremio/…").
        line = replace(hostPaths, in: line, with: "[URL]")
        // A bare AIOStreams path: /stremio/<uuid>/<config>/stream/…
        line = replace(stremioPaths, in: line, with: "[URL]")
        line = replace(secrets, in: line, with: "[credential]")
        // A long query value, whatever it looks like.
        line = replace(longQueryValues, in: line, with: "$1[redacted]")
        line = redactBlobs(line)
        return line.components(separatedBy: .newlines).joined(separator: " ")
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// A run of 32+ base64/hex/url-safe characters with both a letter and a
    /// digit: an API key, a debrid key in base64, a UUID-keyed config. Long
    /// words without digits (release names) stay readable.
    static func redactBlobs(_ text: String) -> String {
        let ns = text as NSString
        var out = text
        for match in blobs.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let token = ns.substring(with: match.range)
            guard token.contains(where: \.isNumber), token.contains(where: \.isLetter),
                  let range = Range(match.range, in: out) else { continue }
            out.replaceSubrange(range, with: "[redacted]")
        }
        return out
    }

    private static let location = try! NSRegularExpression(
        pattern: #"(?i)\blocation["']?\s*[:=]\s*[^\s,;]+"#)

    private static let hostPaths = try! NSRegularExpression(
        pattern: #"(?i)(?<![\w@/.-])(?:[a-z0-9](?:[a-z0-9-]{0,62})\.)+[a-z]{2,24}(?::\d{1,5})?/[^\s]*"#)

    private static let stremioPaths = try! NSRegularExpression(
        pattern: #"(?i)(?<![\w])/stremio/[^\s]*"#)

    private static let longQueryValues = try! NSRegularExpression(
        pattern: #"([?&;][\w.\-\[\]]{1,64}=)[^&\s#;]{32,}"#)

    private static let blobs = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9+/_%=\-]{32,}"#)

    private static let secrets = try! NSRegularExpression(
        pattern: #"(?i)\b(?:(?:authorization|cookie)["']?\s*[:=][^\r\n]*|(?:bearer|basic)\s+\S+|(?:[\w-]*token|api[-_]?key|password|secret|signature|sessionid)["']?\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\s,;]+))"#)

    private static let urls = try! NSRegularExpression(
        pattern: #"(?i)(?:[a-z][a-z0-9+.-]{0,24}(?::|%(?:25)*3a)(?:/|%(?:25)*2f){2}|magnet:\?)[^\s]*"#)
}

/// A rolling 24 h capture log in hourly segment files. Called serially by the
/// capture queue. Every line passes through `PlaybackLog.append` (redaction and
/// the 1 KB bound) and only that stored, sanitized text is ever written to disk.
public struct PlaybackLogArchive {
    public static let retention: TimeInterval = 24 * 3600
    public static let defaultByteCap = 25 * 1024 * 1024
    public static let launchMarker = "[capture] app launch"
    static let recoveryBytes = 800 * 1024
    private static let maxPending = 8192

    public let directory: URL
    public let byteCap: Int
    private let marker: URL
    private let now: () -> Date
    public private(set) var log = PlaybackLog()
    private var pending: [(segment: String, line: String)] = []
    private var knownBytes = 0
    private var lastSegment: String?

    public init(directory: URL, byteCap: Int = PlaybackLogArchive.defaultByteCap, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.byteCap = max(1024, byteCap)
        self.now = now
        marker = directory.appendingPathComponent("capture.active")
    }

    /// `fresh` (capture switched on in Settings) clears any stored segments; a
    /// relaunch with capture already on keeps them and appends a launch marker.
    public mutating func begin(active: Bool, fresh: Bool) throws {
        let fm = FileManager.default
        if fresh { removeStoredFiles() }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let unclean = fm.fileExists(atPath: marker.path)
        if unclean, let newest = segments().last {
            // The tail is already sanitized on disk; it refills the ring only.
            for line in Self.tail(of: newest, bytes: Self.recoveryBytes).split(separator: "\n").suffix(PlaybackLog.defaultCapacity) {
                log.append(String(line))
            }
        }
        prune()
        if unclean { append("[unclean exit] Previous capture ended while active.") }
        append(fresh ? "[capture] started" : Self.launchMarker)
        try setActive(active)
        try flush()
    }

    public mutating func setActive(_ active: Bool) throws {
        if active {
            try Data().write(to: marker, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: marker)
            try flush()
        }
    }

    /// Lines carry their epoch time first so the reader can drop anything past retention.
    public mutating func append(_ message: String, at time: Date? = nil) {
        let time = time ?? now()
        let stored = log.append("\(time.timeIntervalSince1970) \(message)")
        pending.append((Self.segmentName(for: time), stored))
        if pending.count > Self.maxPending { pending.removeFirst(pending.count - Self.maxPending) }
    }

    /// Appends pending lines to their hour's segment, then enforces age and size.
    public mutating func flush() throws {
        guard !pending.isEmpty else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var index = pending.startIndex
        while index < pending.endIndex {
            let segment = pending[index].segment
            var data = Data()
            while index < pending.endIndex, pending[index].segment == segment {
                data.append(contentsOf: pending[index].line.utf8)
                data.append(0x0A)
                index += 1
            }
            let url = directory.appendingPathComponent(segment)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            knownBytes += data.count
            pending.removeFirst(index - pending.startIndex)
            index = pending.startIndex
            if segment != lastSegment {
                lastSegment = segment
                prune()
            }
        }
        if knownBytes > byteCap { prune() }
    }

    /// Deletes segments whose hour ended before the retention window, then the
    /// oldest segments until the total fits the cap. A single segment over the
    /// cap keeps its newest lines, with 10% headroom so it isn't rewritten every flush.
    public mutating func prune() {
        let fm = FileManager.default
        let cutoff = now().addingTimeInterval(-Self.retention)
        var files: [(url: URL, bytes: Int)] = []
        for url in segments() {
            if let start = Self.hourStart(of: url), start.addingTimeInterval(3600) <= cutoff {
                try? fm.removeItem(at: url)
            } else {
                files.append((url, Self.size(of: url)))
            }
        }
        var total = files.reduce(0) { $0 + $1.bytes }
        while total > byteCap, files.count > 1 {
            try? fm.removeItem(at: files.removeFirst().url)
            total = files.reduce(0) { $0 + $1.bytes }
        }
        if total > byteCap, let only = files.first {
            Self.keepTail(of: only.url, bytes: byteCap - byteCap / 10)
            total = Self.size(of: only.url)
        }
        knownBytes = total
    }

    /// Stored segment files, oldest first.
    public func segments() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("glass-") && $0.hasSuffix(".log") }.sorted()
            .map { directory.appendingPathComponent($0) }
    }

    /// Streams the last 24 h, oldest first, after writing anything pending.
    public mutating func reader(chunkSize: Int = 64 * 1024) -> PlaybackLogReader {
        try? flush()
        prune()
        return PlaybackLogReader(files: segments(), notBefore: now().addingTimeInterval(-Self.retention), chunkSize: chunkSize)
    }

    public mutating func end(discard: Bool) {
        if discard {
            pending.removeAll()
            removeStoredFiles()
        } else {
            try? flush()
        }
        try? FileManager.default.removeItem(at: marker)
    }

    private mutating func removeStoredFiles() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
        knownBytes = 0
        lastSegment = nil
    }

    // MARK: Files

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    static func segmentName(for date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        func pad(_ value: Int?, _ width: Int) -> String {
            let digits = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        return "glass-\(pad(c.year, 4))\(pad(c.month, 2))\(pad(c.day, 2))-\(pad(c.hour, 2)).log"
    }

    static func hourStart(of url: URL) -> Date? {
        let digits = url.deletingPathExtension().lastPathComponent.dropFirst("glass-".count).filter(\.isNumber)
        guard digits.count == 10, let value = Int(digits) else { return nil }
        let c = DateComponents(year: value / 1_000_000, month: value / 10_000 % 100, day: value / 100 % 100, hour: value % 100)
        return calendar.date(from: c)
    }

    private static func size(of url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    private static func tail(of url: URL, bytes: Int) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = Self.size(of: url)
        try? handle.seek(toOffset: UInt64(max(0, size - bytes)))
        let data = (try? handle.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if size > bytes, let newline = text.firstIndex(of: "\n") { text = String(text[text.index(after: newline)...]) }
        return text
    }

    /// Copies the newest whole lines in chunks to a temporary file, then swaps it in.
    private static func keepTail(of url: URL, bytes: Int) {
        let fm = FileManager.default
        let temp = url.appendingPathExtension("trim")
        guard let input = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? input.close() }
        fm.createFile(atPath: temp.path, contents: nil)
        guard let output = try? FileHandle(forWritingTo: temp) else { return }
        try? input.seek(toOffset: UInt64(max(0, size(of: url) - bytes)))
        var atLineStart = false
        while let chunk = try? input.read(upToCount: 64 * 1024), !chunk.isEmpty {
            var data = chunk
            if !atLineStart {
                guard let newline = data.firstIndex(of: 0x0A) else { continue }
                data = data[data.index(after: newline)...]
                atLineStart = true
            }
            try? output.write(contentsOf: data)
        }
        try? output.close()
        try? fm.removeItem(at: url)
        try? fm.moveItem(at: temp, to: url)
    }
}

/// Reads segment files in fixed-size chunks so a 25 MB log is never held in
/// memory. Lines older than `notBefore` (only possible in the oldest hour) are skipped.
public final class PlaybackLogReader {
    private var files: [URL]
    private let cutoff: TimeInterval
    private let chunkSize: Int
    private var handle: FileHandle?
    private var filtering = false
    private var carry = Data()

    init(files: [URL], notBefore: Date, chunkSize: Int) {
        self.files = files
        cutoff = notBefore.timeIntervalSince1970
        self.chunkSize = max(1024, chunkSize)
    }

    deinit { try? handle?.close() }

    /// The next non-empty chunk, or nil once every file has been read.
    public func next() -> Data? {
        while true {
            if handle == nil {
                guard !files.isEmpty else { return nil }
                let url = files.removeFirst()
                guard let opened = try? FileHandle(forReadingFrom: url) else { continue }
                handle = opened
                filtering = (PlaybackLogArchive.hourStart(of: url)?.timeIntervalSince1970 ?? 0) < cutoff
                carry = Data()
            }
            let chunk = (try? handle?.read(upToCount: chunkSize)) ?? nil
            guard let chunk, !chunk.isEmpty else {
                try? handle?.close()
                handle = nil
                let rest = filtering ? keep(carry, final: true) : carry
                carry = Data()
                if !rest.isEmpty { return rest }
                continue
            }
            if !filtering { return chunk }
            carry.append(chunk)
            let out = keep(carry, final: false)
            if !out.isEmpty { return out }
        }
    }

    /// Drops whole lines before the cutoff; once one line is recent enough the
    /// rest of the file is chronological, so filtering stops.
    private func keep(_ data: Data, final: Bool) -> Data {
        var out = Data()
        var start = data.startIndex
        while filtering, start < data.endIndex {
            guard let newline = data[start...].firstIndex(of: 0x0A) else {
                if final { start = data.endIndex }
                break
            }
            let line = data[start..<newline]
            let stamp = line.firstIndex(of: 0x20).flatMap { Double(String(decoding: line[line.startIndex..<$0], as: UTF8.self)) }
            if stamp.map({ $0 >= cutoff }) ?? true {
                filtering = false
                break
            }
            start = data.index(after: newline)
        }
        if filtering {
            carry = Data(data[start...])
            return out
        }
        out.append(data[start...])
        carry = Data()
        return out
    }
}
