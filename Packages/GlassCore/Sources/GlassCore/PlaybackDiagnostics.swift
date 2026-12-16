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

    public mutating func append(_ message: String) {
        let safe = Self.redact(message)
        lines[next] = String(decoding: safe.utf8.prefix(1024), as: UTF8.self)
        next = (next + 1) % lines.count
        count = min(count + 1, lines.count)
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

/// Called serially by the capture queue. Only sanitized lines ever reach disk.
public struct PlaybackLogArchive {
    private let file: URL
    private let previous: URL
    public static let maxFileBytes = 800 * 1024
    private let marker: URL
    public private(set) var log = PlaybackLog()

    public init(directory: URL) {
        file = directory.appendingPathComponent("glass-playback.log")
        previous = directory.appendingPathComponent("glass-playback.previous.log")
        marker = directory.appendingPathComponent("glass-playback.active")
    }

    public mutating func begin(active: Bool) throws {
        let fm = FileManager.default
        let unclean = fm.fileExists(atPath: marker.path)
        if let input = try? FileHandle(forReadingFrom: file) {
            defer { try? input.close() }
            if let data = try input.read(upToCount: Self.maxFileBytes) {
                try data.write(to: previous, options: .atomic)
                if unclean {
                    for line in String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(PlaybackLog.defaultCapacity) {
                        log.append(String(line))
                    }
                }
            }
        }
        if unclean { log.append("[unclean exit] Previous capture ended while active.") }
        log.append("[capture] Started \(Date())")
        try setActive(active)
        if active { try flush() }
    }

    public func setActive(_ active: Bool) throws {
        if active {
            try Data().write(to: marker, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: marker)
            try flush()
        }
    }

    public mutating func append(_ message: String) { log.append(message) }

    public func flush() throws {
        try Data(log.text.utf8.suffix(Self.maxFileBytes)).write(to: file, options: .atomic)
    }

    public func end(discard: Bool) {
        if discard {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: previous)
        } else {
            try? flush()
        }
        try? FileManager.default.removeItem(at: marker)
    }
}
