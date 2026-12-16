import SwiftUI
import UIKit
import ImageIO

/// Fetch → downsample (ImageIO thumbnail at the tier's max pixel size) →
/// memory cache (cost-limited by tier, purged on memory warning). The disk
/// layer is the shared `URLCache`.
final class ImagePipeline: @unchecked Sendable {
    static let shared = ImagePipeline()

    private let cache = NSCache<NSString, UIImage>()
    /// A fetch and who is waiting on it (perf item 2). When the last on-screen
    /// waiter goes away (its card scrolled off) the fetch is cancelled, so off-
    /// screen art stops competing with what is visible. A prefetch has no
    /// waiter and is never cancelled this way.
    private struct Flight {
        let id: UInt64
        let task: Task<UIImage?, Never>
        var waiters: Int
        let prefetch: Bool
    }
    private var inFlight: [String: Flight] = [:]
    private var nextFlightID: UInt64 = 0
    private struct Request {
        let target: URL
        let maxPixel: CGFloat
        let key: String
    }
    private var pending: [Request] = []
    private let lock = NSLock()

    init() {
        cache.totalCostLimit = PerformanceProfile.imageCacheBytes
        cache.countLimit = PerformanceProfile.imageCacheItems
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            self?.purge()
        }
    }

    private func key(_ url: URL, _ maxPixel: CGFloat) -> String { "\(Int(maxPixel))|\(url.absoluteString)" }

    /// Stremio catalog add-ons often hand over `/original/` TMDB art. Fetching
    /// a 3–8 MB original and then downsampling it to 420 px wastes most of the
    /// load time; ask TMDB for the smallest size that still covers `maxPixel`.
    private func downloadURL(_ url: URL, maxPixel: CGFloat) -> URL {
        let marker = "/t/p/original/"
        guard url.host == "image.tmdb.org", url.path.contains(marker) else { return url }
        let size: String
        switch maxPixel {
        case ..<420: size = "w342"
        case ..<620: size = "w500"
        case ..<1000: size = "w780"
        case ..<1600: size = "w1280"
        default:
            guard PerformanceProfile.isConstrained else { return url }
            size = "w1280"
        }
        let rewritten = url.absoluteString.replacingOccurrences(of: marker, with: "/t/p/\(size)/")
        return URL(string: rewritten) ?? url
    }

    func cached(_ url: URL, maxPixel: CGFloat) -> UIImage? {
        cache.object(forKey: key(downloadURL(url, maxPixel: maxPixel), maxPixel) as NSString)
    }

    /// Whatever size of this image is already in memory (largest first).
    func anyCached(_ url: URL) -> UIImage? {
        for size in [ImageSize.backdrop, ImageSize.landscape, ImageSize.poster, 600, 400, 200] {
            if let img = cached(url, maxPixel: size) { return img }
        }
        return nil
    }

    private func request(_ url: URL, maxPixel: CGFloat) -> Request {
        let target = downloadURL(url, maxPixel: maxPixel)
        return Request(target: target, maxPixel: maxPixel, key: key(target, maxPixel))
    }

    func image(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        let item = request(url, maxPixel: maxPixel)
        // Visible work bypasses the queue. Awaiting an existing task also lets
        // Swift escalate its priority without starting another download.
        if Task.isCancelled { return cached(url, maxPixel: maxPixel) }
        let joined: (hit: UIImage?, flight: Flight?) = lock.withLock {
            if let cached = cache.object(forKey: item.key as NSString) { return (cached, nil) }
            if var existing = inFlight[item.key] {
                existing.waiters += 1
                inFlight[item.key] = existing
                return (nil, existing)
            }
            pending.removeAll { $0.key == item.key }
            return (nil, startLocked(item, priority: .userInitiated, waiters: 1))
        }
        guard let flight = joined.flight else { return joined.hit }
        return await withTaskCancellationHandler {
            await flight.task.value
        } onCancel: { [weak self] in
            self?.leave(item.key, flight: flight.id)
        }
    }

    /// A waiter stopped waiting. The last one out cancels a fetch it started;
    /// anyone joining later starts a fresh one (the entry is gone at once).
    private func leave(_ key: String, flight id: UInt64) {
        lock.withLock {
            guard var f = inFlight[key], f.id == id else { return }
            f.waiters -= 1
            if f.waiters > 0 || f.prefetch {
                inFlight[key] = f
                return
            }
            inFlight[key] = nil
            f.task.cancel()
            startPrefetchIfIdleLocked()
        }
    }

    private func startLocked(_ item: Request, priority: TaskPriority, waiters: Int) -> Flight {
        nextFlightID &+= 1
        let id = nextFlightID
        let task = Task<UIImage?, Never>.detached(priority: priority) { [weak self] in
            defer { self?.finished(item.key, flight: id) }
            guard let data = try? await HTTP.data(item.target, timeout: 20),
                  let img = Self.downsample(data, maxPixel: item.maxPixel, trimBars: item.maxPixel >= 1900) else { return nil }
            let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
            self?.cache.setObject(img, forKey: item.key as NSString, cost: cost)
            return img
        }
        let flight = Flight(id: id, task: task, waiters: waiters, prefetch: waiters == 0)
        inFlight[item.key] = flight
        return flight
    }

    private func finished(_ key: String, flight id: UInt64) {
        lock.withLock {
            // A cancelled fetch must not clear a newer one for the same key.
            if inFlight[key]?.id == id { inFlight[key] = nil }
            startPrefetchIfIdleLocked()
        }
    }

    /// Only one speculative transfer can compete with newly visible images.
    private func startPrefetchIfIdleLocked() {
        guard inFlight.isEmpty else { return }
        while !pending.isEmpty {
            let next = pending.removeFirst()
            if cache.object(forKey: next.key as NSString) != nil { continue }
            _ = startLocked(next, priority: .utility, waiters: 0)
            break
        }
    }

    static func downsample(_ data: Data, maxPixel: CGFloat, trimBars: Bool = false) -> UIImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, opts) else { return nil }
        let thumbOpts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts) else { return nil }
        return UIImage(cgImage: trimBars ? trimLetterbox(cg) : cg)
    }

    /// Wide art (backdrops, landscape cards) sometimes comes with cinema
    /// letterbox bars baked in — full screen they read as a black band across
    /// the top. Crops matching dark (or transparent) bars off the top AND bottom;
    /// both must be there, so a dark sky alone is never cut.
    static func trimLetterbox(_ cg: CGImage) -> CGImage {
        let w = cg.width, h = cg.height
        let bpp = cg.bitsPerPixel / 8
        guard h >= 120, w >= 200, cg.bitsPerComponent == 8, bpp >= 3,
              let data = cg.dataProvider?.data, let base = CFDataGetBytePtr(data) else { return cg }
        let bpr = cg.bytesPerRow
        // Where alpha sits (if anywhere) in each pixel.
        let info = cg.alphaInfo
        let little = cg.bitmapInfo.contains(.byteOrder32Little)
        var alphaAt: Int? = nil
        switch info {
        case .premultipliedFirst, .first, .noneSkipFirst: alphaAt = little ? 3 : 0
        case .premultipliedLast, .last, .noneSkipLast: alphaAt = little ? 0 : 3
        default: alphaAt = bpp == 4 ? 3 : nil
        }
        func isBar(_ y: Int) -> Bool {
            let row = base + y * bpr
            var x = 0
            while x < w {
                let p = row + x * bpp
                for c in 0..<min(bpp, 4) where c != alphaAt {
                    if p[c] > 26 {
                        if let a = alphaAt, p[a] < 16 { break }   // transparent counts as bar
                        return false
                    }
                }
                x += 6
            }
            return true
        }
        let limit = h / 4
        var top = 0
        while top < limit, isBar(top) { top += 1 }
        var bottom = 0
        while bottom < limit, isBar(h - 1 - bottom) { bottom += 1 }
        let minBar = h / 30
        #if DEBUG
        if top >= minBar || bottom >= minBar {
            DebugLog.write("[letterbox] \(w)x\(h) top=\(top) bottom=\(bottom) alpha=\(info.rawValue) little=\(little) bpp=\(bpp)")
        }
        #endif
        guard top >= minBar, bottom >= minBar else { return cg }
        return cg.cropping(to: CGRect(x: 0, y: top, width: w, height: h - top - bottom)) ?? cg
    }

    func purge() {
        lock.withLock { pending.removeAll() }
        cache.removeAllObjects()
    }

    func prefetch(_ urls: [URL], maxPixel: CGFloat) {
        let requests = urls.prefix(12).map { request($0, maxPixel: maxPixel) }
        lock.withLock {
            // Recent screens take precedence. Bound the backlog across all callers.
            for item in requests.reversed() where inFlight[item.key] == nil {
                pending.removeAll { $0.key == item.key }
                if cache.object(forKey: item.key as NSString) == nil { pending.insert(item, at: 0) }
            }
            if pending.count > 12 { pending.removeSubrange(12...) }
            startPrefetchIfIdleLocked()
        }
    }
}

/// Pixel budgets for common uses. On constrained hardware these are still
/// 1.7–2× the on-screen size (tvOS draws the 1080p UI at 1×), but decode and
/// memory drop by roughly a third compared with the high-tier sizes.
enum ImageSize {
    static var poster: CGFloat { PerformanceProfile.isConstrained ? 420 : 520 }
    static var landscape: CGFloat { PerformanceProfile.isConstrained ? 760 : 900 }
    static var logo: CGFloat { PerformanceProfile.isConstrained ? 600 : 900 }
    static var backdrop: CGFloat { PerformanceProfile.backdropMaxPixels }
    static var avatar: CGFloat { PerformanceProfile.isConstrained ? 260 : 400 }
}

/// An image that fades in over a glass placeholder (0.25 s).
struct RemoteImage: View {
    let url: String?
    var maxPixel: CGFloat = ImageSize.poster
    var contentMode: ContentMode = .fill
    var placeholder: Bool = true
    var fallbackURL: String? = nil

    @State private var image: UIImage?
    @State private var loadedKey: String?
    /// Far-off rows hold their downloads until they come near (see `deferImageLoad`).
    @Environment(\.deferImageLoad) private var deferred
    @Environment(\.ghostedRow) private var ghosted

    private var resolved: URL? {
        guard let s = url ?? fallbackURL, !s.isEmpty else { return nil }
        return URL(string: s.hasPrefix("//") ? "https:" + s : s)
    }

    var body: some View {
        ZStack {
            if placeholder, image == nil, !ghosted {
                Rectangle().fill(Palette.glassSolid)
            }
            if let image, !ghosted {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity.animation(Motion.imageFade))
            }
        }
        .allowsHitTesting(false)
        .task(id: deferred ? "deferred" : resolved?.absoluteString) { await load() }
    }

    private func load() async {
        guard let u = resolved else { image = nil; return }
        // Deferred: show what's already in memory, fetch nothing yet.
        if deferred {
            if image == nil, let hit = ImagePipeline.shared.cached(u, maxPixel: maxPixel) { image = hit; loadedKey = u.absoluteString }
            return
        }
        let key = u.absoluteString
        if loadedKey == key, image != nil { return }
        if let hit = ImagePipeline.shared.cached(u, maxPixel: maxPixel) {
            image = hit
            loadedKey = key
            return
        }
        image = nil
        var img = await ImagePipeline.shared.image(u, maxPixel: maxPixel)
        if img == nil, let fb = fallbackURL, fb != url, let fu = URL(string: fb) {
            img = await ImagePipeline.shared.image(fu, maxPixel: maxPixel)
        }
        guard !Task.isCancelled else { return }
        withAnimation(Motion.imageFade) { image = img }
        loadedKey = key
    }
}

private struct DeferImageLoadKey: EnvironmentKey { static let defaultValue = false }
private struct GhostedRowKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Rows far below the focused one on Home: every row is built up front, and
    /// without this every poster in every row downloaded and decoded at launch
    /// (hundreds of images competing on an A8).
    var deferImageLoad: Bool {
        get { self[DeferImageLoadKey.self] }
        set { self[DeferImageLoadKey.self] = newValue }
    }

    /// Home's row just above the focused one: kept (at 1 % opacity) only so Up
    /// is a native move. Its art isn't drawn — bright posters still showed
    /// faintly on a TV. (A colour filter instead made the TV composite a stale
    /// band of the backdrop.)
    var ghostedRow: Bool {
        get { self[GhostedRowKey.self] }
        set { self[GhostedRowKey.self] = newValue }
    }
}

/// A title logo (fits, bottom-leading) or a text fallback.
struct LogoOrTitle: View {
    let logo: String?
    let title: String
    var maxSize: CGSize = CGSize(width: 560, height: 200)
    var alignment: Alignment = .bottomLeading
    var fallbackStyle: TypeStyle = .heroLogoFallback

    @State private var failed = false
    @State private var image: UIImage?
    @Environment(\.ghostedRow) private var ghosted
    private static let shadows = !PerformanceProfile.isConstrained

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: maxSize.width, maxHeight: maxSize.height, alignment: alignment)
                    // A soft shadow is an offscreen pass every frame the logo moves;
                    // on A8/A10X the scrims behind it carry the contrast instead.
                    .shadow(color: .black.opacity(Self.shadows ? 0.35 : 0), radius: Self.shadows ? 12 : 0, y: Self.shadows ? 4 : 0)
            } else if logo == nil || failed {
                Text(title)
                    .textStyle(fallbackStyle)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .multilineTextAlignment(alignment == .center || alignment == .top ? .center : .leading)
                    .frame(maxWidth: maxSize.width, alignment: alignment)
                    .shadow(color: .black.opacity(Self.shadows ? 0.4 : 0), radius: Self.shadows ? 10 : 0)
            } else {
                Color.clear.frame(width: maxSize.width * 0.6, height: maxSize.height * 0.6)
            }
        }
        .opacity(ghosted ? 0 : 1)
        .allowsHitTesting(false)
        .task(id: logo) {
            failed = false
            image = nil
            guard let s = logo, let u = URL(string: s) else { failed = true; return }
            if let img = await ImagePipeline.shared.image(u, maxPixel: ImageSize.logo) { image = img } else { failed = true }
        }
    }
}
