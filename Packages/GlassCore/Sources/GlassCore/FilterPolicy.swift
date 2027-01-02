import Foundation
import CryptoKit

public enum ProfanityLevel: Int, Codable, CaseIterable, Identifiable, Sendable {
    case strong = 0
    case mild = 1
    case religious = 2

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .strong: return "Strong words and slurs only"
        case .mild: return "Also mild words (damn, hell)"
        case .religious: return "Everything, including religious words"
        }
    }

    public var shortLabel: String {
        switch self {
        case .strong: return "Strong & slurs"
        case .mild: return "Mild & strong"
        case .religious: return "Everything"
        }
    }
}

/// Device-local content filter policy persisted as a single Keychain record.
/// Holding enabled state, swearing level, PIN verifier, and failed-attempt
/// state together ensures missing UserDefaults can never silently disable the filter.
/// The account ID (`owner`) pins forgotten-PIN recovery to the original account
/// even if someone switches the signed-in account on the Apple TV.
public struct FilterPolicy: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var level: ProfanityLevel
    public var owner: String?
    public var ownerEmail: String?
    private var salt: Data
    private var verifier: Data
    public private(set) var failures: Int
    public private(set) var retryAfter: Date

    public static let maxAttemptsBeforeLockout = 5

    public static func isValidPIN(_ pin: String) -> Bool {
        pin.utf8.count == 4 && pin.utf8.allSatisfy { (48...57).contains($0) }
    }

    public init?(pin: String, owner: String?, ownerEmail: String? = nil,
                 enabled: Bool = true, level: ProfanityLevel = .strong) {
        guard Self.isValidPIN(pin) else { return nil }
        let salt = Self.randomSalt()
        self.enabled = enabled
        self.level = level
        self.owner = owner
        self.ownerEmail = ownerEmail
        self.salt = salt
        self.verifier = Self.hash(pin: pin, salt: salt)
        self.failures = 0
        self.retryAfter = .distantPast
    }

    public func isLockedOut(at now: Date = Date()) -> Bool {
        now < retryAfter
    }

    public func remainingLockout(at now: Date = Date()) -> TimeInterval {
        max(0, retryAfter.timeIntervalSince(now))
    }

    public mutating func verify(_ pin: String, now: Date = Date()) -> Bool {
        guard now >= retryAfter else { return false }
        let candidate = Self.hash(pin: pin, salt: salt)
        if Self.constantTimeEqual(candidate, verifier) {
            failures = 0
            retryAfter = .distantPast
            return true
        }
        failures = min(11, failures + 1)
        if failures >= Self.maxAttemptsBeforeLockout {
            // 60 s after 5 failures, doubling on each subsequent failure (capped at 64 min).
            retryAfter = now.addingTimeInterval(60 * Double(1 << (failures - Self.maxAttemptsBeforeLockout)))
        }
        return false
    }

    @discardableResult
    public mutating func setPIN(_ newPIN: String, owner: String? = nil, ownerEmail: String? = nil) -> Bool {
        guard Self.isValidPIN(newPIN) else { return false }
        let newSalt = Self.randomSalt()
        salt = newSalt
        verifier = Self.hash(pin: newPIN, salt: newSalt)
        failures = 0
        retryAfter = .distantPast
        if let owner, !owner.isEmpty {
            self.owner = owner
        }
        if let ownerEmail, !ownerEmail.isEmpty {
            self.ownerEmail = ownerEmail
        }
        return true
    }

    /// Recovery requires the Apple TV's signed-in account and the freshly
    /// phone-verified account to both match the PIN's original owner.
    public func canRecover(account: String?, verified: String?) -> Bool {
        guard let owner, !owner.isEmpty else { return false }
        return owner == account && owner == verified
    }

    private static func randomSalt() -> Data {
        Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    }

    private static func hash(pin: String, salt: Data) -> Data {
        // Iterated salted SHA-256 stretching in pure CryptoKit (no CommonCrypto dependency).
        var digest = Data(SHA256.hash(data: salt + Data(pin.utf8)))
        for _ in 0..<2048 {
            digest = Data(SHA256.hash(data: salt + digest))
        }
        return digest
    }

    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}

/// Coordinates overlapping mute reasons so volume is captured once on the
/// first reason and restored cleanly to that baseline when the last clears.
public struct MuteGate: Equatable, Sendable {
    public enum Reason: Hashable, Sendable {
        case word
        case scene
        case landing
        case loading
    }

    private var baseline: Float?
    public private(set) var reasons: Set<Reason> = []

    public init() {}

    public var isMuted: Bool { !reasons.isEmpty }
    public var capturedBaseline: Float? { baseline }

    /// Returns the volume to write to the engine, or `nil` when no write is needed.
    public mutating func update(_ next: Set<Reason>, volume: Float) -> Float? {
        reasons = next
        if next.isEmpty {
            guard let restore = baseline else { return nil }
            baseline = nil
            return restore
        }
        if baseline == nil {
            baseline = volume
        }
        return volume == 0 ? nil : 0
    }

    /// Convenience to toggle a single reason.
    public mutating func set(_ reason: Reason, active: Bool, volume: Float) -> Float? {
        var next = reasons
        if active { next.insert(reason) } else { next.remove(reason) }
        return update(next, volume: volume)
    }

    /// Clears captured state for a brand-new playback engine instance.
    public mutating func reset() {
        reasons.removeAll()
        baseline = nil
    }
}
