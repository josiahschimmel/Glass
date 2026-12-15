import XCTest
@testable import GlassCore

final class RemoteApplyTests: XCTestCase {
    private struct Prefs: Equatable { var a = 1; var b = "x" }

    func testIdenticalSettingsAreNotReapplied() {
        XCTAssertFalse(RemoteApply.shouldApply(current: Prefs(), incoming: Prefs()))
        XCTAssertTrue(RemoteApply.shouldApply(current: Prefs(), incoming: Prefs(a: 2)))
    }

    func testAddonListUnchangedOnlyWhenOrderAndSwitchesMatch() {
        let a = RemoteApply.AddonEntry(url: "https://a/manifest.json", enabled: true)
        let b = RemoteApply.AddonEntry(url: "https://b/manifest.json", enabled: true)
        XCTAssertFalse(RemoteApply.addonListChanged(current: [a, b], incoming: [a, b]))
        XCTAssertTrue(RemoteApply.addonListChanged(current: [a, b], incoming: [b, a]), "order counts")
        var off = b; off.enabled = false
        XCTAssertTrue(RemoteApply.addonListChanged(current: [a, b], incoming: [a, off]), "enabled counts")
        XCTAssertTrue(RemoteApply.addonListChanged(current: [a], incoming: [a, b]))
    }
}

final class ProgressSnapshotTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func rows() -> [ProgressSnapshot.Row] {
        [.init(id: "old", updatedAt: now.addingTimeInterval(-3600)),
         .init(id: "fresh", updatedAt: now.addingTimeInterval(-30)),
         .init(id: "silent", updatedAt: now.addingTimeInterval(-3600), isSilent: true),
         .init(id: "kept", updatedAt: now.addingTimeInterval(-3600))]
    }

    func testFullSnapshotDropsOldRowsItLacks() {
        let drop = ProgressSnapshot.rowsToDrop(local: rows(), remoteIDs: ["kept"], isFullSnapshot: true, now: now)
        XCTAssertEqual(drop, ["old"], "fresh (push in flight) and silent rows stay")
    }

    func testRestoreBackupNeverDropsLocalRows() {
        let drop = ProgressSnapshot.rowsToDrop(local: rows(), remoteIDs: [], isFullSnapshot: false, now: now)
        XCTAssertTrue(drop.isEmpty)
    }
}

final class ProfilePINTests: XCTestCase {
    func testNoLockIsOpen() {
        XCTAssertTrue(ProfilePIN.unlocks(pinEnabled: false, storedHash: nil, enteredHash: "x"))
    }

    func testLockWithHashNeedsTheRightPIN() {
        XCTAssertTrue(ProfilePIN.unlocks(pinEnabled: true, storedHash: "h1", enteredHash: "h1"))
        XCTAssertFalse(ProfilePIN.unlocks(pinEnabled: true, storedHash: "h1", enteredHash: "h2"))
    }

    func testLockWithoutHashFailsClosed() {
        XCTAssertFalse(ProfilePIN.unlocks(pinEnabled: true, storedHash: nil, enteredHash: "anything"))
        XCTAssertFalse(ProfilePIN.unlocks(pinEnabled: true, storedHash: "", enteredHash: ""))
    }
}

final class ProfileStorageKeysTests: XCTestCase {
    func testMatchesOnlyThatProfilesKeys() {
        XCTAssertTrue(ProfileStorageKeys.belongs("orivio.library.v1.p2", prefix: "orivio.", profile: 2))
        XCTAssertTrue(ProfileStorageKeys.belongs("orivio.trakt.historySent.v1.p2", prefix: "orivio.", profile: 2))
        XCTAssertFalse(ProfileStorageKeys.belongs("orivio.library.v1.p12", prefix: "orivio.", profile: 2))
        XCTAssertFalse(ProfileStorageKeys.belongs("orivio.library.v1.p2", prefix: "orivio.", profile: 1))
        XCTAssertFalse(ProfileStorageKeys.belongs("orivio.library.v1", prefix: "orivio.", profile: 2), "unscoped device keys stay")
        XCTAssertFalse(ProfileStorageKeys.belongs("other.library.v1.p2", prefix: "orivio.", profile: 2))
    }
}
