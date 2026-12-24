/// One Glass request. Aether can first stash it, then replace the stash
/// with a real seek. After a stall the engine can silently resume elsewhere.
public struct SeekTracker {
    public enum Result: Equatable {
        case landed(Double)
        case stalled
        case timedOut
        case superseded
        case rejected(noSession: Bool)
    }

    private var activeID: UInt64?
    private var deferred = false
    private var finished = false
    private var stall: StallWindow?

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
        // Retain the ticket for a late landing. Any terminal event retires
        // its fallback too, even if the next clock tick is already due.
        finished = result != .stalled
        if finished {
            stall = nil
        } else if stall == nil {
            stall = StallWindow()
        }
        return result
    }

    /// Sample the same request on the player tick using monotonic seconds.
    public mutating func checkStall(at now: Double, clock: Double, playing: Bool,
                                    paused: Bool, online: Bool, buffering: Bool,
                                    working: Bool) -> Result? {
        guard let id = activeID, stall != nil else { return nil }
        guard !paused, online else {
            stall = StallWindow()
            return nil
        }
        guard let result = stall?.sample(at: now, clock: clock, playing: playing,
                                         buffering: buffering, working: working) else { return nil }
        return receive(id: id, result: result)
    }

    private struct StallWindow {
        var stationarySince: Double?
        var idleSince: Double?
        var advancingSince: Double?
        var lastChange: (time: Double, clock: Double)?

        mutating func sample(at now: Double, clock: Double, playing: Bool,
                             buffering: Bool, working: Bool) -> Result? {
            // A dead source can keep AVPlayer waiting or the reader retrying
            // indefinitely. Those signals only extend the shorter idle limit.
            if stationarySince == nil { stationarySince = now }
            if idleSince == nil || buffering || working { idleSince = now }
            if !playing || working { advancingSince = nil }

            if clock.isFinite, clock >= 0, lastChange == nil { lastChange = (now, clock) }
            guard let previous = lastChange, clock.isFinite, clock >= 0,
                  abs(clock - previous.clock) >= 0.02 else {
                if let stationarySince, now - stationarySince >= 60 { return .timedOut }
                if let idleSince, now - idleSince >= 30 { return .timedOut }
                return nil
            }

            lastChange = (now, clock)
            stationarySince = now
            idleSince = now
            let delta = clock - previous.clock
            let elapsed = now - previous.time
            // Allow repeated ticks from a coarser engine clock, but never
            // count a seek jump or a single update as sustained playback.
            guard playing, !working, delta > 0, elapsed > 0, elapsed <= 1,
                  delta <= 3 * elapsed + 0.5 else {
                advancingSince = nil
                return nil
            }
            let start = advancingSince ?? previous.time
            advancingSince = start
            return now - start >= 2 ? .landed(clock) : nil
        }
    }
}
