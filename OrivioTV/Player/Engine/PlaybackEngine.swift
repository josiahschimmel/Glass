import UIKit
import GlassCore
import AVFoundation
import SwiftUI

/// The only engine Glass builds. Older saved values are not this type; the
/// settings enum (`EnginePreference`) still decodes them and playback ignores them.
enum EngineKind: String, Codable, CaseIterable {
    case aether

    var label: String { "AetherEngine" }
}

/// A chapter on the title. Mapped from AetherEngine's `ChapterInfo`.
struct Chapter: Equatable {
    var start: TimeInterval
    var end: TimeInterval
    var title: String
}

/// One on-screen subtitle cue. The renderer reads these fields directly.
final class SubtitlePart {
    var start: TimeInterval
    var end: TimeInterval
    var origin: CGPoint = .zero
    var canvasSize: CGSize = .zero
    let text: NSAttributedString?
    var image: UIImage?
    var textPosition: TextPosition?

    init(_ start: TimeInterval, _ end: TimeInterval, attributedString: NSAttributedString?) {
        self.start = start
        self.end = end
        text = attributedString
    }
}

/// ASS-style placement. `verticalAlign` / `horizontalAlign` match the slots
/// the subtitle layer already buckets cues into.
struct TextPosition {
    var verticalAlign: VerticalAlignment = .bottom
    var horizontalAlign: HorizontalAlignment = .center
}

enum EngineState: Equatable {
    case preparing
    case ready
    case playing
    case paused
    case buffering
    case ended
    case failed(String)
}

/// A track the engine exposes (audio or embedded subtitle).
struct EngineTrack: Identifiable, Hashable {
    let id: String
    let index: Int
    let name: String
    let language: String?
    let codec: String?
    let channels: Int?
    let isDefault: Bool
    let isForced: Bool
    let isImage: Bool
    var isAtmos: Bool = false
    var isHearingImpaired: Bool = false
    var isCommentary: Bool = false
    var isNativelyRenderedSubtitle: Bool = false

    var displayName: String {
        var parts: [String] = []
        if let l = language, let n = Languages.normalize(l) { parts.append(Languages.name(n)) }
        if !name.isEmpty, !parts.contains(name) { parts.append(name) }
        if let c = codec { parts.append(c) }
        if let ch = channels { parts.append(Self.channelLabel(ch)) }
        if isForced { parts.append("Forced") }
        return parts.isEmpty ? "Track \(index + 1)" : parts.joined(separator: " · ")
    }

    static func channelLabel(_ ch: Int) -> String {
        switch ch {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(ch) ch"
        }
    }
}

/// What the Video tab's Format column shows.
struct VideoFormatInfo: Equatable {
    var badge: String?
    var dynamicRange: String?
    var output: String?
    var codec: String?
    var resolution: CGSize?
    var bitDepth: Int?
    var primaries: String?
    var transfer: String?
    var frameRate: Double?
    var bitrate: Int?
    var isDolbyVision = false
    var dvProfile: Int?
    var isHDR = false
    var untagged = false
}

struct AudioFormatInfo: Equatable {
    var trackID: Int?
    var badge: PlaybackBadges.Audio?
    var layout: String?
    var codec: String?
    var channels: Int?
    var atmos: String?
    var output: String?
}

/// Whether the source has sent its first bytes during the current open.
enum SourceByteState {
    /// The engine reported nothing about this open (no failover on it).
    case unknown
    /// The open is under way and no bytes have arrived yet.
    case waiting
    case received
}

/// Active AetherEngine video route, used by the content filter for skip safety and Audio Sync arithmetic.
enum EngineVideoRoute: Equatable {
    case none
    case loopback
    case software
    case remoteBypass
    case audio
}

/// Failure category reported by the engine so software-route skip failures can reopen once.
enum EngineFailureKind: Equatable {
    case general
    case softwarePipelineFailed
}

@MainActor
protocol PlaybackEngineDelegate: AnyObject {
    func engine(_ e: PlaybackEngine, state: EngineState)
    func engine(_ e: PlaybackEngine, startupStatus: String)
    func engineDidRenderFirstFrame(_ e: PlaybackEngine)
    func engineTracksChanged(_ e: PlaybackEngine)
    func engineFormatChanged(_ e: PlaybackEngine)
}

/// The common surface every engine offers the view model.
@MainActor
protocol PlaybackEngine: AnyObject {
    var kind: EngineKind { get }
    var delegate: PlaybackEngineDelegate? { get set }
    var view: UIView { get }
    var currentTime: Double { get }
    var sourceTime: Double { get }
    var sourceTimeFollowsPicture: Bool { get }
    var duration: Double { get }
    /// Seconds buffered ahead of the playhead (absolute time).
    var bufferedTime: Double { get }
    var isPlaying: Bool { get }
    var isSeeking: Bool { get }
    var isReady: Bool { get }
    var canSeek: Bool { get }
    var videoRoute: EngineVideoRoute { get }
    var lastFailureKind: EngineFailureKind { get }
    var naturalSize: CGSize { get }
    var chapters: [Chapter] { get }
    var rate: Float { get set }
    /// Output gain (0.0–1.0). The content filter writes true zero (0.0) and restores baseline.
    var volume: Float { get set }
    var audioTracks: [EngineTrack] { get }
    var selectedAudio: EngineTrack? { get }
    var subtitleTracks: [EngineTrack] { get }
    var activePrimarySubtitleTrackIndex: Int? { get }
    var activeSecondarySubtitleTrackIndex: Int? { get }
    var videoInfo: VideoFormatInfo { get }
    var audioInfo: AudioFormatInfo { get }
    var supportsAudioDelay: Bool { get }
    /// Seconds; positive = voices later.
    var audioDelay: Double { get set }
    var downloadedBytes: Int64 { get }
    /// First bytes of the current open, for the 12 s no-bytes failover.
    var sourceBytes: SourceByteState { get }
    /// Loading again after an HDMI drop. The engine times this itself, and
    /// reports `.failed` when no picture comes.
    var isReopening: Bool { get }
    /// Bridge for Picture in Picture on the native engine.
    var avPlayerLayer: AVPlayerLayer? { get }

    var needsForegroundVideoRestore: Bool { get }
    var pictureInPictureActive: Bool { get set }
    var onFilterClockSample: ((_ currentTime: Double, _ sourceTime: Double, _ followsPicture: Bool) -> Void)? { get set }
    var onPrimarySubtitleCuesChanged: (([FilterLine]) -> Void)? { get set }
    var onSecondarySubtitleCuesChanged: (([FilterLine]) -> Void)? { get set }
    var onHDMIRecovered: (() -> Void)? { get set }

    func restoreVideo() async throws
    func start(url: URL, headers: [String: String], startAt: Double, autoplay: Bool)
    func play()
    func pause()
    func seek(to time: Double, exact: Bool, retainLateLanding: Bool, report: @escaping (SeekTracker.Result) -> Void)
    func checkStalledSeek(paused: Bool, online: Bool)
    func select(audio: EngineTrack)
    /// Embedded subtitle selection (nil = none). Text cues are fetched with `subtitleParts(at:)`.
    func select(subtitle: EngineTrack?)
    /// Idempotent hidden secondary embedded subtitle selection for the content filter.
    func selectSecondarySubtitle(index: Int?)
    func primarySubtitleFilterLines() -> [FilterLine]
    func secondarySubtitleFilterLines() -> [FilterLine]
    func subtitleParts(at time: Double) -> [SubtitlePart]
    func setContentMode(_ mode: UIView.ContentMode)
    /// `resetDisplayCriteria: false` between items (episode advance, source
    /// switch, failover, retry): the next engine takes over the display pin
    /// instead of the panel bouncing to the menu mode and back.
    func stop(resetDisplayCriteria: Bool)
}

extension PlaybackEngine {
    /// The final stop, after the exit path has released the display.
    func stop() { stop(resetDisplayCriteria: true) }

    func seek(to time: Double, report: @escaping (SeekTracker.Result) -> Void) {
        seek(to: time, exact: false, retainLateLanding: false, report: report)
    }
}

/// Every engine-selection branch logs a line here; shown in the info panel.
/// "A player that can explain itself is debuggable from the couch."
@MainActor
final class PlaybackDecisionLog: ObservableObject {
    struct Entry: Identifiable {
        let id = UUID()
        let date = Date()
        let stage: String
        let choice: String
        let reason: String
    }
    @Published private(set) var entries: [Entry] = []

    func log(_ stage: String, _ choice: String, _ reason: String) {
        entries.append(Entry(stage: stage, choice: choice, reason: reason))
        if entries.count > 80 { entries.removeFirst(entries.count - 80) }
        PlayerProbe.event("decision", "\(stage): \(choice) — \(reason)")
    }
}
