import UIKit
import SwiftUI
import GlassCore

enum SubtitleStyle {
    static let sizes: [Double] = [20, 24, 28, 32, 36, 42, 48, 56]
    static let fonts = ["System", "Helvetica Neue", "Avenir Next", "Gill Sans", "Georgia", "Times New Roman", "Typewriter", "Menlo", "Verdana"]
    static let colors = ["White", "Off-White", "Yellow", "Cyan", "Green", "Grey", "Black"]
    static let outlineWidths: [Double] = [1, 2, 3, 4, 6]

    static func color(_ name: String) -> UIColor {
        switch name {
        case "Off-White": return UIColor(white: 0.9, alpha: 1)
        case "Yellow": return UIColor(red: 1, green: 0.92, blue: 0.2, alpha: 1)
        case "Cyan": return .cyan
        case "Green": return UIColor(red: 0.3, green: 1, blue: 0.4, alpha: 1)
        case "Grey": return UIColor(white: 0.7, alpha: 1)
        case "Black": return .black
        default: return .white
        }
    }

    static func argb(_ c: UIColor) -> [CGFloat] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return [a, r, g, b]
    }

    static func font(_ name: String, size: CGFloat, bold: Bool) -> UIFont {
        let weight: UIFont.Weight = bold ? .bold : .semibold
        switch name {
        case "System": return .systemFont(ofSize: size, weight: weight)
        case "Typewriter": return UIFont(name: bold ? "AmericanTypewriter-Bold" : "AmericanTypewriter", size: size) ?? .monospacedSystemFont(ofSize: size, weight: weight)
        case "Menlo": return UIFont(name: bold ? "Menlo-Bold" : "Menlo-Regular", size: size) ?? .monospacedSystemFont(ofSize: size, weight: weight)
        default:
            let base = UIFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
            if bold, let d = base.fontDescriptor.withSymbolicTraits(.traitBold) { return UIFont(descriptor: d, size: size) }
            return base
        }
    }

    /// Strips the cue's own font/colour/background/stroke/shadow (ASS styles
    /// otherwise override every setting) and applies the profile's style. Italic survives.
    static func styled(_ source: NSAttributedString, s: PlayerSettings) -> NSAttributedString {
        let plain = source.string.replacingOccurrences(of: "\\N", with: "\n")
        let out = NSMutableAttributedString(string: plain)
        let font = Self.font(s.subtitleFont, size: CGFloat(s.subtitleSize), bold: s.subtitleBold)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color(s.subtitleColor), .paragraphStyle: para]
        if s.subtitleOutline {
            attrs[.strokeColor] = color(s.subtitleOutlineColor)
            attrs[.strokeWidth] = -CGFloat(s.subtitleOutlineWidth) * 2.2
        }
        let full = NSRange(location: 0, length: out.length)
        out.addAttributes(attrs, range: full)
        source.enumerateAttribute(.font, in: NSRange(location: 0, length: min(source.length, out.length))) { value, range, _ in
            if let f = value as? UIFont, f.fontDescriptor.symbolicTraits.contains(.traitItalic),
               let d = font.fontDescriptor.withSymbolicTraits([.traitItalic, s.subtitleBold ? .traitBold : []]) {
                out.addAttribute(.font, value: UIFont(descriptor: d, size: font.pointSize), range: range)
            }
        }
        return out
    }
}

/// A selectable subtitle track (None, embedded, add-on).
struct SubtitleChoice: Identifiable, Hashable {
    enum Source: Hashable { case none, embedded(EngineTrack), addon(AddonSubtitle) }
    let id: String
    let title: String
    let detail: String?
    let language: String?
    let source: Source
    var isForced: Bool = false

    static let none = SubtitleChoice(id: "none", title: "None", detail: nil, language: nil, source: .none)
}

/// One of the nine ASS screen positions. Overlapping cues are bucketed per slot
/// so signs no longer land on dialogue.
struct SubtitleSlot: Hashable {
    var v: Int  // 0 top, 1 middle, 2 bottom
    var h: Int  // 0 left, 1 centre, 2 right

    init(_ part: SubtitlePart) {
        let p = part.textPosition
        switch p?.verticalAlign {
        case .top?: v = 0
        case .center?: v = 1
        default: v = 2
        }
        switch p?.horizontalAlign {
        case .leading?: h = 0
        case .trailing?: h = 2
        default: h = 1
        }
    }
}

/// UIKit subtitle renderer: text cues per slot, PGS/VobSub bitmaps scaled from the decoder canvas.
final class SubtitleLayerView: UIView {
    private var labels: [SubtitleSlot: UILabel] = [:]
    private var plates: [SubtitleSlot: UIView] = [:]
    private var imageViews: [UIImageView] = []
    private var lastKey = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError() }

    func render(parts: [SubtitlePart], settings s: PlayerSettings, bottomInset: CGFloat) {
        let key = parts.map { "\($0.start)-\($0.end)-\($0.text?.string ?? "img")-\($0.textPosition?.verticalAlign == .top ? 0 : ($0.textPosition?.verticalAlign == .center ? 1 : 2))" }.joined(separator: "|") + "\(s.subtitleSize)\(s.subtitleColor)\(s.subtitleVerticalOffset)\(bottomInset)\(s.subtitleBackground)\(s.subtitleOutline)\(s.subtitleFont)\(s.subtitleBold)\(s.subtitleBackgroundOpacity)\(bounds.size)"
        guard key != lastKey else { return }
        lastKey = key
        labels.values.forEach { $0.removeFromSuperview() }
        plates.values.forEach { $0.removeFromSuperview() }
        imageViews.forEach { $0.removeFromSuperview() }
        labels = [:]; plates = [:]; imageViews = []

        // Bitmap subtitles: composite every rect of the event.
        for part in parts where part.image != nil {
            guard let img = part.image else { continue }
            let canvas = part.canvasSize == .zero ? CGSize(width: 1920, height: 1080) : part.canvasSize
            let scale = min(bounds.width / canvas.width, bounds.height / canvas.height)
            let offset = CGPoint(x: (bounds.width - canvas.width * scale) / 2, y: (bounds.height - canvas.height * scale) / 2)
            let iv = UIImageView(image: img)
            iv.frame = CGRect(x: offset.x + part.origin.x * scale,
                              y: offset.y + part.origin.y * scale - CGFloat(s.subtitleVerticalOffset),
                              width: img.size.width * scale, height: img.size.height * scale)
            addSubview(iv)
            imageViews.append(iv)
        }

        var bySlot: [SubtitleSlot: [SubtitlePart]] = [:]
        for part in parts where part.text != nil && part.image == nil { bySlot[SubtitleSlot(part), default: []].append(part) }
        for (slot, list) in bySlot {
            let joined = NSMutableAttributedString()
            for (i, p) in list.enumerated() {
                if i > 0 { joined.append(NSAttributedString(string: "\n")) }
                joined.append(SubtitleStyle.styled(p.text!, s: s))
            }
            let label = UILabel()
            label.numberOfLines = 0
            label.attributedText = joined
            label.textAlignment = slot.h == 0 ? .left : (slot.h == 2 ? .right : .center)
            let maxWidth = bounds.width * 0.8
            let size = label.sizeThatFits(CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
            let x: CGFloat
            switch slot.h {
            case 0: x = bounds.width * 0.08
            case 2: x = bounds.width * 0.92 - size.width
            default: x = (bounds.width - size.width) / 2
            }
            let y: CGFloat
            switch slot.v {
            case 0: y = 60 + CGFloat(max(0, -s.subtitleVerticalOffset))
            case 1: y = (bounds.height - size.height) / 2
            default: y = bounds.height - bottomInset - CGFloat(s.subtitleVerticalOffset) - size.height
            }
            label.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            if s.subtitleBackground {
                let plate = UIView(frame: label.frame.insetBy(dx: -14, dy: -6))
                plate.backgroundColor = UIColor.black.withAlphaComponent(CGFloat(s.subtitleBackgroundOpacity))
                plate.layer.cornerRadius = 8
                addSubview(plate)
                plates[slot] = plate
            }
            addSubview(label)
            labels[slot] = label
        }
    }

    func clear() {
        render(parts: [], settings: PlayerSettings(), bottomInset: 0)
    }
}

/// Subtitles on their own update path (P7): observes the controller, so a cue
/// change redraws this layer alone. PlayerScreen read `vm.subtitles.parts`
/// without observing SubtitleController, and cues only changed on screen
/// because the player model republished `bufferedTime` four times a second.
struct SubtitleOverlay: View {
    @ObservedObject var subtitles: SubtitleController
    let settings: PlayerSettings
    var bottomInset: CGFloat = 84

    var body: some View {
        SubtitleLayer(parts: subtitles.parts, settings: settings, bottomInset: bottomInset)
    }
}

struct SubtitleLayer: UIViewRepresentable {
    let parts: [SubtitlePart]
    let settings: PlayerSettings
    var bottomInset: CGFloat = 84

    func makeUIView(context: Context) -> SubtitleLayerView { SubtitleLayerView() }

    func updateUIView(_ v: SubtitleLayerView, context: Context) {
        v.render(parts: parts, settings: settings, bottomInset: bottomInset)
    }
}

/// Owns subtitle tracks: embedded + add-on, the default pick, delay and the current cues.
@MainActor
final class SubtitleController: ObservableObject {
    @Published private(set) var choices: [SubtitleChoice] = [.none]
    @Published private(set) var selected: SubtitleChoice = .none
    @Published private(set) var parts: [SubtitlePart] = []
    @Published var delay: Double = 0 {
        didSet {
            if oldValue != delay { onChoicesOrSelectionChanged?() }
        }
    }
    @Published private(set) var addonSubtitles: [AddonSubtitle] = []
    @Published private(set) var addonsLoaded = false

    /// Content filter display hooks.
    var filterEnabled = false
    var filterLevel: ProfanityLevel = .strong
    var filterCovered = false
    var filterCaptionsProvider: ((_ time: Double) -> [FilterLine])?
    var onChoicesOrSelectionChanged: (() -> Void)?

    private var urlInfos: [String: SidecarSubtitle] = [:]
    private var selection = SubtitleSelection()
    private var needsAutoPick = false
    private var fetchTask: Task<Void, Never>?
    weak var engine: PlaybackEngine?

    private var showPreference: Bool?

    func reset(showPreference: Bool? = nil) {
        self.showPreference = showPreference
        fetchTask?.cancel()
        fetchTask = nil
        selection.reset()
        choices = [.none]
        selected = .none
        parts = []
        addonSubtitles = []
        addonsLoaded = false
        urlInfos = [:]
        onChoicesOrSelectionChanged?()
    }

    func loadAddonSubtitles(meta: MetaItem, video: MetaVideo?, filename: String?) {
        fetchTask?.cancel()
        let token = selection.beginLoad()
        addonsLoaded = false
        fetchTask = Task { [weak self] in
            let subs = await SubtitleFetcher.fetchAll(meta: meta, video: video, filename: filename)
            guard !Task.isCancelled, let self, self.selection.accept(token) else { return }
            self.addonSubtitles = subs
            self.addonsLoaded = true
            self.rebuild()
            // Retry a selected sidecar on manual reload. Never restore an older user choice.
            if case .addon(let sub) = self.selected.source, self.urlInfos[sub.url] == nil,
               let current = self.choices.first(where: { $0.id == self.selected.id }) {
                self.select(current)
            }
            self.onChoicesOrSelectionChanged?()
        }
    }

    func rebuild() {
        var list: [SubtitleChoice] = [.none]
        if let e = engine {
            if filterEnabled, case .embedded(let track) = selected.source,
               track.isNativelyRenderedSubtitle || track.isImage {
                selected = .none
                parts = []
                e.select(subtitle: nil)
            }
            for t in e.subtitleTracks where EnglishSubtitles.isEnglish(t.language, embeddedTitle: t.name) {
                if filterEnabled && (t.isNativelyRenderedSubtitle || t.isImage) { continue }
                list.append(SubtitleChoice(id: "e:\(t.id)", title: t.displayName, detail: t.isImage ? "Embedded · image" : "Embedded",
                                           language: "en", source: .embedded(t), isForced: t.isForced))
            }
        }
        // OpenSubtitles v3 (always installed) and AIOStreams' OpenSubtitles
        // serve the same files under different URLs: fold by language and
        // release, keeping the first add-on's row.
        let english = addonSubtitles.filter { EnglishSubtitles.isEnglish($0.lang) }
        let unique = SubtitleDedupe.unique(english, lang: { $0.lang }, id: { $0.id }, url: { $0.url }, label: { $0.label })
        for s in unique {
            list.append(SubtitleChoice(id: "a:\(s.url)", title: Languages.name("en"), detail: s.addonName, language: "en", source: .addon(s)))
        }
        choices = list
        needsAutoPick = true
        onChoicesOrSelectionChanged?()
    }

    /// The player tick retries when tracks arrive. Never latch a failed pick.
    func autoPickIfNeeded(settings s: PlayerSettings) {
        guard needsAutoPick, selection.canAutoPick(preferAddon: s.preferAddonSubtitles), choices.count > 1 else { return }
        needsAutoPick = false
        let embedded = choices.filter { if case .embedded = $0.source { return true }; return false }
        let policy = SubtitleAutoPick.policy(show: showPreference, defaultOn: s.subtitlesOnByDefault,
                                             preferForced: s.preferForcedSubtitles,
                                             prefersEnglishAudio: Languages.matches(s.preferredAudioLanguage, "en"))
        if policy != .on {
            if policy == .forcedOnly, let forced = embedded.first(where: { $0.isForced }) { select(forced) }
            return
        }
        let external = choices.first { if case .addon = $0.source { return true }; return false }
        let local = embedded.first { !$0.isForced } ?? embedded.first
        if let pick = s.preferAddonSubtitles ? (external ?? local) : (local ?? external) { select(pick) }
    }

    func select(_ choice: SubtitleChoice) {
        guard choices.contains(choice) else { return }
        selection.didSelect()
        selected = choice
        parts = []
        switch choice.source {
        case .none:
            engine?.select(subtitle: nil)
            urlInfos.values.forEach { $0.isEnabled = false }
        case .embedded(let t):
            urlInfos.values.forEach { $0.isEnabled = false }
            engine?.select(subtitle: t)
        case .addon(let s):
            engine?.select(subtitle: nil)
            guard let url = URL(string: s.url) else { return }
            urlInfos.values.forEach { $0.isEnabled = false }
            let info = urlInfos[s.url] ?? SidecarSubtitle(subtitleID: s.url, name: s.lang, url: url, userAgent: HTTP.userAgent)
            urlInfos[s.url] = info
            info.isEnabled = true
        }
        onChoicesOrSelectionChanged?()
    }

    /// Shares a downloaded add-on sidecar with the content filter without altering visible selection.
    func ensureSidecarLoaded(for addon: AddonSubtitle, onStateChange: @escaping @MainActor () -> Void) -> SidecarSubtitle? {
        guard let url = URL(string: addon.url) else { return nil }
        let info = urlInfos[addon.url] ?? SidecarSubtitle(subtitleID: addon.url, name: addon.lang, url: url, userAgent: HTTP.userAgent)
        urlInfos[addon.url] = info
        if info.state == .idle || info.state == .loading { info.addStateObserver(onStateChange) }
        info.ensureLoaded()
        return info
    }

    func sidecar(for url: String) -> SidecarSubtitle? {
        urlInfos[url]
    }

    /// A track (embedded or add-on) is selected: the player runs its 0.1 s clock.
    var hasSelection: Bool {
        if case .none = selected.source { return false }
        return true
    }

    /// Called on the player tick. Composes visible subtitles and temporary masked
    /// filter captions (even when visible subtitles are Off).
    func tick(time: Double) {
        if filterEnabled && filterCovered {
            if !parts.isEmpty { parts = [] }
            return
        }

        let t = time - delay
        var newParts: [SubtitlePart]
        switch selected.source {
        case .none:
            if filterEnabled, let lines = filterCaptionsProvider?(time), !lines.isEmpty {
                newParts = lines.map { SubtitlePart($0.start, $0.end, attributedString: NSAttributedString(string: $0.text)) }
            } else {
                newParts = []
            }
        case .embedded:
            let embeddedTime = filterEnabled ? (engine?.sourceTime ?? time) - delay : t
            let raw = engine?.subtitleParts(at: embeddedTime) ?? []
            newParts = filterEnabled ? composeFilteredVisible(raw, at: time) : raw
        case .addon(let s):
            let raw = urlInfos[s.url]?.search(for: t) ?? []
            newParts = filterEnabled ? composeFilteredVisible(raw, at: time) : raw
        }

        if Self.displaySignature(newParts) != Self.displaySignature(parts) {
            parts = newParts
        }
    }

    private func composeFilteredVisible(_ raw: [SubtitlePart], at time: Double) -> [SubtitlePart] {
        // Mask every visible text part and suppress unmaskable image parts (PGS/VobSub) while filtering.
        let filterLines = filterCaptionsProvider?(time) ?? []
        var composed: [SubtitlePart] = []
        for part in raw {
            if part.image != nil { continue }
            guard let attr = part.text else { continue }
            let masked = FilterSpeech.mask(attr.string, level: filterLevel)
            // Sequence analysis also masks words split between two cues.
            let line = filterLines.first { $0.start == part.start && $0.end == part.end }
            if masked.matched || line != nil {
                let copy = SubtitlePart(part.start, part.end, attributedString: NSAttributedString(string: line?.text ?? masked.text))
                copy.textPosition = part.textPosition
                composed.append(copy)
            } else {
                composed.append(part)
            }
        }
        // A forced sign or another overlapping line must not hide the muted dialogue.
        for line in filterLines where !composed.contains(where: { $0.text?.string == line.text }) {
            composed.append(SubtitlePart(line.start, line.end, attributedString: NSAttributedString(string: line.text)))
        }
        return composed
    }

    private struct PartSignature: Equatable {
        let start: Double
        let end: Double
        let text: String
        let isImage: Bool
    }

    private static func displaySignature(_ list: [SubtitlePart]) -> [PartSignature] {
        list.map { PartSignature(start: $0.start, end: $0.end, text: $0.text?.string ?? "", isImage: $0.image != nil) }
    }

    /// Re-fetch add-on tracks and restore the selection (replacing failed downloads).
    func reload(meta: MetaItem, video: MetaVideo?) {
        if filterEnabled { addonSubtitles = [] }
        urlInfos = [:]
        AddonClient.subtitleCache.removeAll()
        loadAddonSubtitles(meta: meta, video: video, filename: nil)
        onChoicesOrSelectionChanged?()
    }
}

/// OpenSubtitles / add-on sidecar (.srt, .vtt). Downloads once when enabled or
/// requested by the content filter, and answers `search(for:)` and `lines`.
@MainActor
final class SidecarSubtitle {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case empty
        case failed
    }

    var isEnabled: Bool = false {
        didSet {
            guard isEnabled else { return }
            // Choosing a track again retries a download that failed.
            if state == .failed || state == .empty { state = .idle }
            ensureLoaded()
        }
    }

    private(set) var state: LoadState = .idle
    private(set) var lines: [FilterLine] = []

    private let downloadURL: URL
    private let userAgent: String?
    private var parts: [SubtitlePart] = []
    /// Sorted cue lookup (perf item 3): no full scan on each 0.1 s tick.
    private var cueIndex = SubtitleCueIndex(cues: [])
    private var observers: [@MainActor () -> Void] = []

    init(subtitleID: String, name: String, url: URL, userAgent: String?) {
        self.downloadURL = url
        self.userAgent = userAgent
        _ = subtitleID
        _ = name
    }

    func addStateObserver(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    func ensureLoaded() {
        guard state == .idle else { return }
        state = .loading
        let url = downloadURL
        let agent = userAgent
        Task { [weak self] in
            let outcome = await Self.load(url: url, userAgent: agent)
            await MainActor.run {
                guard let self else { return }
                switch outcome {
                case .failed:
                    self.state = .failed
                case .parsed(let parsedLines):
                    self.lines = parsedLines
                    let builtParts = parsedLines.map {
                        SubtitlePart($0.start, $0.end, attributedString: NSAttributedString(string: $0.text))
                    }
                    self.parts = builtParts
                    self.cueIndex = SubtitleCueIndex(cues: builtParts.map { (start: $0.start, end: $0.end) })
                    self.state = parsedLines.isEmpty ? .empty : .loaded
                }
                let callbacks = self.observers
                self.observers.removeAll()
                for cb in callbacks { cb() }
            }
        }
    }

    func search(for time: TimeInterval) -> [SubtitlePart] {
        // Same cues, same order as filtering every part by `start <= time < end`.
        guard cueIndex.count == parts.count else { return parts.filter { $0.start <= time && time < $0.end } }
        return cueIndex.active(at: time).map { parts[$0] }
    }

    private enum FetchOutcome: Sendable {
        case failed
        case parsed([FilterLine])
    }

    private nonisolated static func load(url: URL, userAgent: String?) async -> FetchOutcome {
        var request = URLRequest(url: url)
        if let userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        // P8: UTF-16 (BOM or not) decoded as UTF-8 full of NULs and showed nothing.
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return .failed }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return .failed }
        guard let text = SubtitleTextDecoder.decode(data) else { return .failed }
        if text.contains("-->") { return .parsed(SubtitleFileParser.parse(text)) }
        return .parsed([])
    }
}
