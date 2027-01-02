import Combine
import Foundation
import GlassCore

/// Device-local storage for confirmed MovieContentFilter (.mcf) and Glass JSON
/// nudity scene lists. Stored under `Persistence.dataURL` (outside `OrivioCache`),
/// never synced to an account, and never exported in `LocalBackup`.
@MainActor
final class SceneFilterStore: ObservableObject {
    @Published private(set) var lists: [SceneList] = []

    private static let fileURL = Persistence.dataURL.appendingPathComponent("content-filter-scenes.v1.json")

    init() {
        load()
    }

    func load() {
        lists = Persistence.loadFile([SceneList].self, url: Self.fileURL) ?? []
    }

    func saveNow() {
        Persistence.saveFile(lists, url: Self.fileURL, compressed: false)
    }

    /// Finds a confirmed scene list matching the exact currently playing release.
    func match(meta: MetaItem, video: MetaVideo?, entry: StreamEntry, duration: Double) -> SceneList? {
        guard duration.isFinite, duration > 0 else { return nil }
        let candidateIDs = Array(Set([meta.imdbID, meta.id].compactMap { $0 }.filter { !$0.isEmpty }))
        let episode = meta.isSeries ? video : nil
        guard !meta.isSeries || episode != nil else { return nil }
        let hints = entry.stream.behaviorHints
        let filename = hints?.filename
        let videoHash = hints?.videoHash
        let videoSize = hints?.videoSize ?? entry.sizeBytes
        let release = filename ?? (entry.fullName.isEmpty ? nil : entry.fullName)

        for titleID in candidateIDs {
            let descriptor = SceneList(
                titleID: titleID,
                title: meta.name,
                duration: duration,
                filename: filename,
                videoHash: videoHash,
                videoSize: videoSize,
                season: episode?.season,
                episode: episode?.episode,
                episodeID: episode?.id,
                release: release
            )
            if let found = lists.first(where: { $0.matches(descriptor) }) {
                return found
            }
        }
        return nil
    }

    func upsert(_ list: SceneList) throws {
        try list.validate()
        if let idx = lists.firstIndex(where: { $0.storageKey == list.storageKey }) {
            lists[idx] = list
        } else {
            lists.append(list)
        }
        lists.sort { ($0.title ?? $0.titleID).localizedCaseInsensitiveCompare($1.title ?? $1.titleID) == .orderedAscending }
        saveNow()
    }

    func remove(storageKey: String) {
        lists.removeAll { $0.storageKey == storageKey }
        saveNow()
    }

    func exportJSON(for list: SceneList) -> String {
        list.exportJSON() ?? "{}"
    }

    func exportAllJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(lists)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}
