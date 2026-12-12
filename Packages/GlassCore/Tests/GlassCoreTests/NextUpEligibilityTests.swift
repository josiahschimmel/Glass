import XCTest
import GlassCore

final class NextUpEligibilityTests: XCTestCase {
    private func eligible(_ videoID: String?, episode: Int? = 2,
                          watched: Set<String> = [], finished: Set<String> = []) -> Bool {
        NextUpEligibility.allowsActions(videoID: videoID, showID: "show", season: 1, episode: episode,
                                        isWatched: watched.contains, isFinished: finished.contains)
    }

    func testUnwatchedThenSyncedThenReplaced() {
        XCTAssertTrue(eligible("show:1:2"))
        let watched: Set<String> = ["show:1:2"]
        XCTAssertFalse(eligible("show:1:2", watched: watched))
        XCTAssertTrue(eligible("show:1:3", episode: 3, watched: watched))
    }

    func testFinishedProgressBlocksWithoutWatchedMark() {
        XCTAssertFalse(eligible("provider", finished: ["provider"]))
        XCTAssertFalse(eligible("provider", finished: ["show:1:2"]))
        XCTAssertTrue(eligible("provider", finished: ["other:1:2", "show:2:2"]))
    }

    func testProviderAndSyncIDsBothBlockWatchedEpisodes() {
        XCTAssertFalse(eligible("provider", watched: ["provider"]))
        XCTAssertFalse(eligible("provider", watched: ["show:1:2"]))
        XCTAssertFalse(eligible("provider", episode: nil, watched: ["provider"]))
    }

    func testMissingTargetCannotLaunch() {
        XCTAssertFalse(eligible(nil))
        XCTAssertFalse(eligible(""))
    }
}
