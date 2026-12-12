import Foundation

/// English-only subtitle gate. Accepts `en`, `eng`, and `english`, including
/// regional tags whose primary subtag is one of those (`en-US`, `eng_GB`).
public enum EnglishSubtitles {
    public static let codes: Set<String> = ["en", "eng", "english"]

    public static func isEnglish(_ tag: String?) -> Bool {
        guard let tag else { return false }
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed != "und", trimmed != "unknown" else { return false }
        if codes.contains(trimmed) { return true }
        let primary = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." }).first.map(String.init) ?? trimmed
        if codes.contains(primary) { return true }
        let words = trimmed.split(whereSeparator: { !$0.isLetter }).map(String.init)
        return words.contains("english") || words.contains("eng")
    }

    public static func filter<T>(_ items: [T], language: (T) -> String?) -> [T] {
        items.filter { isEnglish(language($0)) }
    }
}
