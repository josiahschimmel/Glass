/// A player has one pending destination. A resolver may ignore cancellation
/// or deliver status callbacks after returning, so both need a generation check.
@MainActor
public final class PlaybackTransitions {
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?
    public private(set) var isTornDown = false

    public init() {}

    public func isCurrent(_ token: UInt64) -> Bool {
        !isTornDown && task != nil && generation == token
    }

    @discardableResult
    public func start(_ operation: @escaping @MainActor (UInt64) async -> Void) -> Task<Void, Never>? {
        guard !isTornDown else { return nil }
        cancel()
        let token = generation
        let next = Task { [weak self] in
            guard self?.isCurrent(token) == true else { return }
            await operation(token)
            if self?.isCurrent(token) == true { self?.task = nil }
        }
        task = next
        return next
    }

    public func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
    }

    public func teardown() {
        isTornDown = true
        cancel()
    }
}
