import Foundation

/// When the player may say "the picture is up". The engine's startup ladder
/// ends at `.presenting` when the first frame is on screen; that is the
/// signal. `.playing` alone is not: the engine reports it before the item is
/// ready, so announcing on it cancelled the first-frame watchdog before any
/// picture existed. Fallback for a path that never reaches `.presenting`: the
/// engine is playing and the clock has moved at least 0.5 s past where it
/// started. Announces once per load.
public struct FirstFrameGate: Sendable {
    public static let fallbackAdvance: Double = 0.5

    public let startPosition: Double
    public private(set) var announced = false

    public init(startPosition: Double = 0) {
        self.startPosition = startPosition.isFinite ? max(0, startPosition) : 0
    }

    public mutating func shouldAnnounce(presenting: Bool, isPlaying: Bool, currentTime: Double) -> Bool {
        guard !announced else { return false }
        let moved = isPlaying && currentTime.isFinite && currentTime >= startPosition + Self.fallbackAdvance
        guard presenting || moved else { return false }
        announced = true
        return true
    }
}
