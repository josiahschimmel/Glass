import Foundation

// MARK: - SY1 / SY1b: skip re-applying what is already here

/// A full account sync hands every settings store and the add-on list back on
/// every pass. Re-applying an identical value still fired `@Published`, wrote
/// to disk and redrew RootView and Home, about every 30 s.
public enum RemoteApply {
    /// A settings value from the account is applied only when it differs.
    public static func shouldApply<T: Equatable>(current: T, incoming: T) -> Bool {
        current != incoming
    }

    public struct AddonEntry: Equatable, Sendable {
        public var url: String
        public var enabled: Bool

        public init(url: String, enabled: Bool) {
            self.url = url
            self.enabled = enabled
        }
    }

    /// The account's add-on list (already normalized) against the installed
    /// one. Order and the enabled switch both count; manifests don't (the
    /// account stores URLs only, and installed manifests are kept).
    public static func addonListChanged(current: [AddonEntry], incoming: [AddonEntry]) -> Bool {
        current != incoming
    }
}

// MARK: - B1: Restore Backup merges

public enum ProgressSnapshot {
    public struct Row: Equatable, Sendable {
        public var id: String
        public var updatedAt: Date
        /// A transient row this device has not pushed yet.
        public var isSilent: Bool

        public init(id: String, updatedAt: Date, isSilent: Bool = false) {
            self.id = id
            self.updatedAt = updatedAt
            self.isSilent = isSilent
        }
    }

    /// Rows a remote is younger than this are kept even when a full snapshot
    /// lacks them (the push may still be in flight).
    public static let pushGrace: TimeInterval = 120

    /// Which local rows to delete after applying `remoteIDs`.
    /// - A full account snapshot: rows it no longer has were removed on
    ///   another device, unless they are silent or newer than the grace.
    /// - A merge (Restore Backup): nothing local is ever removed.
    public static func rowsToDrop(local: [Row], remoteIDs: Set<String>, isFullSnapshot: Bool, now: Date) -> Set<String> {
        guard isFullSnapshot else { return [] }
        let cutoff = now.addingTimeInterval(-pushGrace)
        return Set(local.filter { !remoteIDs.contains($0.id) && !$0.isSilent && $0.updatedAt < cutoff }.map(\.id))
    }
}

// MARK: - B3: profile PIN

public enum ProfilePIN {
    /// - No lock: open.
    /// - A lock with a local hash: the entered PIN must match it.
    /// - A lock without a local hash (set on another device, or the hash was
    ///   lost): closed. Accepting any PIN here used to unlock the profile AND
    ///   push the guess as the account's new PIN.
    public static func unlocks(pinEnabled: Bool, storedHash: String?, enteredHash: String) -> Bool {
        guard pinEnabled else { return true }
        guard let storedHash, !storedHash.isEmpty else { return false }
        return storedHash == enteredHash
    }
}

// MARK: - B4: a deleted profile's stored data

public enum ProfileStorageKeys {
    /// Per-profile keys end in `.p<id>` (`Persistence.key(_:profile:)`).
    /// `.p1` must not match `.p12`.
    public static func belongs(_ key: String, prefix: String, profile: Int) -> Bool {
        key.hasPrefix(prefix) && key.hasSuffix(".p\(profile)")
    }
}
