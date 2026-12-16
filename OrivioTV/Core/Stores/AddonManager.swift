import Foundation
import CryptoKit
import GlassCore

/// Installed add-ons per profile (order + enabled). Manifests are persisted
/// zlib-compressed — one big catalog add-on is ~270 KB of JSON per profile.
@MainActor
final class AddonManager: ObservableObject, ProfileScoped {
    @Published private(set) var addons: [InstalledAddon] = []
    @Published private(set) var installing = false
    @Published var lastError: String?

    private let baseKey = "addons.v1"
    private var lastRefresh: Date = .distantPast
    var usesPrimaryProfile: () -> Bool = { false } {
        // AppStores supplies the sharing policy after this store's initial load.
        didSet { if storageProfile != ProfileScope.current { load() } }
    }

    init() {
        load()
    }

    private var storageProfile: Int { usesPrimaryProfile() ? 1 : ProfileScope.current }

    private func load() {
        let profile = storageProfile
        if let stored = Persistence.loadScoped([InstalledAddon].self, base: baseKey, profile: profile) {
            addons = stored
        } else {
            addons = DefaultAddons.all.map { url in
                InstalledAddon(manifestURL: url, manifest: .placeholder(name: url.contains("cinemeta") ? "Cinemeta" : "OpenSubtitles v3"))
            }
        }
        Task {
            guard profile == storageProfile else { return }
            if let url = streamManifestURL, addon(id: url)?.manifest.isPlaceholder == false {
                await refreshStreamManifestIfDue()
            } else {
                await refreshPlaceholders()
            }
        }
    }

    func reloadForActiveProfile() {
        load()
        NotificationCenter.default.post(name: .orivioAddonsChanged, object: nil)
    }

    private func save(markDirty: Bool = true) {
        // Installed manifests (catalogs, extras, resources) are a sizeable
        // encode; keep the press that installs or removes an add-on responsive.
        Persistence.saveScopedInBackground(addons, base: baseKey, profile: storageProfile)
        if markDirty { SyncSignals.markDirty(.addons) }
        NotificationCenter.default.post(name: .orivioAddonsChanged, object: nil)
    }

    var enabled: [InstalledAddon] { addons.filter(\.enabled) }

    /// The catalog/stream manifest, when one is installed beside OpenSubtitles.
    var streamManifestURL: String? {
        addons.first { !DefaultAddons.isOpenSubtitles($0) }?.manifestURL
    }

    /// Saves the single AIOStreams URL. An empty string clears it. OpenSubtitles
    /// stays installed either way. Other catalog and stream add-ons are removed
    /// only after a URL parses and its manifest loads.
    @discardableResult
    func setSingleManifest(_ raw: String) async -> Result<String, Error> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            addons.removeAll { !DefaultAddons.isOpenSubtitles($0) }
            ensureOpenSubtitles()
            save()
            lastError = nil
            return .success("")
        }
        switch AIOStreamsManifestURL.parse(trimmed) {
        case .failure(let error):
            lastError = error.localizedDescription
            return .failure(error)
        case .success(let parsed):
            let result = await install(parsed.normalized)
            switch result {
            case .failure(let error):
                return .failure(error)
            case .success(let installed):
                let subs = addons.filter { DefaultAddons.isOpenSubtitles($0) && $0.manifestURL != installed.manifestURL }
                addons = [installed] + subs
                ensureOpenSubtitles()
                save()
                await refreshPlaceholders(force: false)
                lastError = nil
                return .success(parsed.normalized)
            }
        }
    }

    private func ensureOpenSubtitles() {
        guard !addons.contains(where: DefaultAddons.isOpenSubtitles) else { return }
        addons.append(InstalledAddon(manifestURL: DefaultAddons.openSubtitles,
                                      manifest: .placeholder(name: "OpenSubtitles v3")))
    }

    var streamAddons: [InstalledAddon] { enabled.filter { $0.manifest.provides("stream") } }
    var subtitleAddons: [InstalledAddon] { enabled.filter { $0.manifest.provides("subtitles") } }

    /// Metadata add-ons first (Cinemeta at the front), for search and meta lookups.
    var searchCatalogs: [(InstalledAddon, ManifestCatalog)] {
        var out: [(InstalledAddon, ManifestCatalog)] = []
        let ordered = enabled.sorted { a, b in
            let ra = a.isCinemeta ? 0 : (a.isMetadataAddon ? 1 : 2)
            let rb = b.isCinemeta ? 0 : (b.isMetadataAddon ? 1 : 2)
            return ra < rb
        }
        for addon in ordered {
            for cat in addon.manifest.catalogs where cat.supportsSearch && MetaItem.isOnDemandType(cat.type) {
                let otherRequired = cat.extra.filter { $0.isRequired && $0.name != "search" }
                if otherRequired.isEmpty { out.append((addon, cat)) }
            }
        }
        return out
    }

    func addon(id: String) -> InstalledAddon? { addons.first { $0.manifest.id == id || $0.manifestURL == id } }

    // MARK: Install / remove / order

    @discardableResult
    func install(_ rawURL: String) async -> Result<InstalledAddon, Error> {
        let url = InstalledAddon.normalizeManifestURL(rawURL)
        installing = true
        defer { installing = false }
        do {
            let manifest = try await AddonClient.fetchManifest(url)
            guard !manifest.isPlaceholder else { throw HTTPError.other("That URL didn't return an add-on manifest.") }
            let addon = InstalledAddon(manifestURL: url, manifest: manifest, enabled: true)
            if let i = addons.firstIndex(where: { $0.manifestURL == url || ($0.manifest.id == manifest.id && !manifest.id.isEmpty) }) {
                addons[i] = addon
            } else {
                addons.append(addon)
            }
            save()
            lastError = nil
            return .success(addon)
        } catch {
            lastError = error.localizedDescription
            return .failure(error)
        }
    }

    func remove(_ addon: InstalledAddon) {
        addons.removeAll { $0.manifestURL == addon.manifestURL }
        save()
    }

    func setEnabled(_ addon: InstalledAddon, _ on: Bool) {
        guard let i = addons.firstIndex(where: { $0.manifestURL == addon.manifestURL }) else { return }
        addons[i].enabled = on
        save()
    }

    func move(_ addon: InstalledAddon, by delta: Int) {
        guard let i = addons.firstIndex(where: { $0.manifestURL == addon.manifestURL }) else { return }
        let j = max(0, min(addons.count - 1, i + delta))
        guard i != j else { return }
        let item = addons.remove(at: i)
        addons.insert(item, at: j)
        save()
    }

    // MARK: Manifest refresh

    /// Persist only a digest and time, never another copy of the configured URL.
    private struct ManifestAttempt: Codable {
        let digest: Data
        let date: Date
    }

    func refreshStreamManifestIfDue() async {
        guard let url = streamManifestURL, let original = addons.first(where: { $0.manifestURL == url })?.manifest,
              !original.isPlaceholder else { return }
        let profile = storageProfile
        let key = Persistence.key("addons.manifestAttempt.v1", profile: profile)
        let digest = Data(SHA256.hash(data: Data(url.utf8)))
        let last = Persistence.load(ManifestAttempt.self, key: key)
        let now = Date()
        guard ManifestRefresh.isDue(lastAttempt: last?.digest == digest ? last?.date : nil, now: now) else { return }
        // Reserve the interval before suspension so overlapping foreground events coalesce.
        Persistence.save(ManifestAttempt(digest: digest, date: now), key: key, compressed: false)

        guard let updated = try? await AddonClient.fetchManifest(url), !Task.isCancelled,
              storageProfile == profile, streamManifestURL == url,
              let index = addons.firstIndex(where: { $0.manifestURL == url }),
              addons[index].manifest == original,
              ManifestRefresh.shouldReplace(original, with: updated, id: \.id, isPlaceholder: \.isPlaceholder)
        else { return }
        addons[index].manifest = updated
        save(markDirty: false)
    }

    // MARK: Placeholders

    /// Re-resolves placeholder manifests (captive portal / WAF answered at
    /// install time). **Never overwrites a good manifest with a placeholder.**
    func refreshPlaceholders(force: Bool = false) async {
        guard force || Date().timeIntervalSince(lastRefresh) > 60 else { return }
        lastRefresh = Date()
        let profile = storageProfile
        let targets = addons.filter { force || $0.manifest.isPlaceholder }
        guard !targets.isEmpty else { return }
        let results = await boundedConcurrentMap(targets, limit: 4) { addon -> (String, AddonManifest?) in
            let m = try? await AddonClient.fetchManifest(addon.manifestURL)
            return (addon.manifestURL, m)
        }
        guard profile == storageProfile, !Task.isCancelled else { return }
        var changed = false
        for (url, manifest) in results {
            guard let manifest, !manifest.isPlaceholder, let i = addons.firstIndex(where: { $0.manifestURL == url }),
                  force || addons[i].manifest.isPlaceholder else { continue }
            if addons[i].manifest != manifest {
                addons[i].manifest = manifest
                changed = true
            }
        }
        if changed { save(markDirty: false) }
    }

    // MARK: Sync

    /// Applies a remote list of manifest URLs (order matters), keeping any
    /// manifests we already have and fetching the rest.
    func applyRemote(urls: [(url: String, enabled: Bool)]) async {
        var result: [InstalledAddon] = []
        for entry in urls {
            let normalized = InstalledAddon.normalizeManifestURL(entry.url)
            if let existing = addons.first(where: { $0.manifestURL == normalized }) {
                var a = existing
                a.enabled = entry.enabled
                result.append(a)
            } else {
                result.append(InstalledAddon(manifestURL: normalized, manifest: .placeholder(), enabled: entry.enabled))
            }
        }
        guard !result.isEmpty else { return }
        // The same list in the same order (most passes): keep it. Reassigning
        // redrew Home, Sources and Discover, re-encoded ~270 KB of manifests
        // and posted orivioAddonsChanged on every sync (SY1b).
        let changed = RemoteApply.addonListChanged(
            current: addons.map { RemoteApply.AddonEntry(url: $0.manifestURL, enabled: $0.enabled) },
            incoming: result.map { RemoteApply.AddonEntry(url: $0.manifestURL, enabled: $0.enabled) })
        if changed {
            addons = result
            save(markDirty: false)
        }
        await refreshPlaceholders(force: false)
    }

    /// Export: every manifest URL, one per line.
    var exportText: String { addons.map(\.manifestURL).joined(separator: "\n") }

    func importURLs(_ text: String) async -> Int {
        let urls = text.split(whereSeparator: { $0.isNewline || $0 == " " || $0 == "," })
            .map(String.init).filter { $0.contains("manifest.json") || $0.hasPrefix("stremio://") }
        var n = 0
        for u in urls where !addons.contains(where: { $0.manifestURL == InstalledAddon.normalizeManifestURL(u) }) {
            if case .success = await install(u) { n += 1 }
        }
        return n
    }

    // MARK: Health

    struct Health: Identifiable {
        let id: String
        let name: String
        let millis: Int?
        let error: String?
        var label: String {
            if let error { return "Not responding — \(error)" }
            guard let millis else { return "—" }
            return millis > 3000 ? "\(millis) ms · slow" : "\(millis) ms"
        }
    }

    func measureHealth() async -> [Health] {
        await boundedConcurrentMap(addons, limit: 6) { addon in
            let start = Date()
            do {
                let m = try await AddonClient.fetchManifest(addon.manifestURL, timeout: 10)
                if m.isPlaceholder { return Health(id: addon.id, name: addon.displayName, millis: nil, error: "not a manifest") }
                return Health(id: addon.id, name: addon.displayName, millis: Int(Date().timeIntervalSince(start) * 1000), error: nil)
            } catch {
                return Health(id: addon.id, name: addon.displayName, millis: nil, error: error.localizedDescription)
            }
        }
    }
}
