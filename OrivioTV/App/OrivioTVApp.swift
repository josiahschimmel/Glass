import SwiftUI
import GlassCore

@main
struct OrivioTVApp: App {
    private let stores: AppStores
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        // Start the trail here rather than on first frame: the launch marks
        // below are written before RootView exists and a later reset erased them.
        DebugLog.reset()
        let t0 = DebugLog.launchMark("init")
        #endif
        // 1. Repair defaults before migrations, then one-time migrations.
        Persistence.reclaimOversizedBlobs()
        #if DEBUG
        DebugLog.launchMark("reclaim", since: t0)
        #endif
        Migrations.run()
        #if DEBUG
        DebugLog.launchMark("migrations", since: t0)
        #endif
        // 2. Sweep orphaned player scratch files.
        PlayerScratch.sweep()
        #if DEBUG
        DebugLog.launchMark("scratch", since: t0)
        #endif
        // Diagnostics stay off in every build until the viewer opts in.
        ProbeGate.configureFromDefaults()
        stores = AppStores.shared
        ProbeGate.updateManifests(stores.addons.addons.map(\.manifestURL))
        // Source ranking follows the audio route and the display (Settings → Audio system).
        AudioSetup.shared.start()
        #if DEBUG
        DebugLog.launchMark("stores", since: t0)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .withAppStores(stores)
                .preferredColorScheme(.dark)
                .onReceive(NotificationCenter.default.publisher(for: .orivioAddonsChanged)) { _ in
                    ProbeGate.updateManifests(stores.addons.addons.map(\.manifestURL))
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active {
                        ProbeGate.setActive(true)
                        AudioSetup.shared.refreshDisplay()
                        AudioSetup.shared.readRoute()
                        RearSpeakerTest.shared.startIfOn()
                    }
                    if phase == .background { ProbeGate.setActive(false) }
                }
        }
    }
}

enum Migrations {
    static func run() {
        removeRetiredProviderData()
        renameFromNuvio()
    }

    private static func removeRetiredProviderData() {
        let done = Persistence.key("migration.removeChannelProvider.v1")
        guard !Persistence.bool(forKey: done) else { return }

        // Favorites and reminders used channel IDs containing the entire stream URL.
        // Include every profile, even those no longer in the profile list.
        func retired(_ key: String) -> Bool {
            key.hasPrefix("orivio.livetv.") || key.hasPrefix("nuvio.livetv.")
        }
        var complete = true
        var keys = Set(Persistence.defaults.dictionaryRepresentation().keys.filter(retired))
        do {
            keys.formUnion(try Persistence.overflowKeys().filter(retired))
        } catch { complete = false }

        // Oversized blobs can be the only remaining copy, including on a retry.
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: Persistence.dataURL.path)
            for name in names {
                if let key = name.removingPercentEncoding, retired(key) { keys.insert(key) }
            }
        } catch { complete = false }
        for key in keys {
            do { try Persistence.removePreference(forKey: key) }
            catch { complete = false }
        }

        // Channel URLs and the provider fingerprint also contained credentials.
        let files = keys.map { Persistence.blobURL(for: $0) } + [
            Persistence.fileURL("epg-guide.json"),
            Persistence.fileURL("livetv-channels.json"),
            Persistence.fileURL("livetv-channels-fingerprint.txt")
        ]
        for url in files {
            do { try FileManager.default.removeItem(at: url) }
            catch CocoaError.fileNoSuchFile { continue }
            catch { complete = false } // Retry on the next launch.
        }
        if complete { Persistence.set(true, forKey: done) }
    }

    private static func renameFromNuvio() {
        let d = Persistence.defaults
        let doneKey = Persistence.key("migration.renameFromNuvio.v1")
        guard !Persistence.bool(forKey: doneKey) else { return }
        for (k, v) in d.dictionaryRepresentation() where k.hasPrefix("nuvio.") {
            let newKey = "orivio." + k.dropFirst("nuvio.".count)
            if !Persistence.hasValue(key: newKey) { Persistence.set(v, forKey: newKey) }
            Persistence.set(nil, forKey: k)
        }
        Persistence.set(true, forKey: doneKey)
    }
}

enum PlayerScratch {
    static var directory: URL {
        Persistence.cachesURL.appendingPathComponent("player-scratch", isDirectory: true)
    }

    /// Deletes every orphaned player scratch artifact, off the main thread.
    ///
    /// This used to run inline in `OrivioTVApp.init`, and it is not just a
    /// directory removal: a spent `hybrid-cache` holds a multi-gigabyte file,
    /// and a killed session leaves thousands of remux dirs and network spool
    /// files behind. Tens of thousands of unlinks on an A8 is seconds of
    /// blocked launch in front of the first frame. It is our own scratch space
    /// and a cold launch cannot own a session yet, so the work goes to a utility
    /// queue — with a timestamp cutoff, so files a session creates while the
    /// sweep is still running are left alone.
    static func sweep() {
        // Anything created after this instant belongs to a session that started
        // while the sweep was still walking the tree; the sweep must not unlink
        // it (it used to delete the whole directory, which a fast Play could
        // hit head-on).
        let launchedAt = Date()
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            try? fm.removeItem(at: directory)
            // Remux dirs, CFNetwork spools, AetherEngine session folders and the
            // hybrid cache file itself.
            PlayerTempSweep.sweep(olderThan: launchedAt)
            // Scrub previews: nothing has written this folder since 0.19's engine previews went off.
            for name in StoragePolicy.deadOrivioCacheEntries {
                try? fm.removeItem(at: Persistence.cachesURL.appendingPathComponent("OrivioCache/\(name)", isDirectory: true))
            }
            if ProbeGate.isEnabled { PlayerProbe.event("storage", "launch \(CacheCleaner.measure().diagnosticLine)") }
            let tmp = fm.temporaryDirectory
            if let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
                for u in items where u.lastPathComponent.hasPrefix("orivio-") { try? fm.removeItem(at: u) }
            }
        }
    }
}
