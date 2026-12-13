import SwiftUI

/// Entry points shared by every screen: open Detail, go to Sources, resume.
@MainActor
struct PlayActions {
    let router: Router

    func openDetail(_ meta: MetaItem, siblings: [MetaItem] = []) {
        router.push(.detail(meta, siblings: siblings))
    }

    /// Play/Pause on a card → straight to the source list ("Play Manually").
    func playManually(_ meta: MetaItem, video: MetaVideo? = nil) {
        router.push(.streams(StreamsRequest(meta: meta, video: video, mode: .manual)))
    }

    func play(_ meta: MetaItem, video: MetaVideo?, mode: StreamsMode = .normal) {
        router.push(.streams(StreamsRequest(meta: meta, video: video, mode: mode)))
    }

    /// Continue Watching resume: re-scrape, auto-play the matching link.
    func resume(_ item: ContinueWatchingItem, fromStart: Bool = false) {
        resume(meta: item.meta, video: item.video, hasProgress: item.progress != nil, fromStart: fromStart)
    }

    /// Home cards and Top Shelf use the same source selection route.
    func resume(meta: MetaItem, video: MetaVideo?, hasProgress: Bool, fromStart: Bool = false) {
        play(meta, video: video, mode: hasProgress ? .resume(fromStart: fromStart) : .normal)
    }
}

extension View {
    /// Play/Pause on a focused card.
    func onPlayPause(_ action: @escaping () -> Void) -> some View {
        onPlayPauseCommand(perform: action)
    }
}
