import XCTest
import GlassCore

final class SourceFailoverTests: XCTestCase {
    private struct Link: Identifiable {
        let id: Int
        var addon = "A"
        var resolution: String? = "2160p"
        var score = 0
        var rank = 0
        var uncached = false
        var rejected = false
    }

    private func candidates(_ links: [Link], current: Link = Link(id: 0), providerOrder: Bool = false) -> [Int] {
        let ranking = SourceRanking(score: \Link.score, addonRank: providerOrder ? \.rank : nil)
        return ranking.failover(after: current, in: links, addon: \.addon, resolution: \.resolution,
                                isUncachedTorrent: { $0.uncached }, excluding: { $0.rejected }).map(\.id)
    }

    func testSingleAddonKeeps4KBeforeHigherScoredOrEarlier1080p() {
        let links = [Link(id: 0), Link(id: 1, resolution: "1080p", score: 90, rank: 1),
                     Link(id: 2, score: 10, rank: 2), Link(id: 3, score: 30, rank: 3)]
        XCTAssertEqual(candidates(links), [3, 2, 1])
        XCTAssertEqual(candidates(links, providerOrder: true), [2, 3, 1])
    }

    func testOtherAddonFollowsSameAddonAndUncachedTorrentsComeLast() {
        let links = [Link(id: 1, addon: "B", resolution: nil, score: 100),
                     Link(id: 2, uncached: true), Link(id: 3, addon: "B"),
                     Link(id: 4, resolution: "720p"), Link(id: 5),
                     Link(id: 6, rejected: true), Link(id: 7, addon: "B", uncached: true)]
        for provider in [true, false] {
            XCTAssertEqual(candidates(links, providerOrder: provider), [5, 4, 3, 1, 2, 7])
        }
    }

    func testUnknownResolutionKeepsOrderWithinEachAddonGroup() {
        let links = [Link(id: 1, resolution: nil), Link(id: 2, score: 10), Link(id: 3, addon: "B", score: 50)]
        XCTAssertEqual(candidates(links, current: Link(id: 0, resolution: nil)), [2, 1, 3])
        XCTAssertEqual(candidates([Link(id: 0), Link(id: 1, rejected: true)]), [])
    }
}
