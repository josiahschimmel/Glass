import Foundation

/// Local progress wins over a Next Up suggestion for the same show. Keep
/// arrival order for ties, including local cards ahead of equally recent shows.
public enum ContinueWatchingOrder {
    public static func merge<Card, ID: Hashable>(
        local: [Card], nextUp: [Card], streaming: Bool,
        titleID: (Card) -> ID, date: (Card) -> Date
    ) -> [Card] {
        var seen = Set(local.map(titleID))
        let remaining = nextUp.filter { seen.insert(titleID($0)).inserted }
        if streaming {
            return local.sorted { date($0) > date($1) } + remaining.sorted { date($0) > date($1) }
        }
        return (local + remaining).sorted { date($0) > date($1) }
    }
}
