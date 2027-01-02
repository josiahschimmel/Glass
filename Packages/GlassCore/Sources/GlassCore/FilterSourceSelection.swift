import Foundation

/// Pure selection policy for choosing the content filter's English text subtitle source
/// independently of whether visible subtitles are turned on or off.
public enum FilterSourceSelection {
    // Aether 7.85.0's CC tap mirrors into the primary channel only.
    public static func requiresPrimaryChannel(_ codec: String?) -> Bool {
        ["eia_608", "eia_708", "cea708", "cea_708"].contains(codec?.lowercased() ?? "")
    }

    public static func isBitmap(_ codec: String) -> Bool {
        let key = codec.lowercased()
        return ["pgs", "hdmv", "dvb_sub", "dvbsub", "dvd_sub", "dvdsub", "vobsub", "xsub"]
            .contains { key.contains($0) }
    }

    public struct EmbeddedCandidate: Equatable, Sendable {
        public let index: Int
        public let language: String?
        public let name: String
        public let isForced: Bool
        public let isImage: Bool
        public let isHearingImpaired: Bool
        public let isCommentary: Bool
        public let isNativelyRendered: Bool

        public init(
            index: Int,
            language: String?,
            name: String,
            isForced: Bool,
            isImage: Bool,
            isHearingImpaired: Bool = false,
            isCommentary: Bool = false,
            isNativelyRendered: Bool = false
        ) {
            self.index = index
            self.language = language
            self.name = name
            self.isForced = isForced
            self.isImage = isImage
            self.isHearingImpaired = isHearingImpaired
            self.isCommentary = isCommentary
            self.isNativelyRendered = isNativelyRendered
        }

        public var isUsableForFilter: Bool {
            guard !isForced, !isImage, !isCommentary, !isNativelyRendered else { return false }
            guard EnglishSubtitles.isEnglish(language, embeddedTitle: name) else { return false }
            return !FilterSourceSelection.isNonDialogueLabel(name)
        }
    }

    public struct AddonCandidate: Equatable, Sendable {
        public let url: String
        public let language: String
        public let isHearingImpaired: Bool

        public init(url: String, language: String, isHearingImpaired: Bool = false) {
            self.url = url
            self.language = language
            self.isHearingImpaired = isHearingImpaired
        }

        public var isUsableForFilter: Bool {
            guard EnglishSubtitles.isEnglish(language), let source = URL(string: url),
                  ["http", "https"].contains(source.scheme?.lowercased() ?? "") else { return false }
            return source.host?.isEmpty == false
        }
    }

    public enum Choice: Equatable, Sendable {
        /// Reuse the already-selected primary embedded track (shares viewer delay).
        case primaryEmbedded(index: Int)
        /// Open an independent hidden secondary embedded track.
        case secondaryEmbedded(index: Int)
        /// Reuse the currently displayed English add-on sidecar (shares viewer delay).
        case displayedAddon(url: String)
        /// Download and parse an English add-on sidecar in the background.
        case backgroundAddon(url: String)
        /// Waiting for add-on subtitle list to finish loading.
        case pending
        /// No usable English text subtitle source exists.
        case unavailable
    }

    public static func isNonDialogueLabel(_ name: String) -> Bool {
        let lower = name.lowercased()
        let markers = ["forced", "signs", "songs", "commentary", "director", "cast", "trivia", "fact"]
        let words = Set(lower.split(whereSeparator: { !$0.isLetter }).map(String.init))
        return markers.contains(where: { words.contains($0) })
    }

    /// Priority:
    /// 1. Suitable full-dialogue English embedded text already selected as primary.
    /// 2. Best suitable English embedded text track via secondary channel (full before SDH).
    /// 3. Displayed English add-on subtitle (if not failed).
    /// 4. Best English add-on subtitle (skipping failed URLs).
    /// 5. `.pending` while add-ons are still loading, otherwise `.unavailable`.
    public static func choose(
        embedded: [EmbeddedCandidate],
        primaryEmbeddedIndex: Int?,
        displayedAddonURL: String?,
        addons: [AddonCandidate],
        failedAddonURLs: Set<String>,
        addonsLoaded: Bool
    ) -> Choice {
        let usableEmbedded = embedded.filter(\.isUsableForFilter)

        if let primary = primaryEmbeddedIndex,
           usableEmbedded.contains(where: { $0.index == primary }) {
            return .primaryEmbedded(index: primary)
        }

        if let best = usableEmbedded.first(where: { !$0.isHearingImpaired }) ?? usableEmbedded.first {
            return .secondaryEmbedded(index: best.index)
        }

        let usableAddons = addons.filter { $0.isUsableForFilter && !failedAddonURLs.contains($0.url) }
        if let displayed = displayedAddonURL,
           usableAddons.contains(where: { $0.url == displayed }) {
            return .displayedAddon(url: displayed)
        }

        if let bestAddon = usableAddons.first(where: { !$0.isHearingImpaired }) ?? usableAddons.first {
            return .backgroundAddon(url: bestAddon.url)
        }

        return addonsLoaded ? .unavailable : .pending
    }
}
