import XCTest
import GlassCore

final class SourceRankingTests: XCTestCase {
    private struct Link: Equatable {
        let id: Int
        let score: Int
        let rank: Int
    }

    private let links = [
        Link(id: 0, score: 30, rank: 5),
        Link(id: 1, score: -5, rank: 1),
        Link(id: 2, score: 30, rank: 3),
        Link(id: 3, score: 20, rank: 1),
        Link(id: 4, score: 30, rank: 4)
    ]

    func testScoreAndProviderOrderBreakTiesByArrival() {
        let glass = SourceRanking(score: \Link.score)
        let provider = SourceRanking(score: \Link.score, addonRank: \.rank)
        XCTAssertEqual(glass.ordered(links).map(\.id), [0, 2, 4, 3, 1])
        XCTAssertEqual(provider.ordered(links).map(\.id), [1, 3, 2, 4, 0])
        for count in 0...links.count {
            let batch = Array(links.prefix(count))
            for ranking in [glass, provider] {
                let ordered = ranking.ordered(batch)
                XCTAssertEqual(ranking.best(batch), ordered.first)
                XCTAssertEqual(ranking.preview(batch), Array(ordered.prefix(3)))
            }
        }
    }

    func testBothModesOnlyRankLinksSurvivingFilters() {
        let releases = ["720p DV", "4K DV AV1", "4K HDR", "4K DV", "4K DV", "4K DV", "1080p DV", "DV"]
        let candidates = releases.enumerated().compactMap { i, text -> Link? in
            let traits = StreamTraits(allText: text, name: nil, videoSize: i == 3 ? 100_000 : nil)
            guard traits.passesLinkFilters(isTorrent: i == 4, minimumResolution: "1080p", hideAV1: true,
                                           hdrOnly: true, dolbyVisionOnly: true, cachedOnly: true) else { return nil }
            return Link(id: i, score: i, rank: i)
        }
        XCTAssertEqual(SourceRanking(score: \Link.score).ordered(candidates).map(\.id), [7, 6, 5])
        XCTAssertEqual(SourceRanking(score: \Link.score, addonRank: \.rank).ordered(candidates).map(\.id), [5, 6, 7])
        XCTAssertFalse(StreamTraits(allText: "4K SDR", name: nil)
            .passesLinkFilters(isTorrent: false, minimumResolution: nil, hideAV1: false,
                               hdrOnly: true, dolbyVisionOnly: false, cachedOnly: false))
    }
}
