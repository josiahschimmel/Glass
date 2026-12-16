import Foundation

/// Finds the sidecar subtitle cues on screen at a time without scanning the
/// whole file on every tick (perf item 3).
///
/// Cues are kept sorted by start; a binary search finds the last cue that has
/// started, then a walk back collects the ones still running. A running
/// maximum of end times stops the walk as soon as no earlier cue can still be
/// on screen, so a long cue that overlaps many short ones is still found.
/// The answer is exactly the linear filter `start <= t && t < end`, in the
/// file's original order.
public struct SubtitleCueIndex: Sendable, Equatable {
    /// Original positions, sorted by start (ties keep file order).
    private let order: [Int]
    private let starts: [Double]
    private let ends: [Double]
    /// The largest end among `order[0...i]`.
    private let maxEndThrough: [Double]

    public init(cues: [(start: Double, end: Double)]) {
        let sorted = cues.indices.sorted { a, b in
            cues[a].start != cues[b].start ? cues[a].start < cues[b].start : a < b
        }
        order = sorted
        starts = sorted.map { cues[$0].start }
        ends = sorted.map { cues[$0].end }
        var running = -Double.infinity
        maxEndThrough = sorted.map { i in
            running = max(running, cues[i].end)
            return running
        }
    }

    public var count: Int { order.count }

    /// Original positions of the cues with `start <= time < end`, ascending.
    public func active(at time: Double) -> [Int] {
        guard !order.isEmpty, time.isFinite else { return [] }
        // The number of cues that have started by `time`.
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= time { lo = mid + 1 } else { hi = mid }
        }
        var found: [Int] = []
        var i = lo - 1
        while i >= 0, maxEndThrough[i] > time {
            if ends[i] > time { found.append(order[i]) }
            i -= 1
        }
        return found.count > 1 ? found.sorted() : found
    }
}
