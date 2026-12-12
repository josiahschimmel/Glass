import UIKit

/// One scrub still. Generation moved off KSPlayer's FFmpeg modules with the
/// engine swap; cached sets still load, and a film with no cache shows none.
struct ScrubThumbnail {
    let image: UIImage
    let time: Double
}

/// The player's preview set. The view model still calls start / refine / stop;
/// this build only replays a set already written under OrivioCache/scrub.
@MainActor
final class ScrubPreviews: ObservableObject {
    @Published private(set) var frames: [ScrubThumbnail] = []
    private var url: URL?
    private var duration: Double = 0
    var playbackHealthy: @Sendable () -> Bool = { true }
    var cacheLane: ((Double) -> URL?)?

    static func eligible(url: URL, isLive: Bool) -> Bool {
        guard !isLive, !PerformanceProfile.isLowPower else { return false }
        let s = url.absoluteString.lowercased()
        if s.contains(".m3u8") || s.contains("/manifest") { return false }
        return url.isFileURL || url.scheme?.hasPrefix("http") == true
    }

    func start(url: URL, headers: [String: String], duration: Double) {
        stop()
        guard duration > 0 else { return }
        self.url = url
        self.duration = duration
        _ = headers
        if let cached = ScrubPreviewCache.load(url: url) { frames = cached }
    }

    func refine(around t: Double) { _ = t }

    func endScrub() {}

    func stop() {
        frames = []
    }

    func frame(at t: Double) -> UIImage? {
        guard !frames.isEmpty else { return nil }
        var lo = 0, hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if frames[mid].time <= t { lo = mid } else { hi = mid - 1 }
        }
        let before = frames[lo]
        let after = lo + 1 < frames.count ? frames[lo + 1] : nil
        let best = after.map { abs($0.time - t) < abs(before.time - t) ? $0 : before } ?? before
        let tolerance = max(12, duration / Double(max(frames.count, 1)) * 1.5)
        return abs(best.time - t) <= tolerance ? best.image : nil
    }
}

/// Finished coarse sets, `Library/Caches/OrivioCache/scrub/<fnv>.json` (newest 40).
enum ScrubPreviewCache {
    private struct Entry: Codable { let t: Double; let jpeg: Data }

    private static var dir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("OrivioCache/scrub", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func key(_ url: URL) -> String {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.query = nil
        var h: UInt64 = 0xcbf29ce484222325
        for b in (c?.string ?? url.absoluteString).utf8 {
            h ^= UInt64(b)
            h = h &* 0x100000001b3
        }
        return String(h, radix: 16)
    }

    static func load(url: URL) -> [ScrubThumbnail]? {
        let f = dir.appendingPathComponent(key(url) + ".json")
        guard let data = try? Data(contentsOf: f), let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
        return entries.compactMap { e in UIImage(data: e.jpeg).map { ScrubThumbnail(image: $0, time: e.t) } }
    }
}
