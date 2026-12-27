import Foundation
import Network
import UIKit
import GlassCore
import GlassPlayback

/// Lock-guarded property wrapper for flags the cache server and the PiP bridge
/// share across queues.
@propertyWrapper
final class Atomic<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(wrappedValue: Value) { value = wrappedValue }
    var wrappedValue: Value {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); defer { lock.unlock() }; value = newValue }
    }
    var projectedValue: Atomic<Value> { self }
    func mutate(_ body: (inout Value) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&value)
    }
}

/// Message interpolation, storage and network access are all opt-in.
enum PlayerProbe {
    static func event(_ category: String, _ message: @autoclosure () -> String) {
        ProbeGate.capture?.record("[\(category)] \(message())", urgent: category == "decision")
    }

    static func note(_ key: String, _ value: @autoclosure () -> String) {
        event("note", "\(key)=\(value())")
    }

    static func count(_ key: String) { event("count", key) }
}

/// An immutable clock follows a single Play intent through navigation and engine startup.
struct PlaybackTrace: Hashable, Sendable {
    private let id: String
    private let start: UInt64

    init?(_ action: String) {
        guard ProbeGate.isEnabled else { return nil }
        id = String(UUID().uuidString.prefix(8))
        start = DispatchTime.now().uptimeNanoseconds
        mark(action)
    }

    func mark(_ event: String) {
        let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        PlayerProbe.event("startup \(id)", "+\(ms)ms \(event)")
    }
}

extension PlayerViewModel {
    nonisolated static func colorTrail(_ line: String) {
        PlayerProbe.event("colour", line)
    }
}

/// Deletes remux directories, network spools, and an orphaned hybrid-cache file
/// left behind when a session is killed.
enum PlayerTempSweep {
    private static let remuxPrefix = "dv-remux-"
    private static let spoolPrefix = "CFNetworkDownload_"

    private static func isOlder(_ url: URL, than cutoff: Date?) -> Bool {
        guard let cutoff else { return true }
        let created = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return (created ?? .distantPast) < cutoff
    }

    private static func sweepHybridCache(olderThan cutoff: Date?) {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let dir = caches.appendingPathComponent("hybrid-cache", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        for entry in entries where isOlder(entry, than: cutoff) {
            try? fm.removeItem(at: entry)
        }
    }

    /// AetherEngine's session folders in tmp. The engine removes its own when a
    /// session ends; after a kill they waited for its next load (1 h old, 16 at a
    /// time). Only children created before `cutoff` go, so a session that starts
    /// during the sweep keeps its folder.
    static func sweepEngineTemp(olderThan cutoff: Date) {
        let fm = FileManager.default
        for name in StoragePolicy.engineTempFolders {
            let dir = fm.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
            for entry in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
                let created = (try? entry.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                if created < cutoff { try? fm.removeItem(at: entry) }
            }
        }
    }

    /// Finished hybrid-cache files only (`expired-*`), never `current.bin`.
    static func sweepHybridLeftovers() {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let dir = caches.appendingPathComponent("hybrid-cache", isDirectory: true)
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where StoragePolicy.clearableHybridCacheFile(name) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Launch only: no session can own anything yet, so the whole hybrid cache goes too.
    static func sweep(olderThan cutoff: Date? = nil) {
        sweepHybridCache(olderThan: cutoff)
        sweepEngineTemp(olderThan: cutoff ?? Date())
        sweepSpools(olderThan: cutoff)
    }

    /// DV remux folders and CFNetwork download spools in tmp.
    static func sweepSpools(olderThan cutoff: Date?) {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let entries = try? fm.contentsOfDirectory(
            at: tmp, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        for entry in entries where isOlder(entry, than: cutoff) {
            let name = entry.lastPathComponent
            if name.hasPrefix(remuxPrefix) || name.hasPrefix(spoolPrefix) {
                try? fm.removeItem(at: entry)
            }
        }
    }
}

/// Which build wrote a log. `scripts/make-ipa.sh` stamps the commit into
/// Info.plist; a build made any other way says so.
enum AppBuild {
    static let line: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let commit = info?["GlassCommit"] as? String ?? ""
        return "Glass \(version) (\(build)) commit \(commit.isEmpty ? "unknown" : commit)"
    }()
}

/// The UI owns the gate. Cache, PiP and engine callbacks can arrive on arbitrary queues.
enum ProbeGate {
    static let defaultsKey = "orivio.diag.capture.v1"
    @Atomic fileprivate static var capture: ColorProbeServer? = nil
    static var isEnabled: Bool { capture != nil }

    @MainActor private static var active = false
    @MainActor private static var manifestSecrets: [String] = []

    /// Every installed add-on's manifest URL, and its parts, is redacted from
    /// engine lines: third-party manifests carry debrid keys in the path.
    @MainActor static func updateManifests(_ urls: [String]) {
        let wanted = Array(Set(urls.flatMap { LogSecrets.fragments(of: $0) })).sorted()
        guard wanted != manifestSecrets else { return }
        manifestSecrets.forEach { EngineLog.unregisterSecret($0) }
        manifestSecrets = wanted.filter { EngineLog.registerSecret($0) }
    }

    @MainActor static func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        capture?.setActive(value)
    }

    @MainActor static func configureFromDefaults() {
        set(UserDefaults.standard.bool(forKey: defaultsKey), fresh: false)
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            capture?.finish()
        }
    }

    /// `fresh` is the Settings toggle: switching capture on starts an empty log.
    /// At launch the stored 24 h stays and gains an "app launch" marker.
    @MainActor static func set(_ on: Bool, fresh: Bool = true) {
        guard on != isEnabled else { return }
        if on {
            let server = ColorProbeServer()
            server.start(active: active, fresh: fresh)
            capture = server
            EngineLog.handler = { @Sendable [weak server] line in server?.record(line, engine: true) }
        } else {
            EngineLog.handler = nil
            let server = capture
            capture = nil
            server?.stop()
        }
    }
}

/// A single serial queue owns the ring, archive, listener and clients, even across
/// rapid off/on changes. The engine never waits for a disk write or a free slot.
private final class ColorProbeServer: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "glass.diagnostics", qos: .utility)
    private let slots = DispatchSemaphore(value: 256)
    @Atomic private var dropped = 0
    private var archive = PlaybackLogArchive(
        directory: Persistence.cachesURL.appendingPathComponent("glass-diagnostics", isDirectory: true))
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: NWConnection] = [:]
    private var streaming: Set<ObjectIdentifier> = []
    private var lastFlush: DispatchTime?
    private var flushScheduled: (deadline: DispatchTime, work: DispatchWorkItem)?
    private var stopped = false

    func record(_ line: String, urgent: Bool = false, engine: Bool = false) {
        guard slots.wait(timeout: .now()) == .success else {
            $dropped.mutate { $0 += 1 }
            return
        }
        let time = Date()
        let bounded = line.utf8.prefix(16_385).count > 16_384 ? "[oversize line omitted]" : line
        Self.queue.async { [self] in
            defer { slots.signal() }
            guard !stopped else { return }
            var missed = 0
            $dropped.mutate { missed = $0; $0 = 0 }
            if missed > 0 { archive.append("[capture] dropped \(missed) lines", at: time) }
            let safe = engine ? "[engine] " + bounded : EngineLog.redacted(bounded)
            // The archive runs PlaybackLog.redact before the ring or the disk sees the line.
            archive.append(safe, at: time)
            let lower = safe.lowercased()
            if urgent || lower.contains("error") || lower.contains("failed") || lower.contains("failure") {
                let deadline = lastFlush.map { $0 + .milliseconds(250) } ?? .now()
                if deadline <= .now() { flush() }
                else { scheduleFlush(at: deadline) }
            } else if flushScheduled == nil {
                scheduleFlush(at: .now() + 1)
            }
        }
    }

    private func scheduleFlush(at deadline: DispatchTime) {
        // An urgent line can bring a normal batch forward without leaving a second write pending.
        if let pending = flushScheduled {
            guard deadline < pending.deadline else { return }
            pending.work.cancel()
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped else { return }
            self.flush()
        }
        flushScheduled = (deadline, work)
        Self.queue.asyncAfter(deadline: deadline, execute: work)
    }

    private func flush() {
        try? archive.flush()
        didFlush()
    }

    private func didFlush() {
        lastFlush = .now()
        flushScheduled?.work.cancel()
        flushScheduled = nil
    }

    func start(active: Bool, fresh: Bool) {
        Self.queue.async { [self] in
            // The single-file log from before 0.19 lived directly in Caches.
            for name in ["glass-playback.log", "glass-playback.previous.log", "glass-playback.active"] {
                try? FileManager.default.removeItem(at: Persistence.cachesURL.appendingPathComponent(name))
            }
            do {
                try archive.begin(active: active, fresh: fresh)
                didFlush()
            } catch { archive.append("[capture] Cache archive unavailable") }
            archive.append("[app] \(AppBuild.line)")
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            guard let listener = try? NWListener(using: params, on: 8123) else { return }
            self.listener = listener
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, !self.stopped, self.clients.count < 6 else { connection.cancel(); return }
                self.serve(connection)
            }
            listener.start(queue: Self.queue)
        }
    }

    private func serve(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        clients[id] = connection
        connection.start(queue: Self.queue)
        Self.queue.asyncAfter(deadline: .now() + 10) { [weak self, weak connection] in
            guard let self, let connection, self.clients[id] === connection, !self.streaming.contains(id) else { return }
            self.close(id)
        }
        connection.receive(minimumIncompleteLength: 4, maximumLength: 2048) { [weak self] data, _, _, _ in
            guard let self, let connection = self.clients[id] else { return }
            guard ProbeGate.capture === self, let data, data.starts(with: "GET ".utf8) else {
                self.close(id)
                return
            }
            let target = String(decoding: data.dropFirst(4).prefix { $0 != 0x20 && $0 != 0x0D && $0 != 0x0A }, as: UTF8.self)
            let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let status = PlaybackLog.redact(EngineLog.redacted(MediaCacheServer.shared.statusLine))
            switch path {
            case "/recent":
                // The in-memory ring only, as before 0.19.
                let body = Data("\(AppBuild.line)\n\(status)\n\(self.archive.log.text)\n".utf8)
                self.respond(id, connection, status: "200 OK", body: body)
            case "/":
                self.streamArchive(id, connection, status: status)
            default:
                self.respond(id, connection, status: "404 Not Found", body: Data("Not found. Try / or /recent\n".utf8))
            }
        }
    }

    private func respond(_ id: ObjectIdentifier, _ connection: NWConnection, status: String, body: Data) {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { [weak self] _ in
            self?.close(id)
        })
    }

    /// The last 24 h, oldest first, read from disk 64 KB at a time with one chunk
    /// in flight; the end of the body is the connection close.
    private func streamArchive(_ id: ObjectIdentifier, _ connection: NWConnection, status: String) {
        streaming.insert(id)
        let reader = archive.reader()
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        let intro = "\(AppBuild.line)\n\(status)\n[capture] last 24 h, oldest first. /recent shows the in-memory ring.\n"
        // A stalled reader can't hold a client slot forever.
        Self.queue.asyncAfter(deadline: .now() + 300) { [weak self, weak connection] in
            guard let self, let connection, self.clients[id] === connection else { return }
            self.close(id)
        }
        func send(_ chunk: Data) {
            connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
                guard let self, self.clients[id] === connection, error == nil else { self?.close(id); return }
                if let next = reader.next() { send(next) } else { self.close(id) }
            })
        }
        send(Data(head.utf8) + Data(intro.utf8))
    }

    private func close(_ id: ObjectIdentifier) {
        streaming.remove(id)
        clients.removeValue(forKey: id)?.cancel()
    }

    func setActive(_ active: Bool) {
        if active {
            Self.queue.async { [self] in
                if !stopped { try? archive.setActive(true) }
            }
        } else {
            // Flush and clear the marker before tvOS can suspend the process.
            Self.queue.sync {
                guard !stopped else { return }
                try? archive.setActive(false)
                didFlush()
            }
        }
    }

    func finish() { Self.queue.sync { shutdown(discard: false) } }

    func stop() { Self.queue.async { [self] in shutdown(discard: true) } }

    private func shutdown(discard: Bool) {
        stopped = true
        listener?.cancel()
        listener = nil
        clients.values.forEach { $0.cancel() }
        clients.removeAll()
        streaming.removeAll()
        archive.end(discard: discard)
        if !discard { didFlush() }
    }
}

/// Whether the device has a usable network path. While it doesn't, the stall
/// and no-bytes watchdogs wait instead of failing over: with the network
/// down every link fails, and failing over just burns through them.
final class NetworkPathWatch: @unchecked Sendable {
    static let shared = NetworkPathWatch()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var satisfied = true

    var isSatisfied: Bool {
        lock.lock()
        defer { lock.unlock() }
        return satisfied
    }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let ok = path.status == .satisfied
            self.lock.lock()
            let changed = self.satisfied != ok
            self.satisfied = ok
            self.lock.unlock()
            if changed { PlayerProbe.event("network", ok ? "path satisfied" : "path unsatisfied") }
        }
        monitor.start(queue: DispatchQueue(label: "glass.network-path", qos: .utility))
    }
}
