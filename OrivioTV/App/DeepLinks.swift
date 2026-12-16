import Foundation
import GlassCore

/// Glass links plus older Orivio, Stremio and install-specific schemes.
@MainActor
enum DeepLinks {
    static func handle(_ url: URL, router: Router) {
        let bundleID = Bundle.main.bundleIdentifier
        guard TopShelfLink.accepts(url, bundleID: bundleID) else { return }
        let host = url.host?.lowercased() ?? ""

        // stremio://…/manifest.json → the one AIOStreams manifest.
        if url.lastPathComponent == "manifest.json", !["play", "resume", "meta", "detail"].contains(host) {
            Task {
                let result = await AppStores.shared.addons.setSingleManifest(url.absoluteString)
                switch result {
                case .success(let saved):
                    let host = URL(string: saved)?.host ?? "AIOStreams"
                    ToastCenter.shared.show("AIOStreams set to \(host)", systemImage: "link")
                case .failure(let e): ToastCenter.shared.show(e.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                }
            }
            return
        }

        switch host {
        case "meta", "detail", "resume", "play":
            guard let link = TopShelfLink(url: url, bundleID: bundleID), MetaItem.isOnDemandType(link.type) else { return }
            Task {
                // Persist the old position before reading progress or changing
                // routes; a title that is playing leaves through its exit.
                await PlayerPresenter.shared.dismissForDeepLink()
                router.tab = .home
                router.popToRoot(.home)
                let actions = PlayActions(router: router)
                let meta = MetaItem(id: link.metaID, type: link.type, name: link.title)
                if host == "meta" || host == "detail" {
                    actions.openDetail(meta)
                } else {
                    play(link, meta: meta, actions: actions)
                }
            }
        case "x-callback-url", "callback", "external":
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let action = url.pathComponents.first(where: { $0 != "/" }) ?? q.first(where: { $0.name == "action" })?.value ?? ""
            if action.contains("fail") || action.contains("error") {
                let msg = q.first(where: { $0.name == "errorMessage" || $0.name == "message" })?.value ?? "Playback couldn't start."
                ToastCenter.shared.show(msg, systemImage: "exclamationmark.triangle.fill")
            }
        default:
            break
        }
    }

    private static func play(_ link: TopShelfLink, meta: MetaItem, actions: PlayActions) {
        let progress = AppStores.shared.progress
        // Older snapshots identified only the show. Never substitute another
        // episode when the link already specified the requested video.
        if link.videoID == nil, meta.isSeries {
            guard let row = progress.inProgress.first(where: { $0.metaID == meta.id }) else {
                actions.openDetail(meta)
                return
            }
            let video = MetaVideo(id: row.videoID ?? row.id, title: row.episodeTitle ?? "",
                                  season: row.season, episode: row.episode)
            actions.resume(meta: row.meta, video: video, hasProgress: true)
            return
        }
        let row = progress.progress(for: link.progressKey)
        let video = link.videoID.map {
            MetaVideo(id: $0, title: link.episodeTitle.isEmpty ? (row?.episodeTitle ?? "") : link.episodeTitle,
                      season: link.season ?? row?.season, episode: link.episode ?? row?.episode,
                      thumbnail: row?.episodeThumbnail)
        }
        let target = row?.metaID == meta.id ? row?.meta ?? meta : meta
        actions.resume(meta: target, video: video, hasProgress: row != nil)
    }
}
