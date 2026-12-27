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

/// The caller and the server already share a URL. Whichever comes first,
/// completion or the player's deadline, fixes the route for both sides.
/// No listener or disk work runs under this lock.
public final class CacheStartHandoff: @unchecked Sendable {
    public enum Start: Equatable, Sendable { case ready, reused, noListener, noFile }
    public enum Action: Equatable, Sendable { case serve, discard, notifyPlayer, redirect }
    private let lock = NSLock()
    private var useProxy: Bool?

    public init() {}

    private func decide(_ proposed: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let useProxy { return useProxy }
        useProxy = proposed
        return proposed
    }

    /// After the bounded wait, use the proxy only if the server succeeded
    /// or the listener can accept requests while the start finishes.
    public func leave(listenerReady: Bool) -> Bool {
        decide(listenerReady)
    }

    /// A player already using the proxy needs a way out of a late failure.
    /// A player going direct must never start a background download.
    public func finish(_ start: Start) -> Action {
        guard decide(start == .ready || start == .reused) else { return .discard }
        switch start {
        case .ready, .reused: return .serve
        case .noListener: return .notifyPlayer
        case .noFile: return .redirect
        }
    }
}
