import Foundation

/// Pure SRT and WebVTT parser shared by visible add-on subtitles and the content filter.
public enum SubtitleFileParser {
    private static let tagRegex = try! NSRegularExpression(pattern: #"<[^>]+>|\{\\[^}]*\}"#)

    public static func parse(_ text: String) -> [FilterLine] {
        let body = text
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var result: [FilterLine] = []
        var start: Double?
        var end: Double?
        var lines: [String] = []
        var skippingBlock = false

        func flush() {
            guard let s = start, let e = end, e > s else {
                lines = []
                return
            }
            let cue = stripTags(lines.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cue.isEmpty {
                result.append(FilterLine(s, e, cue))
            }
            lines = []
        }

        for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flush()
                start = nil
                end = nil
                skippingBlock = false
                continue
            }
            if skippingBlock { continue }
            if start == nil && (trimmed.hasPrefix("WEBVTT") || trimmed.hasPrefix("NOTE")
                                || trimmed.hasPrefix("STYLE") || trimmed.hasPrefix("REGION")
                                || trimmed.hasPrefix("X-TIMESTAMP")) {
                if trimmed.hasPrefix("NOTE") || trimmed.hasPrefix("STYLE") || trimmed.hasPrefix("REGION") {
                    skippingBlock = true
                }
                continue
            }
            if let times = parseTimes(in: trimmed) {
                flush()
                start = times.0
                end = times.1
                lines = []
            } else if start != nil {
                lines.append(line)
            }
        }
        flush()
        return result
    }

    private static func parseTimes(in line: String) -> (Double, Double)? {
        guard line.contains("-->") else { return nil }
        let pieces = line.components(separatedBy: "-->")
        guard pieces.count == 2,
              let a = parseStamp(pieces[0]),
              let b = parseStamp(pieces[1]),
              b > a else { return nil }
        return (a, b)
    }

    private static func parseStamp(_ raw: String) -> Double? {
        let token = raw.trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: \.isWhitespace)
            .first
            .map(String.init) ?? ""
        let clock = token.replacingOccurrences(of: ",", with: ".")
        let bits = clock.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard bits.count == 2 || bits.count == 3 else { return nil }
        guard let seconds = Double(bits[bits.count - 1]),
              let minutes = Double(bits[bits.count - 2]) else { return nil }
        let hours: Double
        if bits.count == 3 {
            guard let h = Double(bits[0]) else { return nil }
            hours = h
        } else {
            hours = 0
        }
        guard hours.isFinite, minutes.isFinite, seconds.isFinite,
              hours >= 0, minutes >= 0, seconds >= 0 else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }

    private static func stripTags(_ text: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return tagRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }
}
