import XCTest
@testable import GlassCore

final class FilterPolicyTests: XCTestCase {
    func testPINValidationAndSaltedVerification() throws {
        XCTAssertNil(FilterPolicy(pin: "123", owner: "u1"))
        XCTAssertNil(FilterPolicy(pin: "12345", owner: "u1"))
        XCTAssertNil(FilterPolicy(pin: "12a4", owner: "u1"))

        var policy = try XCTUnwrap(FilterPolicy(pin: "2468", owner: "user-1", ownerEmail: "j@example.com"))
        XCTAssertTrue(policy.enabled)
        XCTAssertEqual(policy.level, .strong)
        XCTAssertEqual(policy.owner, "user-1")
        XCTAssertTrue(policy.verify("2468"))
        XCTAssertFalse(policy.verify("0000"))

        // Two policies with the same PIN produce different encoded verifiers because of random salt.
        let other = try XCTUnwrap(FilterPolicy(pin: "2468", owner: "user-1"))
        let dataA = try JSONEncoder().encode(policy)
        let dataB = try JSONEncoder().encode(other)
        XCTAssertNotEqual(dataA, dataB)
    }

    func testLockoutAfterFiveFailuresAndResetOnSuccess() throws {
        var policy = try XCTUnwrap(FilterPolicy(pin: "1357", owner: nil))
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        for i in 0..<4 {
            XCTAssertFalse(policy.verify("9999", now: t0.addingTimeInterval(Double(i))))
            XCTAssertFalse(policy.isLockedOut(at: t0.addingTimeInterval(Double(i))))
        }
        // 5th failure triggers 60 s cooldown.
        let t4 = t0.addingTimeInterval(4)
        XCTAssertFalse(policy.verify("9999", now: t4))
        XCTAssertTrue(policy.isLockedOut(at: t4.addingTimeInterval(1)))
        XCTAssertEqual(policy.remainingLockout(at: t4), 60, accuracy: 0.01)

        // Even the right PIN is rejected during cooldown.
        XCTAssertFalse(policy.verify("1357", now: t4.addingTimeInterval(30)))

        // After 60 s, a wrong try doubles cooldown to 120 s.
        let tAfter = t4.addingTimeInterval(61)
        XCTAssertFalse(policy.verify("0000", now: tAfter))
        XCTAssertEqual(policy.remainingLockout(at: tAfter), 120, accuracy: 0.01)

        // After 120 s, correct PIN succeeds and clears failures.
        let tFinal = tAfter.addingTimeInterval(121)
        XCTAssertTrue(policy.verify("1357", now: tFinal))
        XCTAssertEqual(policy.failures, 0)
        XCTAssertFalse(policy.isLockedOut(at: tFinal))
    }

    func testSetPINAndAccountRecoveryPinning() throws {
        var policy = try XCTUnwrap(FilterPolicy(pin: "1111", owner: "owner-uid"))
        XCTAssertTrue(policy.canRecover(account: "owner-uid", verified: "owner-uid"))
        XCTAssertFalse(policy.canRecover(account: "other-uid", verified: "owner-uid"))
        XCTAssertFalse(policy.canRecover(account: "owner-uid", verified: "other-uid"))
        XCTAssertFalse(policy.canRecover(account: nil, verified: "owner-uid"))

        let noOwner = try XCTUnwrap(FilterPolicy(pin: "1111", owner: nil))
        XCTAssertFalse(noOwner.canRecover(account: "owner-uid", verified: "owner-uid"))

        XCTAssertFalse(policy.setPIN("abc"))
        XCTAssertTrue(policy.setPIN("9876"))
        XCTAssertFalse(policy.verify("1111"))
        XCTAssertTrue(policy.verify("9876"))
    }

    func testMuteGateOverlappingReasonsAndBaselineRestore() {
        var gate = MuteGate()
        XCTAssertNil(gate.update([], volume: 0.6))

        // First reason captures baseline (0.6) and requests 0.
        XCTAssertEqual(gate.update([.word], volume: 0.6), 0)
        XCTAssertEqual(gate.capturedBaseline, 0.6)

        // Adding another reason while already at 0 requires no redundant write.
        XCTAssertNil(gate.update([.word, .scene], volume: 0))

        // Removing one reason while another remains keeps audio muted.
        XCTAssertNil(gate.update([.scene], volume: 0))

        // Removing the final reason restores baseline (0.6).
        XCTAssertEqual(gate.update([], volume: 0), 0.6)
        XCTAssertNil(gate.capturedBaseline)
        XCTAssertNil(gate.update([], volume: 0.6))
    }

    func testMuteGatePreservesZeroBaselineAndReappliesAfterRebuild() {
        var gate = MuteGate()
        XCTAssertNil(gate.update([.loading], volume: 0))
        XCTAssertEqual(gate.capturedBaseline, 0)
        // If host rebuild resets volume to 1.0 while still muted, gate writes 0 again.
        XCTAssertEqual(gate.update([.loading], volume: 1.0), 0)
        // Clearing restores original 0 baseline.
        XCTAssertEqual(gate.update([], volume: 0), 0)
    }
}
