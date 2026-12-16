import Foundation

/// Next-episode prefetch: when the next episode's source search starts, and
/// whether its top link is worth warming (AetherEngine's source prewarm, which
/// fetches the opening bytes of the exact URL the next load will use).
public enum PrewarmPolicy {
    /// The search starts this long before the Up Next trigger…
    public static let searchLead: Double = 120
    /// …but never before this share of the episode.
    public static let searchFraction: Double = 0.85

    /// The playback time at which the next episode's search starts.
    /// nil when the duration isn't known yet.
    public static func searchStart(trigger: Double, duration: Double) -> Double? {
        guard duration.isFinite, duration > 0, trigger.isFinite else { return nil }
        return max(trigger - searchLead, searchFraction * duration)
    }

    public struct Candidate: Sendable {
        public var isCached: Bool
        public var isMarkedUncached: Bool
        public var isExternal: Bool
        public var isRejected: Bool

        public init(isCached: Bool, isMarkedUncached: Bool, isExternal: Bool, isRejected: Bool) {
            self.isCached = isCached
            self.isMarkedUncached = isMarkedUncached
            self.isExternal = isExternal
            self.isRejected = isRejected
        }
    }

    /// Warm only a link that will play the moment it is opened (debrid-cached,
    /// not flagged as downloading), that the player would actually pick, and
    /// only when the engine loads the origin directly: with the hybrid cache
    /// on, the next load is the local proxy's URL, which a warm can't match.
    public static func shouldPrewarm(_ c: Candidate, hybridCache: Bool) -> Bool {
        !hybridCache && c.isCached && !c.isMarkedUncached && !c.isExternal && !c.isRejected
    }
}
