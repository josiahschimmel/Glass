import Foundation

// The hybrid cache runs on one serial queue. When that stops, so does every
// read, stall check and source switch that needs it.

/// Times a serial queue from outside it: one small job at a time, so a stuck
/// queue holds one probe rather than a pile, and can be reported WHILE it is
/// stuck. Times are seconds on any steady clock.
public struct QueueStallProbe: Sendable {
    public enum Step: Equatable, Sendable {
        /// Put a probe on the queue.
        case send
        /// One is out and it is too early to say anything.
        case wait
        /// The probe has waited this long and the queue still hasn't run it.
        case report(Double)
    }

    public static let interval: Double = 1
    /// An answer slower than this is worth a line.
    public static let slow: Double = 0.25
    /// Ticks further apart than this mean the app itself was suspended.
    static let suspended: Double = 5

    private var sentAt: Double?
    private var lastTick: Double?
    private var nextReport = Self.firstReport
    /// Just under one interval, so timer jitter doesn't cost a whole tick.
    private static let firstReport: Double = 0.9

    public init() {}

    public mutating func tick(at now: Double) -> Step {
        // Time spent suspended is not time spent stuck.
        if let lastTick, now - lastTick > Self.suspended, sentAt != nil {
            sentAt = now
            nextReport = Self.firstReport
        }
        lastTick = now
        guard let sentAt else {
            self.sentAt = now
            nextReport = Self.firstReport
            return .send
        }
        let waited = now - sentAt
        guard waited >= nextReport else { return .wait }
        // At about 1 s and 5 s, then every 10 s.
        nextReport = waited < 5 ? 5 : waited + 10
        return .report(waited)
    }

    /// The queue ran the probe. Returns the delay when it was a slow one.
    public mutating func answered(at now: Double) -> Double? {
        guard let sentAt else { return nil }
        self.sentAt = nil
        let delay = now - sentAt
        return delay >= Self.slow ? delay : nil
    }
}
