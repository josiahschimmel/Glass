import Foundation

/// Indexed profanity mute and caption timeline for one subtitle source.
/// Keeps audio mute windows separate from full-cue caption windows so
/// a 1 s audio mute still shows the complete blanked line for its full duration.
public struct FilterTimeline: Equatable, Sendable {
    public private(set) var entries: [FilterSpeech] = []
    private var audioWindows: [Range<Double>] = []
    private var captionIndex = SubtitleCueIndex(cues: [])

    public init() {}

    public init(entries: [FilterSpeech]) {
        replace(with: entries)
    }

    public var isEmpty: Bool { entries.isEmpty }

    public mutating func replace(with next: [FilterSpeech]) {
        entries = next.sorted { a, b in
            a.caption.start != b.caption.start ? a.caption.start < b.caption.start : a.caption.end < b.caption.end
        }
        var raw: [Range<Double>] = []
        for entry in entries {
            raw.append(contentsOf: entry.windows)
        }
        raw.sort { $0.lowerBound != $1.lowerBound ? $0.lowerBound < $1.lowerBound : $0.upperBound < $1.upperBound }
        var merged: [Range<Double>] = []
        for w in raw where w.upperBound > w.lowerBound {
            if let last = merged.last, w.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, w.upperBound)
            } else {
                merged.append(w)
            }
        }
        audioWindows = merged
        captionIndex = SubtitleCueIndex(cues: entries.map {
            let r = $0.captionRange
            return (start: r.lowerBound, end: r.upperBound)
        })
    }

    /// True when audio should be muted at playback time `time`.
    /// - `audioOffset`: `applicableVisibleSubtitleDelay + effectiveAudioSync`
    ///   (positive audio sync presents voices later, so mute windows shift forward).
    /// - `lead`: scheduling allowance ahead of `time` (early mute, never early unmute).
    public func isMuted(at time: Double, audioOffset: Double = 0, lead: Double = 0) -> Bool {
        guard !audioWindows.isEmpty, time.isFinite else { return false }
        let shifted = time - audioOffset
        // Binary search for the first window whose upperBound > shifted.
        var lo = 0
        var hi = audioWindows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if audioWindows[mid].upperBound <= shifted {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        guard lo < audioWindows.count else { return false }
        let w = audioWindows[lo]
        return shifted + max(0, lead) >= w.lowerBound && shifted < w.upperBound
    }

    /// Returns masked caption lines active at `time` (accounting for `subtitleDelay`
    /// only when filtering from the displayed track, and extending to cover active mutes
    /// shifted by `audioOffset`).
    public func activeCaptions(at time: Double, subtitleDelay: Double = 0, audioOffset: Double = 0, lead: Double = 0) -> [FilterLine] {
        guard !entries.isEmpty, time.isFinite else { return [] }
        let t = time - subtitleDelay
        var indices = Set(captionIndex.active(at: t))
        // Include the same early mute interval used by isMuted, even when
        // Audio Sync moves it entirely outside the displayed cue.
        let audioT = time - audioOffset
        let early = max(0, lead)
        if audioT != t || early > 0 {
            var candidates = Set(captionIndex.active(at: audioT))
            if early > 0 { candidates.formUnion(captionIndex.active(at: audioT + early)) }
            for idx in candidates where entries[idx].muted(at: audioT, lead: early) {
                indices.insert(idx)
            }
        }
        return indices.sorted().map { entries[$0].caption }
    }

    /// Returns the next media time (on the same clock axis as `time`) where
    /// mute state will flip, for cancellable boundary scheduling.
    public func nextBoundary(after time: Double, audioOffset: Double = 0, lead: Double = 0) -> Double? {
        guard !audioWindows.isEmpty, time.isFinite else { return nil }
        let safeLead = max(0, lead)
        for w in audioWindows {
            let muteOn = w.lowerBound + audioOffset - safeLead
            let muteOff = w.upperBound + audioOffset
            if muteOn > time + 0.005 { return muteOn }
            if muteOff > time + 0.005 { return muteOff }
        }
        return nil
    }
}
