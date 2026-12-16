import Foundation

/// §9.1 Local Backup: the active profile's add-ons, library, progress,
/// watched marks, ratings, collections and preferences as one JSON blob.
/// Passwords, account and Trakt tokens, debrid keys and the TMDB key are
/// never included. Add-on links are: an AIOStreams link opens that setup.
/// Import merges: nothing already on this Apple TV is removed.
@MainActor
enum LocalBackup {
    struct Blob: Codable {
        var app = "glass-tvos"
        var version = 1
        var createdAt = Date()
        var addons: [String]
        var library: [LibraryItem]
        var progress: [WatchProgress]
        var watched: [WatchedItem]
        var collections: [OrivioCollection]
        var preferences: OrivioSync.PreferencesSnapshot
    }

    static var filename: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return "glass-backup-\(f.string(from: Date())).json"
    }

    static func export() -> String {
        let s = AppStores.shared
        var tmdb = s.tmdb.value
        tmdb.apiKey = ""
        let prefs = OrivioSync.PreferencesSnapshot(appearance: s.appearance.value, home: s.home.value, player: s.player.value, tmdb: tmdb,
                                                   torrent: s.torrent.value, traktFlags: s.traktFlags.value,
                                                   ratings: s.ratings.ratings)
        let blob = Blob(addons: s.addons.addons.map(\.manifestURL), library: s.library.items,
                        progress: Array(s.progress.allEntries.values), watched: Array(s.watched.items.values),
                        collections: s.collections.library, preferences: prefs)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return (try? enc.encode(blob)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    struct Summary { var addons = 0, library = 0, progress = 0, watched = 0, collections = 0 }

    enum ImportError: LocalizedError {
        case unreadable
        var errorDescription: String? { "That isn't a Glass backup." }
    }

    static func importBackup(_ text: String) async throws -> Summary {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let data = text.data(using: .utf8), let blob = try? dec.decode(Blob.self, from: data),
              blob.app == "glass-tvos" || blob.app == "orivio-tvos" else {
            throw ImportError.unreadable
        }
        let s = AppStores.shared
        var summary = Summary()

        summary.addons = await s.addons.importURLs(blob.addons.joined(separator: "\n"))

        let libIDs = Set(s.library.items.map(\.id))
        let newLib = blob.library.filter { !libIDs.contains($0.id) }
        summary.library = newLib.count
        s.library.applyRemote(s.library.items + newLib)

        summary.progress = blob.progress.filter { p in s.progress.entries[p.id].map { p.updatedAt > $0.updatedAt } ?? true }.count
        // A merge: rows missing from the file stay (and so does the account's copy).
        s.progress.applyRemote(blob.progress, isFullSnapshot: false)

        let newWatched = blob.watched.filter { s.watched.items[$0.id] == nil }
        summary.watched = newWatched.count
        s.watched.applyRemote(Array(s.watched.items.values) + newWatched)

        let collIDs = Set(s.collections.library.map(\.id))
        let newColl = blob.collections.filter { !collIDs.contains($0.id) }
        summary.collections = newColl.count
        s.collections.applyRemote(s.collections.library + newColl)

        // Preferences: keep this device's keys.
        let p = blob.preferences
        s.appearance.applyRemote(p.appearance)
        s.home.applyRemote(p.home)
        s.player.applyRemote(p.player)
        var tmdb = p.tmdb
        tmdb.apiKey = s.tmdb.value.apiKey
        s.tmdb.applyRemote(tmdb)
        s.torrent.applyRemote(p.torrent)
        s.traktFlags.applyRemote(p.traktFlags)
        if let r = p.ratings { s.ratings.applyRemote(s.ratings.ratings.merging(r) { local, _ in local }) }

        // Push the merged result to the account on the next sync.
        for kind: SyncKind in [.library, .watchProgress, .watched, .collections, .profileSettings, .homeCatalog] {
            SyncSignals.markDirty(kind)
        }
        return summary
    }
}
