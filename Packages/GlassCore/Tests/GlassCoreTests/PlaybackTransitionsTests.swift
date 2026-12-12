import XCTest
@testable import GlassCore

@MainActor
final class PlaybackTransitionsTests: XCTestCase {
    func testSupersededResolverCannotCommitOrClearReplacement() async {
        let transitions = PlaybackTransitions()
        var commits: [String] = []
        var replacement: Task<Void, Never>?
        var lastToken: UInt64?
        let old = transitions.start { token in
            replacement = transitions.start { newToken in
                lastToken = newToken
                if transitions.isCurrent(newToken) { commits.append("new") }
            }
            XCTAssertTrue(Task.isCancelled)
            if transitions.isCurrent(token) { commits.append("old") }
        }
        await old?.value
        await replacement?.value
        XCTAssertEqual(commits, ["new"])
        if let lastToken { XCTAssertFalse(transitions.isCurrent(lastToken)) }
    }

    func testTeardownRejectsLateResultsAndFutureOpens() async {
        let transitions = PlaybackTransitions()
        let pending = transitions.start { token in
            transitions.teardown()
            XCTAssertTrue(Task.isCancelled)
            XCTAssertFalse(transitions.isCurrent(token))
        }
        await pending?.value
        XCTAssertTrue(transitions.isTornDown)
        let afterExit = transitions.start { _ in XCTFail("Reopened after teardown") }
        XCTAssertNil(afterExit)
    }

    func testCancellationBeforeResolutionStarts() async {
        let transitions = PlaybackTransitions()
        let pending = transitions.start { _ in XCTFail("Started an obsolete request") }
        transitions.cancel()
        await pending?.value
        XCTAssertTrue(pending?.isCancelled == true)
    }
}
