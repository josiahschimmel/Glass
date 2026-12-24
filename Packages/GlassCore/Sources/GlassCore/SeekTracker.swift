/// One Glass request. Aether can first stash it, then replace the stash
/// with a real seek. Only the latter's rendered time confirms a landing.
public struct SeekTracker {
    public enum Result: Equatable {
        case landed(Double)
        case stalled
        case superseded
        case rejected(noSession: Bool)
    }

    private var activeID: UInt64?
    private var deferred = false
    private var finished = false

    public init() {}

    public mutating func began(id: UInt64, deferred: Bool) {
        guard !finished, activeID == nil else { return }
        activeID = id
        self.deferred = deferred
    }

    public mutating func receive(id: UInt64, result: Result) -> Result? {
        guard !finished else { return nil }
        if let activeID {
            guard id == activeID else { return nil }
        } else if case .rejected = result {
            // A refusal can arrive without a begin event.
        } else {
            return nil
        }

        if deferred && result == .superseded {
            // Replay closes the stash just before publishing a new ID.
            activeID = nil
            deferred = false
            return nil
        }
        // The engine drops isSeeking at its deadline, but the same AVPlayer
        // ticket can still land. Keep matching its ID until then.
        finished = result != .stalled
        return result
    }
}
