import Foundation

/// Where a Left/Right the tvOS focus engine didn't carry out goes between the
/// info sheet's side-by-side row columns (Tracks and Options). The pills use
/// `GlyphRowNavigation`. The outer columns stop; they never wrap.
public enum InfoSheetNavigation {
    /// - Parameters:
    ///   - row: the row with focus.
    ///   - step: -1 left, +1 right.
    ///   - columns: focusable row ids per column, left to right (empty columns are skipped).
    ///   - lastInColumn: the row last focused in a column, returned to when it is still there.
    public static func target(from row: String, step: Int, columns: [[String]],
                              lastInColumn: Set<String> = []) -> String? {
        let filled = columns.filter { !$0.isEmpty }
        guard let column = filled.firstIndex(where: { $0.contains(row) }),
              filled.indices.contains(column + step), step != 0 else { return nil }
        let next = filled[column + step]
        return next.first(where: lastInColumn.contains) ?? next.first
    }

    /// True when Up from `row` leaves the rows: it heads its column.
    public static func isTop(_ row: String, columns: [[String]]) -> Bool {
        columns.contains { $0.first == row }
    }
}
