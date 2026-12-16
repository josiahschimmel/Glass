import Foundation

/// When the player's audio-format badge is on screen after the first frame.
///
/// A pause puts the badge up and holds it for as long as playback stays
/// paused. A resume keeps it up for `onScreen` seconds and then lets it fade.
/// Every real pause or resume bumps `generation`, so a view keyed on it drops
/// the previous countdown and starts one new timer (never stacked timers).
/// A repeated event for the state already held changes nothing.
public struct AudioBadgeSchedule: Equatable, Hashable, Sendable {
    /// Seconds the badge stays up after the first frame or a resume.
    public static let onScreen: TimeInterval = 15

    public private(set) var generation = 0
    public private(set) var held = false

    public init() {}

    /// Playback paused: show the badge and keep it up, with no deadline.
    public mutating func paused() {
        guard !held else { return }
        held = true
        generation += 1
    }

    /// Playback restarted: keep the badge up for `onScreen` seconds from now.
    public mutating func resumed() {
        guard held else { return }
        held = false
        generation += 1
    }

    /// Seconds until the badge fades, counted from the last change; nil while held.
    public var hideAfter: TimeInterval? { held ? nil : Self.onScreen }
}
