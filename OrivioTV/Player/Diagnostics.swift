import Foundation
import Network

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

/// Playback and cache events. DEBUG builds write them to the launch log.
enum PlayerProbe {
    static func event(_ category: String, _ message: @autoclosure () -> String) {
        #if DEBUG
        DebugLog.write("[\(category)] \(message())")
        #endif
    }

    static func note(_ key: String, _ value: @autoclosure () -> String) {
        #if DEBUG
        DebugLog.write("[note] \(key)=\(value())")
        #endif
    }

    static func count(_ key: String) {
        #if DEBUG
        DebugLog.write("[count] \(key)")
        #endif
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

    static func sweep(olderThan cutoff: Date? = nil) {
        sweepHybridCache(olderThan: cutoff)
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

/// Settings → About → Advanced. Off in a Release build until the switch is on.
enum ProbeGate {
    static let defaultsKey = "orivio.diag.capture.v1"
    private static let lock = NSLock()
    private static var enabled = false

    static var isEnabled: Bool {
        lock.lock(); defer { lock.unlock() }
        return enabled
    }

    static func configureFromDefaults() {
        let stored = UserDefaults.standard.object(forKey: defaultsKey) as? Bool
        #if DEBUG
        set(stored ?? true)
        #else
        set(stored ?? false)
        #endif
    }

    static func set(_ on: Bool) {
        lock.lock(); enabled = on; lock.unlock()
    }
}

/// Plain-text status on port 8123 while capture is on. `scripts/probe.sh` reads it.
@MainActor
final class ColorProbeServer {
    static let shared = ColorProbeServer()
    private var listener: NWListener?
    private static let port: UInt16 = 8123

    func start() {
        guard ProbeGate.isEnabled, listener == nil, let port = NWEndpoint.Port(rawValue: Self.port) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: params, on: port) else { return }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { _, _, _, _ in
                Task { @MainActor in
                    let text = "Glass\n" + MediaCacheServer.shared.statusLine + "\n"
                    let body = Data(text.utf8)
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }
}
