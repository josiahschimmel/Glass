import Combine
import Foundation
import Security
import GlassCore

/// Device-local Content Filter store backed by a single Keychain record holding
/// enabled state, swearing level, salted PIN verifier, owner account ID, and
/// failed-attempt lockout state. Never synced to an account and never exported
/// in LocalBackup.
@MainActor
final class ContentFilterStore: ObservableObject {
    @Published private(set) var isEnabled: Bool = false
    @Published private(set) var level: ProfanityLevel = .strong
    @Published private(set) var hasPIN: Bool = false
    @Published private(set) var isLockedOut: Bool = false
    @Published private(set) var lockoutSecondsRemaining: Int = 0
    /// Settings can't be changed: the Keychain record can't be read, or it is gone
    /// while the mirror says the filter was on (see `recordMissing`).
    @Published private(set) var keychainUnreadable: Bool = false
    /// The record is gone for good (an install signed by another team can't see it).
    /// The filter stays on; only the PIN owner's account, verified on a phone, can set a new PIN.
    @Published private(set) var recordMissing: Bool = false

    private var mirrorOwner: String?
    private var policy: FilterPolicy?
    private var lockoutTimer: Timer?

    private static let service = "com.josiahschimmel.glass.contentFilter"
    private static let account = "policy.v1"
    private static let mirrorKey = Persistence.key("contentFilter.mirror.v1")

    private struct Mirror: Codable {
        var enabled: Bool
        var level: ProfanityLevel
        var hasPIN: Bool
        /// Account ID only, so a lost record can still be recovered by its owner.
        var owner: String?
    }

    init() {
        load()
    }

    var ownerAccountID: String? { policy?.owner ?? (recordMissing ? mirrorOwner : nil) }
    var ownerEmail: String? { policy?.ownerEmail }

    var canRecoverWithSignedInAccount: Bool {
        guard let owner = ownerAccountID, !owner.isEmpty,
              let signedIn = OrivioAccount.shared.userID else { return false }
        return owner == signedIn
    }

    func reload() {
        load()
    }

    /// First-time enable: creates the PIN and enables the filter at `.strong`
    /// ("Strong words and slurs only").
    func enableFirstTime(pin: String) -> Bool {
        guard !hasPIN, !keychainUnreadable else { return false }
        let owner = OrivioAccount.shared.userID
        let email = OrivioAccount.shared.email
        guard let created = FilterPolicy(pin: pin, owner: owner, ownerEmail: email, enabled: true, level: .strong) else {
            return false
        }
        guard saveToKeychain(created) else { return false }
        policy = created
        applyPublished(created)
        saveMirror(created)
        enforcePiPRestrictionIfNeeded()
        return true
    }

    /// Verifies `pin`, persisting any failed-attempt counter or lockout state immediately.
    func verifyPIN(_ pin: String) -> Bool {
        guard !keychainUnreadable, var current = policy else { return false }
        let now = Date()
        let ok = current.verify(pin, now: now)
        policy = current
        _ = saveToKeychain(current)
        refreshLockoutState(from: current, now: now)
        return ok
    }

    /// Turns the filter on or off after verifying `pin`.
    func setEnabled(_ enabled: Bool, pin: String) -> Bool {
        guard verifyPIN(pin), var current = policy else { return false }
        current.enabled = enabled
        if current.owner == nil, let uid = OrivioAccount.shared.userID {
            current.owner = uid
            current.ownerEmail = OrivioAccount.shared.email
        }
        guard saveToKeychain(current) else { return false }
        policy = current
        applyPublished(current)
        saveMirror(current)
        if enabled { enforcePiPRestrictionIfNeeded() }
        return true
    }

    /// Changes the swearing level after verifying `pin`.
    func setLevel(_ newLevel: ProfanityLevel, pin: String) -> Bool {
        guard verifyPIN(pin), var current = policy else { return false }
        current.level = newLevel
        guard saveToKeychain(current) else { return false }
        policy = current
        applyPublished(current)
        saveMirror(current)
        return true
    }

    /// Changes the PIN after verifying `currentPIN`.
    func changePIN(currentPIN: String, newPIN: String) -> Bool {
        guard verifyPIN(currentPIN), var current = policy else { return false }
        guard current.setPIN(newPIN, owner: OrivioAccount.shared.userID, ownerEmail: OrivioAccount.shared.email) else {
            return false
        }
        guard saveToKeychain(current) else { return false }
        policy = current
        applyPublished(current)
        saveMirror(current)
        return true
    }

    /// Resets the local PIN after Josiah verifies his signed-in Glass account on his phone.
    func resetPINAfterAccountVerification(verifiedAccountID: String, verifiedEmail: String?, newPIN: String) -> Bool {
        if recordMissing {
            return replaceMissingRecord(verifiedAccountID: verifiedAccountID, verifiedEmail: verifiedEmail, newPIN: newPIN)
        }
        guard !keychainUnreadable, var current = policy else { return false }
        guard current.canRecover(account: OrivioAccount.shared.userID, verified: verifiedAccountID) else {
            return false
        }
        guard current.setPIN(newPIN, owner: verifiedAccountID, ownerEmail: verifiedEmail ?? current.ownerEmail) else {
            return false
        }
        guard saveToKeychain(current) else { return false }
        policy = current
        applyPublished(current)
        saveMirror(current)
        return true
    }

    /// Refreshes lockout countdown for UI display.
    func refreshLockout() {
        guard let current = policy else { return }
        refreshLockoutState(from: current, now: Date())
    }

    // MARK: - Private

    /// Same account check as a normal reset; enabled state and level come from the mirror.
    private func replaceMissingRecord(verifiedAccountID: String, verifiedEmail: String?, newPIN: String) -> Bool {
        guard canRecoverWithSignedInAccount, verifiedAccountID == mirrorOwner,
              let created = FilterPolicy(pin: newPIN, owner: verifiedAccountID, ownerEmail: verifiedEmail,
                                         enabled: isEnabled, level: level),
              saveToKeychain(created) else { return false }
        policy = created
        recordMissing = false
        keychainUnreadable = false
        applyPublished(created)
        saveMirror(created)
        return true
    }

    private func load() {
        let mirror = Persistence.load(Mirror.self, key: Self.mirrorKey)
        recordMissing = false
        mirrorOwner = mirror?.owner
        switch readFromKeychain() {
        case .found(let loaded):
            keychainUnreadable = false
            policy = loaded
            applyPublished(loaded)
            saveMirror(loaded)
        case .notFound:
            policy = nil
            // Fail closed if our local mirror knows a filter was previously enabled
            // but the Keychain record disappeared unexpectedly.
            if let mirror, mirror.enabled {
                keychainUnreadable = true
                recordMissing = true
                isEnabled = true
                level = mirror.level
                hasPIN = mirror.hasPIN
            } else {
                keychainUnreadable = false
                isEnabled = false
                level = .strong
                hasPIN = false
            }
        case .unreadable:
            policy = nil
            keychainUnreadable = true
            // Fail closed: keep filter active if mirror says it was enabled.
            isEnabled = mirror?.enabled ?? false
            level = mirror?.level ?? .strong
            hasPIN = mirror?.hasPIN ?? true
        }
    }

    private func applyPublished(_ current: FilterPolicy) {
        isEnabled = current.enabled
        level = current.level
        hasPIN = true
        refreshLockoutState(from: current, now: Date())
    }

    private func refreshLockoutState(from current: FilterPolicy, now: Date) {
        let remaining = Int(ceil(current.remainingLockout(at: now)))
        isLockedOut = remaining > 0
        lockoutSecondsRemaining = max(0, remaining)
        if remaining > 0 {
            if lockoutTimer == nil {
                let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.refreshLockout() }
                }
                RunLoop.main.add(timer, forMode: .default)
                lockoutTimer = timer
            }
        } else {
            lockoutTimer?.invalidate()
            lockoutTimer = nil
        }
    }

    private func saveMirror(_ current: FilterPolicy) {
        let mirror = Mirror(enabled: current.enabled, level: current.level, hasPIN: true, owner: current.owner)
        Persistence.save(mirror, key: Self.mirrorKey, compressed: false)
    }

    /// PiP is disabled on all routes while the filter is on. If a player is
    /// already parked in PiP when the filter turns on, pause and restore it.
    private func enforcePiPRestrictionIfNeeded() {
        guard isEnabled, let parked = PlayerPresenter.shared.parkedModel else { return }
        parked.handleFilterEnabledWhileInPiP()
    }

    // MARK: - Keychain

    private enum KeychainRead {
        case found(FilterPolicy)
        case notFound
        case unreadable
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }

    private func readFromKeychain() -> KeychainRead {
        var query = baseQuery()
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return .notFound }
        guard status == errSecSuccess, let data = item as? Data,
              let decoded = try? JSONDecoder().decode(FilterPolicy.self, from: data) else {
            return .unreadable
        }
        return .found(decoded)
    }

    private func saveToKeychain(_ value: FilterPolicy) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let query = baseQuery()
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return true }
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }
}
