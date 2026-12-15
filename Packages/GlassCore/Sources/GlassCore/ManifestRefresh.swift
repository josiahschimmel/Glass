import Foundation

public enum ManifestRefresh {
    /// Count attempts, including failures. A clock correction must not block refresh forever.
    public static func isDue(lastAttempt: Date?, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        let age = now.timeIntervalSince(lastAttempt)
        return age < 0 || age >= 10 * 60
    }

    public static func shouldReplace<Manifest: Equatable>(_ current: Manifest, with fetched: Manifest?,
                                                         id: KeyPath<Manifest, String>,
                                                         isPlaceholder: KeyPath<Manifest, Bool>) -> Bool {
        guard let fetched, !fetched[keyPath: isPlaceholder], !current[keyPath: isPlaceholder],
              !current[keyPath: id].isEmpty, fetched[keyPath: id] == current[keyPath: id] else { return false }
        return fetched != current
    }
}
