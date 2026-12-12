/// Tracks only the last successful write in this process. The first export
/// must replace any earlier session's snapshot, even when the new shelf is empty.
public struct TopShelfExportState<Item: Equatable> {
    private struct Snapshot: Equatable {
        let profileID: Int
        let pinEnabled: Bool
        let items: [Item]
    }

    private var lastWritten: Snapshot?

    public init() {}

    /// Returns true when the caller should notify tvOS of a new snapshot.
    public mutating func writeIfChanged(
        profileID: Int, pinEnabled: Bool, items: [Item], write: ([Item]) -> Bool
    ) -> Bool {
        let next = Snapshot(profileID: profileID, pinEnabled: pinEnabled, items: pinEnabled ? [] : items)
        guard next != lastWritten, write(next.items) else { return false }
        lastWritten = next
        return true
    }
}
