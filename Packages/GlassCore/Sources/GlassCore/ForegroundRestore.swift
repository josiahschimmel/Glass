/// One foreground reload per engine. Keep transport intent across duplicate
/// notifications and invalidate outstanding work when the engine changes.
public struct ForegroundRestore {
    public enum Action: Equatable {
        case proceed, wait, reload(Int)
    }
    private var generation = 0
    public private(set) var loading = false
    private var pendingPlay = false

    public init() {}

    public mutating func request(needsRestore: Bool, play: Bool) -> Action {
        guard loading || needsRestore else { return .proceed }
        pendingPlay = pendingPlay || play
        guard !loading else { return .wait }
        generation += 1
        loading = true
        return .reload(generation)
    }

    public mutating func suspend() { pendingPlay = false }

    public mutating func cancel() {
        loading = false
        pendingPlay = false
    }

    /// nil means the engine changed or this reload already finished.
    public mutating func finish(_ token: Int) -> Bool? {
        guard loading, generation == token else { return nil }
        defer { cancel() }
        return pendingPlay
    }
}
