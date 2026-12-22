import Foundation

// Decisions that make the hybrid disk cache (`MediaCacheServer`) feel faster,
// kept here so they can be tested without a player, a network or a disk.

// MARK: - Film behind the viewer

/// When to fetch the film just behind the playhead, and which part first.
///
/// It used to wait for the whole opening cushion (60 s of road ahead) and then
/// start at the FAR end of the margin, four minutes back. After a resume or a
/// skip, the ten seconds a viewer is likely to step back were fetched last.
public enum RewindFill {
    /// Road every reader must have before one connection may turn back.
    public static let leadSeconds: Double = 30
    /// The stretches behind the playhead to fill, nearest first.
    public static let nearSeconds: [Double] = [30, 120]

    /// One connection may fetch behind while the cushion ahead still builds.
    /// Never the only one, and never a second: the road ahead comes first.
    public static func mayStartEarly(lead: Int64, bytesPerSecond: Double,
                                     connectionsAllowed: Int, connectionsBehind: Int) -> Bool {
        guard bytesPerSecond > 0, connectionsAllowed > 1, connectionsBehind == 0 else { return false }
        return Double(lead) >= bytesPerSecond * leadSeconds
    }

    /// Where to start looking for missing film behind `anchor`, in order.
    /// Never further back than `margin`, which is what eviction protects.
    /// `full` adds the whole margin at the end.
    public static func starts(anchor: Int64, bytesPerSecond: Double, margin: Int64, full: Bool) -> [Int64] {
        guard anchor > 0, margin > 0 else { return [] }
        var reach: [Int64] = bytesPerSecond > 0
            ? nearSeconds.map { min(Int64(bytesPerSecond * $0), margin) }
            : []
        if full { reach.append(margin) }
        return reach.map { max(0, anchor - $0) }
    }
}

// MARK: - Starting a film without holding the screen

/// Settles who names a new cache session when the server is busy.
///
/// The player needs the session's URL at once, but the server first finishes
/// whatever it is doing for the last film. The player waits briefly. Then
/// either the server has begun, and names the session itself, or the player
/// leaves with a URL it chose and the server must answer to that one. Exactly
/// one of the two happens.
public final class CacheStartHandoff: @unchecked Sendable {
    private enum State { case waiting, begun, left }
    private let lock = NSLock()
    private var state = State.waiting

    public init() {}

    /// The server is starting the session. True when the player has already
    /// left with its own URL.
    public func begin() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if state == .left { return true }
        state = .begun
        return false
    }

    /// The player stops waiting. False when the server has already begun: its
    /// answer is moments away and is the one to use.
    public func leave() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if state == .begun { return false }
        state = .left
        return true
    }
}
