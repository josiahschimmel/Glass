import Foundation

public enum EnglishSubtitles {
    // Reject mixed labels instead of accepting any mention of English. Only a missing
    // embedded tag permits a title fallback. External rows must supply their own tag.
    public static func isEnglish(_ tag: String?, embeddedTitle: String? = nil) -> Bool {
        let language = (tag ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let missing = language.isEmpty || language == "und" || language == "unknown"
        let label = missing ? (embeddedTitle ?? "").lowercased() : language
        // A region belongs to the tag (en-US). A separate language (en / es)
        // is ambiguous. Keep only familiar English subtitle descriptors.
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    private static let pattern =
        #"^(?:en|eng|english)(?:[-_.]latn)?(?:[-_.](?:[a-z]{2}|[0-9]{3}))?"# +
        #"(?:[\s_.()\[\]\-]+(?:forced|sdh|cc|hi|closed captions|hearing impaired|full|default|subtitles|signs|songs|and|only|us|uk|gb))*[)\]]*$"#

    public static func filter<T>(_ items: [T], language: (T) -> String?) -> [T] {
        items.filter { isEnglish(language($0)) }
    }
}

/// A load can finish after cancellation. Only the current result can reopen
/// automatic selection, and an explicit choice (including None) always wins.
public struct SubtitleSelection {
    private var generation: UInt64 = 0
    private var picked = false
    private var pending = true
    public init() {}

    public mutating func reset() {
        generation &+= 1
        picked = false
        pending = true
    }

    public mutating func beginLoad() -> UInt64 {
        generation &+= 1
        pending = true
        return generation
    }

    public mutating func accept(_ token: UInt64) -> Bool {
        guard token == generation else { return false }
        pending = false
        return true
    }

    public mutating func didSelect() { picked = true }

    public func canAutoPick(preferAddon: Bool) -> Bool {
        !picked && !(preferAddon && pending)
    }
}
