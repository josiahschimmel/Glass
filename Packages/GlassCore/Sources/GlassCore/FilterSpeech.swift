import Foundation

public struct FilterLine: Hashable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String

    public init(_ start: Double, _ end: Double, _ text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// All tunable constants for word-level timing estimation and mute windows.
public struct FilterTuning: Equatable, Sendable {
    public var syllablesPerSecond: Double = 4.5
    public var speechLeadSeconds: Double = 0.10
    public var minWordCueDuration: Double = 2.0
    public var maxWordCueDuration: Double = 7.0
    public var minWordCount: Int = 4
    public var minWordsPerSecond: Double = 1.0
    public var maxWordsPerSecond: Double = 4.5
    public var maxEstimateDisagreement: Double = 0.60
    public var wordHalfWindowBefore: Double = 0.50
    public var wordHalfWindowAfter: Double = 0.50
    public var wholeCueLeadPad: Double = 0.30
    public var wholeCueTailPad: Double = 0.25
    public var mergeWindowGap: Double = 0.30
    public var maxWordCoverageFraction: Double = 0.60
    public var nativeClockLead: Double = 0.15
    public var softwareClockLead: Double = 0.30

    public init() {}
}

public struct FilterSpeech: Equatable, Sendable {
    public let caption: FilterLine
    public let windows: [Range<Double>]
    public let wholeCue: Bool

    public init(caption: FilterLine, windows: [Range<Double>], wholeCue: Bool) {
        self.caption = caption
        self.windows = windows
        self.wholeCue = wholeCue
    }

    private static let strong: Set<String> = [
        "fuck", "fucks", "fucking", "fuckin", "fucked", "fucker", "fuckers", "fuckface", "fuckhead",
        "fuckup", "fuckups", "fuckoff", "motherfuck", "motherfucker", "motherfuckers", "motherfucking",
        "motherfuckin", "clusterfuck", "mindfuck", "fck", "fuk", "effing",
        "shit", "shits", "shitty", "shitting", "shitter", "shithead", "shitheads", "shitface",
        "shithole", "shite", "bullshit", "horseshit", "dipshit", "apeshit", "batshit", "chickenshit",
        "asshole", "assholes", "arsehole", "arseholes",
        "bitch", "bitches", "bitching", "bitched", "bitchy", "sonofabitch",
        "bastard", "bastards", "cunt", "cunts", "dick", "dicks", "dickhead", "dickheads",
        "cock", "cocks", "cocksucker", "cocksuckers", "pussy", "pussies", "prick", "pricks",
        "slut", "sluts", "slutty", "whore", "whores", "twat", "twats", "wanker", "wankers",
        "nigger", "niggers", "nigga", "niggas", "faggot", "faggots", "fag", "fags", "dyke", "dykes",
        "kike", "kikes", "chink", "chinks", "spic", "spics", "wetback", "beaner", "gook",
        "retard", "retarded", "retards", "tranny", "trannies"
    ]

    private static let mild: Set<String> = [
        "damn", "damned", "dammit", "damnit", "damning", "goddamn", "goddamned", "goddammit", "goddamnit",
        "hell", "hells", "crap", "crappy", "ass", "asses", "arse", "badass", "dumbass", "jackass",
        "smartass", "fatass", "kickass", "piss", "pissed", "pissing", "pisser",
        "bloody", "bollocks", "bugger", "douche", "douchebag", "sucks", "screw", "jerk", "jerks"
    ]

    private static let religious: Set<String> = [
        "god", "gods", "lord", "jesus", "christ", "holy", "almighty", "jehovah", "omg"
    ]

    /// Explicit censorship markers inside brackets like `[bleep]` or `[expletive]`.
    private static let bracketMarkerRegex = try! NSRegularExpression(
        pattern: #"(?i)\[(?:bleep|bleeped|expletive|censored|profanity)\]"#
    )

    /// Matches spoken tokens including spaced profanity (`f u c k`, `s h i t`),
    /// censored dashes (`f—`, `f--`), leetspeak, and asterisked spellings (`f***`, `f**k`).
    private static let tokenRegex = try! NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\d])(?:f[\s.\-]+u[\s.\-]+c[\s.\-]+k(?:ing|in|ed|er|ers|s)?|fu[\s\-]+ck(?:ing|in|ed|er|ers|s)?|s[\s.\-]+h[\s.\-]+i[\s.\-]+t(?:s|ty|ting)?|sh[\s\-]+it(?:s|ty|ting)?(?!['’])|(?:ass|arse)[\s\-]+holes?|f(?:—|--+)(?![\p{L}\d])|[\p{L}\d@$!*#]+(?:['’][\p{L}]+)*)(?![\p{L}\d])"#
    )

    private static let maskedStrongRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:mother)?f[u*#][c*#][k*#](?:ing|in|ed|er|ers|s)?|(?:mother)?f[*#]{2,}(?:k|ck|ing|in|ed|er|ers|s)?|(?:bull|horse|dip)?s[h*#][i*#][t*#](?:s|ty|ting)?|b[i*#][t*#][c*#][h*#](?:es|ing|ed|y)?|c[u*#][n*#][t*#]s?|d[i*#][c*#][k*#]s?|a[s*#][s*#]h[o*#]l[e*#]s?|p[u*#][s*#][s*#]y)$"#
    )

    private static let tagStripRegex = try! NSRegularExpression(
        pattern: #"<[^>]*>|\{\\[^}]*\}"#
    )

    private static let multiSpeakerOrNoiseRegex = try! NSRegularExpression(
        pattern: #"(?m)^\s*[-–—]|[:♪♫\[\]()]|\s[-–—]\s|\.\.\.|…"#
    )

    private static func normalize(_ raw: String) -> String {
        var key = raw.lowercased().replacingOccurrences(of: "’", with: "'")
        if key.hasSuffix("'s") { key.removeLast(2) }
        key = String(key.filter { !$0.isWhitespace && $0 != "." && $0 != "-" })
        while key.hasSuffix("!") { key.removeLast() }
        let leet: [Character: Character] = ["1": "i", "0": "o", "3": "e", "@": "a", "$": "s", "!": "i"]
        return String(key.map { leet[$0] ?? $0 })
    }

    /// Collapses runs of 3+ identical letters (e.g. `fuuuuck` -> `fuck`, `assshole` -> `asshole`)
    /// and 2+ runs (`fuuck` -> `fuck`) for stretched exclamations.
    private static func collapseRepeats(_ word: String, maxRun: Int) -> String {
        var out = ""
        var prev: Character?
        var run = 0
        for c in word {
            if c == prev {
                run += 1
            } else {
                prev = c
                run = 1
            }
            if run <= maxRun { out.append(c) }
        }
        return out
    }

    /// Everyday words whose doubled letters collapse onto a listed word
    /// ("good" -> "god", "Holly" -> "holy", "Shiite" -> "shite").
    private static let collapseExceptions: Set<String> = ["good", "goods", "holly", "shiite"]

    public static func matchesWord(_ raw: String, level: ProfanityLevel) -> Bool {
        let lower = raw.lowercased()
        if lower == "f—" || (lower.hasPrefix("f--") && lower.dropFirst().allSatisfy { $0 == "-" }) {
            return true
        }
        let key = normalize(raw)
        guard !key.isEmpty else { return false }
        // Already-blanked placeholders (`****`) must not re-match.
        if key.allSatisfy({ $0 == "*" || $0 == "#" }) { return false }

        if checkSet(key, level: level) { return true }
        if key.contains("*") || key.contains("#") {
            let range = NSRange(location: 0, length: (key as NSString).length)
            if maskedStrongRegex.firstMatch(in: key, range: range) != nil { return true }
        }
        let collapsed2 = collapseRepeats(key, maxRun: 2)
        if collapsed2 != key, checkSet(collapsed2, level: level) { return true }
        guard !collapseExceptions.contains(collapsed2) else { return false }
        let collapsed1 = collapseRepeats(key, maxRun: 1)
        if collapsed1 != key, collapsed1 != collapsed2, checkSet(collapsed1, level: level) { return true }
        return false
    }

    private static func checkSet(_ key: String, level: ProfanityLevel) -> Bool {
        if strong.contains(key) { return true }
        if level != .strong && mild.contains(key) { return true }
        return level == .religious && religious.contains(key)
    }

    public static func cleanText(_ raw: String) -> String {
        let nl = raw.replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
        let range = NSRange(location: 0, length: (nl as NSString).length)
        return tagStripRegex.stringByReplacingMatches(in: nl, range: range, withTemplate: "")
    }

    /// Masks any matching profanity in `raw` with `****` while preserving
    /// surrounding punctuation, capitalization of other words, and line breaks.
    public static func mask(_ raw: String, level: ProfanityLevel) -> (text: String, matched: Bool) {
        let text = cleanText(raw)
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        var replaceRanges: [NSRange] = []
        for m in bracketMarkerRegex.matches(in: text, range: fullRange) {
            replaceRanges.append(m.range)
        }
        let tokenMatches = tokenRegex.matches(in: text, range: fullRange)
        for m in tokenMatches {
            // Skip tokens inside an already-matched bracket marker.
            if replaceRanges.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { continue }
            let word = ns.substring(with: m.range)
            if matchesWord(word, level: level) {
                let trailingExclamations = word.reversed().prefix { $0 == "!" }.count
                let len = max(1, m.range.length - trailingExclamations)
                replaceRanges.append(NSRange(location: m.range.location, length: len))
            }
        }
        guard !replaceRanges.isEmpty else { return (text, false) }

        let sorted = replaceRanges.sorted { $0.location > $1.location }
        let mutable = NSMutableString(string: text)
        for r in sorted {
            mutable.replaceCharacters(in: r, with: "****")
        }
        return (mutable as String, true)
    }

    public static func syllables(in word: String) -> Double {
        let letters = word.lowercased().filter(\.isLetter)
        guard !letters.isEmpty else { return 1 }
        var count = 0
        var prevVowel = false
        for c in letters {
            let isVowel = "aeiouy".contains(c)
            if isVowel && !prevVowel { count += 1 }
            prevVowel = isVowel
        }
        if letters.hasSuffix("e") && !letters.hasSuffix("le") && count > 1 {
            count -= 1
        }
        return Double(max(1, count))
    }

    /// Analyzes a single subtitle cue and returns its masked caption and audio mute window(s),
    /// or `nil` if the cue contains no profanity at `level`.
    public static func analyze(
        _ line: FilterLine,
        level: ProfanityLevel,
        synced: Bool,
        tuning: FilterTuning = FilterTuning()
    ) -> FilterSpeech? {
        let duration = line.end - line.start
        guard line.start.isFinite, line.end > 0, duration.isFinite, duration > 0 else { return nil }

        let text = cleanText(line.text)
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        let bracketMatches = bracketMarkerRegex.matches(in: text, range: fullRange).map(\.range)
        let tokenRanges = tokenRegex.matches(in: text, range: fullRange).map(\.range)
        let words = tokenRanges.map { ns.substring(with: $0) }
        let tokenHits = words.indices.filter { idx in
            let r = tokenRanges[idx]
            if bracketMatches.contains(where: { NSIntersectionRange($0, r).length > 0 }) { return false }
            return matchesWord(words[idx], level: level)
        }
        guard !tokenHits.isEmpty || !bracketMatches.isEmpty else { return nil }

        let masked = mask(text, level: level).text
        let caption = FilterLine(line.start, line.end, masked)
        let fullWindow = max(0, line.start - tuning.wholeCueLeadPad)..<(line.end + tuning.wholeCueTailPad)
        let fallback = FilterSpeech(caption: caption, windows: [fullWindow], wholeCue: true)

        // Any bracketed marker (`[bleep]`) or unconfirmed sync always uses whole-cue muting.
        guard synced,
              bracketMatches.isEmpty,
              duration >= tuning.minWordCueDuration,
              duration <= tuning.maxWordCueDuration,
              words.count >= tuning.minWordCount,
              (tuning.minWordsPerSecond...tuning.maxWordsPerSecond).contains(Double(words.count) / duration),
              multiSpeakerOrNoiseRegex.firstMatch(in: text, range: fullRange) == nil,
              !tokenHits.contains(where: { words[$0].contains(where: \.isWhitespace) }) else {
            return fallback
        }

        let weights = words.map { syllables(in: $0) }
        let totalSyllables = weights.reduce(0, +)
        guard totalSyllables > 0, ns.length > 0 else { return fallback }

        // Spoken-character proportion (ignoring whitespace and punctuation).
        let charWeights = words.map { Double(max(1, $0.filter { $0.isLetter || $0.isNumber }.count)) }
        let totalChars = charWeights.reduce(0, +)
        guard totalChars > 0 else { return fallback }

        var windows: [Range<Double>] = []
        for idx in tokenHits {
            let syllablesBefore = weights.prefix(idx).reduce(0, +)
            let wordSyllables = weights[idx]
            let charsBefore = charWeights.prefix(idx).reduce(0, +)
            let wordChars = charWeights[idx]

            // Estimate A: syllable-proportional center within the cue.
            let syllableCenter = duration * (syllablesBefore + wordSyllables / 2) / totalSyllables
            // Estimate C: spoken-character proportional center within the cue.
            let characterCenter = duration * (charsBefore + wordChars / 2) / totalChars
            // Estimate B (Claude v2): independent speaking-speed estimate
            // B = S + 0.1 + syllablesBefore / 4.5 (offset from cue start S).
            let spokenStart = tuning.speechLeadSeconds + syllablesBefore / tuning.syllablesPerSecond
            let spokenCenter = spokenStart + (wordSyllables / 2) / tuning.syllablesPerSecond

            let early = min(characterCenter, syllableCenter, spokenCenter)
            let late = max(characterCenter, syllableCenter, spokenCenter)
            // Also verify spoken start agrees with the proportional start reasonably.
            let propStart = duration * syllablesBefore / totalSyllables
            guard late - early <= tuning.maxEstimateDisagreement,
                  abs(propStart - spokenStart) <= tuning.maxEstimateDisagreement + 0.15 else {
                return fallback
            }

            let rawStart = line.start + min(early, spokenStart) - tuning.wordHalfWindowBefore
            let rawEnd = line.start + late + tuning.wordHalfWindowAfter
            let start = max(fullWindow.lowerBound, rawStart)
            let end = min(fullWindow.upperBound, rawEnd)
            guard end > start else { return fallback }

            if let last = windows.last, start - last.upperBound <= tuning.mergeWindowGap {
                windows[windows.count - 1] = last.lowerBound..<max(last.upperBound, end)
            } else {
                windows.append(start..<end)
            }
        }

        let covered = windows.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
        guard !windows.isEmpty, covered <= duration * tuning.maxWordCoverageFraction else {
            return fallback
        }
        return FilterSpeech(caption: caption, windows: windows, wholeCue: false)
    }

    /// Analyzes a sequence of cues on the same track, also catching profanity
    /// split across adjacent cues (e.g., `"fu-"` followed by `"ck"` within 1 s).
    public static func analyzeSequence(
        _ lines: [FilterLine],
        level: ProfanityLevel,
        synced: Bool,
        tuning: FilterTuning = FilterTuning()
    ) -> [FilterSpeech] {
        var analyzer = FilterAnalyzer()
        return analyzer.analyze(lines, level: level, synced: synced, tuning: tuning)
    }

    /// A word cut in two by a cue change (`"fu-"` then `"ck"`): neither half matches, the join does.
    fileprivate static func isSplitWord(_ last: String, _ first: String, level: ProfanityLevel) -> Bool {
        let left = last.trimmingCharacters(in: CharacterSet(charactersIn: "-–—"))
        let right = first.trimmingCharacters(in: CharacterSet(charactersIn: "-–—.,!?\"'"))
        guard !left.isEmpty, !right.isEmpty else { return false }
        return matchesWord(left + right, level: level)
            && !matchesWord(left, level: level) && !matchesWord(right, level: level)
    }

    /// Whole-cue mute for one half of a split word. `caption` already has the cue's other words masked.
    fileprivate static func splitHalf(_ line: FilterLine, caption: String, token: String, atEnd: Bool,
                                      tuning: FilterTuning) -> FilterSpeech {
        let text = atEnd ? replaceSuffixToken(caption, token: token) : replacePrefixToken(caption, token: token)
        let window = max(0, line.start - tuning.wholeCueLeadPad)..<(line.end + tuning.wholeCueTailPad)
        return FilterSpeech(caption: FilterLine(line.start, line.end, text), windows: [window], wholeCue: true)
    }

    private static func replaceSuffixToken(_ text: String, token: String) -> String {
        guard let range = text.range(of: token, options: .backwards) else { return "****" }
        return text.replacingCharacters(in: range, with: "****")
    }

    private static func replacePrefixToken(_ text: String, token: String) -> String {
        guard let range = text.range(of: token) else { return "****" }
        return text.replacingCharacters(in: range, with: "****")
    }

    public func muted(at time: Double, lead: Double) -> Bool {
        windows.contains { time + lead >= $0.lowerBound && time < $0.upperBound }
    }

    /// Caption display range: full cue duration, extended only if audio mute
    /// windows extend beyond the cue boundaries.
    public var captionRange: Range<Double> {
        let lower = min(caption.start, windows.map(\.lowerBound).min() ?? caption.start)
        let upper = max(caption.end, windows.map(\.upperBound).max() ?? caption.end)
        return lower..<upper
    }
}

/// Analyzes a growing cue list, keeping the result for every cue already seen.
/// The engine republishes its whole cue history each time it decodes a cue, so
/// analyzing it from scratch would cost the main actor more with every line of a film.
public struct FilterAnalyzer: Sendable {
    private struct Entry: Sendable {
        let speech: FilterSpeech?
        let clean: String
        let first: String?
        let last: String?
    }

    private var level: ProfanityLevel?
    private var synced = false
    private var tuning = FilterTuning()
    private var entries: [FilterLine: Entry] = [:]
    private var joins: [String: Bool] = [:]

    public init() {}

    public mutating func analyze(
        _ lines: [FilterLine],
        level: ProfanityLevel,
        synced: Bool,
        tuning: FilterTuning = FilterTuning()
    ) -> [FilterSpeech] {
        if level != self.level || synced != self.synced || tuning != self.tuning {
            self.level = level
            self.synced = synced
            self.tuning = tuning
            entries = [:]
            joins = [:]
        }

        let current = lines.map { entry(for: $0, level: level) }
        var analyzed = current.map(\.speech)
        // Check adjacent cue pairs for split words (e.g. hyphenated across lines).
        for i in lines.indices.dropLast() {
            let a = lines[i]
            let b = lines[i + 1]
            guard a.end > 0, b.end > 0, a.end > a.start, b.end > b.start, b.start - a.end <= 1.0, b.start >= a.start,
                  let last = current[i].last, let first = current[i + 1].first else { continue }
            let key = last + "\n" + first
            let split = joins[key] ?? FilterSpeech.isSplitWord(last, first, level: level)
            joins[key] = split
            guard split else { continue }
            analyzed[i] = FilterSpeech.splitHalf(a, caption: analyzed[i]?.caption.text ?? current[i].clean,
                                                 token: last, atEnd: true, tuning: tuning)
            analyzed[i + 1] = FilterSpeech.splitHalf(b, caption: analyzed[i + 1]?.caption.text ?? current[i + 1].clean,
                                                     token: first, atEnd: false, tuning: tuning)
        }
        return analyzed.compactMap { $0 }
    }

    private mutating func entry(for line: FilterLine, level: ProfanityLevel) -> Entry {
        if let known = entries[line] { return known }
        let clean = FilterSpeech.cleanText(line.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let words = clean.split(whereSeparator: \.isWhitespace)
        let made = Entry(speech: FilterSpeech.analyze(line, level: level, synced: synced, tuning: tuning),
                         clean: clean, first: words.first.map(String.init), last: words.last.map(String.init))
        entries[line] = made
        return made
    }
}
