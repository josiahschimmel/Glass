import Foundation

/// The bed TrueHD Atmos is rendered into. 5.1.2 is what Glass always used; a
/// missing or unknown stored value is 5.1.2, and so is anything while the rear
/// speaker test is off.
public enum AtmosLayout: String, CaseIterable, Sendable {
    case l512 = "5.1.2"
    case l714 = "7.1.4"

    public init(stored: String?, testOn: Bool) {
        guard testOn, let stored, let layout = AtmosLayout(rawValue: stored) else {
            self = .l512
            return
        }
        self = layout
    }

    /// `RearSpeakerWire.EventKind.audioStatus` value.
    public var wireValue: Double { self == .l512 ? 512 : 714 }
}

/// Whether the film playing has rears to send, from what the engine reports once a
/// second. A report can go missing for a moment, so a bed is held for a few
/// seconds. After an audio-track change the old bed counts for nothing, and
/// neither does a report that may still be about the old track.
public struct RearSpeakerBed: Sendable {
    public static let holdSeconds: Double = 5
    public static let settleSeconds: Double = 1.5

    private var layout: AtmosLayout?
    private var seenAt = -Double.infinity
    private var ignoreUntil = -Double.infinity

    public init() {}

    public mutating func trackChanged(now: Double) {
        layout = nil
        ignoreUntil = now + Self.settleSeconds
    }

    /// `reported` is the engine's layout name, nil when it reports no Atmos bed.
    public mutating func update(reported: String?, now: Double) -> AtmosLayout? {
        guard now >= ignoreUntil else { return nil }
        if let seen = reported.flatMap(AtmosLayout.init(rawValue:)) {
            layout = seen
            seenAt = now
        } else if now - seenAt > Self.holdSeconds {
            layout = nil
        }
        return layout
    }
}

/// The six digits shown on the TV. Five wrong tries lock the door for a minute.
public struct RearSpeakerGate: Sendable {
    public static let maxFailures = 5
    public static let lockSeconds: Double = 60

    public let code: String
    private var failures = 0
    private var lockedUntil = -Double.infinity

    public init(code: String) { self.code = code }

    public static func isCode(_ text: String) -> Bool {
        text.utf8.count == 6 && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    public static func makeCode() -> String {
        String(format: "%06d", Int.random(in: 0...999_999))
    }

    /// `now` is any steadily rising clock, in seconds.
    public mutating func check(_ offered: String, now: Double) -> RearSpeakerWire.Welcome {
        guard now >= lockedUntil else { return .tryLater }
        guard offered == code else {
            failures += 1
            if failures >= Self.maxFailures {
                failures = 0
                lockedUntil = now + Self.lockSeconds
            }
            return .wrongCode
        }
        failures = 0
        return .accepted
    }
}

/// Bytes handed to the network and not yet taken. Audio is dropped above the
/// limit, so a laptop on bad Wi-Fi costs the Apple TV a fixed amount of memory
/// and never waits on playback's side.
public struct RearSpeakerBudget: Sendable {
    public let limit: Int
    public private(set) var inFlight = 0
    public private(set) var dropped = 0

    /// The tap starts with up to 12 s of sound (about 3.5 MB).
    public init(limit: Int = 6_000_000) { self.limit = limit }

    public mutating func take(_ bytes: Int) -> Bool {
        guard inFlight + bytes <= limit else {
            dropped += 1
            return false
        }
        inFlight += bytes
        return true
    }

    public mutating func give(_ bytes: Int) { inFlight = max(0, inFlight - bytes) }

    /// Drops since the last call.
    public mutating func takeDropped() -> Int {
        defer { dropped = 0 }
        return dropped
    }

    public mutating func reset() {
        inFlight = 0
        dropped = 0
    }
}

/// One reading of the player's clock, taken between two host-clock readings.
public enum RearSpeakerClockSample {
    /// The host second the reading belongs to, or nil when the thread was held
    /// up between the two (a stamp that wide would be a wrong delay later).
    public static func host(before: Double, after: Double, tolerance: Double = 0.0002) -> Double? {
        guard before.isFinite, after.isFinite, after >= before, after - before <= tolerance else { return nil }
        return (before + after) / 2
    }

    public static func nanos(_ seconds: Double) -> UInt64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return UInt64(min(seconds * 1e9, 9e18))
    }
}
