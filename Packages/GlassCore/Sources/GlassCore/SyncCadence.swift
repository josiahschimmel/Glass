import Foundation

/// Automatic pulls use monotonic seconds. A full-screen player and its
/// parked PiP model together count as one continuous playback session.
public struct SyncCadence {
    public enum Event { case foreground, playbackChanged, periodic, manual }
    public enum Action: Equatable { case none, delayedFull, full, account }
    public static let interval: TimeInterval = 600
    public static let playbackEndDelay: Duration = .seconds(8)

    private var lastForeground: TimeInterval?
    private var lastPull: TimeInterval?
    private var playing = false

    public init() {}

    public static func startDelay(constrained: Bool) -> Duration {
        constrained ? .seconds(3) : .milliseconds(1500)
    }

    public mutating func action(for event: Event, at now: TimeInterval,
                                presented: Bool, parked: Bool) -> Action {
        let wasPlaying = playing
        playing = presented || parked
        guard !playing else { return .none }
        switch event {
        case .foreground:
            if let lastForeground, now - lastForeground < 15 { return .none }
            lastForeground = now
            return .delayedFull
        case .playbackChanged:
            return wasPlaying ? .full : .none
        case .periodic:
            if let lastPull, now - lastPull < Self.interval { return .none }
            return .account
        case .manual:
            return .account
        }
    }

    public mutating func beganPull(at now: TimeInterval) {
        lastPull = now
    }
}
