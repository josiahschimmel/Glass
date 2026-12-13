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
        let line = message.replacingOccurrences(of: #"\/"#, with: "/")
        let range = NSRange(line.startIndex..., in: line)
        let clean = urls.stringByReplacingMatches(in: line, range: range, withTemplate: "[URL]")
        let scrubbed = secrets.stringByReplacingMatches(in: clean, range: NSRange(clean.startIndex..., in: clean),
                                                       withTemplate: "[credential]")
        return scrubbed.components(separatedBy: .newlines).joined(separator: " ")
    }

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
