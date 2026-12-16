import Foundation

/// Left/Right across the transport's glyph row (Subtitles, Audio, Speed,
/// Next), driven by the player instead of the tvOS focus engine, the same way
/// the bar is. The row's ends stop; they never wrap.
public enum GlyphRowNavigation {
    /// The glyph a step of `step` (-1 left, +1 right) lands on from `current`.
    /// An unknown or missing `current` starts from the first glyph.
    public static func target(from current: String?, step: Int, in ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        let index = current.flatMap { ids.firstIndex(of: $0) } ?? 0
        return ids[min(max(index + step, 0), ids.count - 1)]
    }
}
