/// One batching policy per Home load. The caller always publishes a final snapshot.
public struct HomeCatalogBatch {
    private var hasVisibleCatalog: Bool
    private var lastFlush: Double

    public init(hasVisibleCatalog: Bool, now: Double) {
        self.hasVisibleCatalog = hasVisibleCatalog
        lastFlush = now
    }

    public mutating func shouldFlush(hasItems: Bool, now: Double) -> Bool {
        guard hasItems, !hasVisibleCatalog || now - lastFlush >= 0.4 else { return false }
        hasVisibleCatalog = true
        lastFlush = now
        return true
    }

    /// Keep the first usable fallback during a partial load. Promote the requested
    /// catalog when ready, or restore descriptor priority on the final snapshot.
    public static func heroKey(available: [String], preferred: String?, current: String?, final: Bool) -> String? {
        if let preferred, available.contains(preferred) { return preferred }
        if !final, let current, available.contains(current) { return current }
        return available.first
    }

    /// First occurrence owns the ID even if it is hidden, as in the original
    /// deduplicate-then-filter pipeline. Only transform items that will be shown.
    public static func firstUnique<Item, ID: Hashable>(
        _ input: [Item], limit: Int, id: KeyPath<Item, ID>,
        prepare: (Item) -> Item?
    ) -> [Item] {
        guard limit > 0 else { return [] }
        var seen = Set<ID>()
        var output: [Item] = []
        for item in input where seen.insert(item[keyPath: id]).inserted {
            guard let value = prepare(item) else { continue }
            output.append(value)
            if output.count == limit { break }
        }
        return output
    }
}
