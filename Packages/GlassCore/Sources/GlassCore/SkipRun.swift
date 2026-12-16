import Foundation

/// Arrow-press skips. The first press of a run seeks at once; presses within
/// `window` of the previous one, in the same direction, add up into one
/// follow-up seek (the same shape as a swipe run). A pause longer than the
/// window, or a press the other way, starts a new run.
public struct SkipRun: Sendable {
    public static let window: TimeInterval = 0.65

    public enum Action: Equatable, Sendable {
        /// Seek now by this many seconds (plus anything still pending).
        case seekNow(Double)
        /// Add this to the pending follow-up seek.
        case accumulate(Double)
    }

    private var last: Date?
    private var forward: Bool?
    public private(set) var count = 0

    public init() {}

    public mutating func press(seconds: Double, at now: Date) -> Action {
        let isForward = seconds >= 0
        let continuing = last.map { now.timeIntervalSince($0) < Self.window && now >= $0 } == true
            && forward == isForward
        last = now
        forward = isForward
        if continuing {
            count += 1
            return .accumulate(seconds)
        }
        count = 1
        return .seekNow(seconds)
    }

    public mutating func reset() {
        last = nil
        forward = nil
        count = 0
    }
}
