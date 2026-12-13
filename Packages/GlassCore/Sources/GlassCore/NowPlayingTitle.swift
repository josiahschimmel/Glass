import Foundation

public enum NowPlayingTitle {
    public static func format(_ title: String, season: Int? = nil, episode: Int? = nil,
                              episodeTitle: String? = nil) -> String {
        var parts = [title]
        if let season, let episode {
            parts.append(String(format: "S%02ldE%02ld", season, episode))
        }
        if let name = episodeTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty, !parts.contains(name) {
            parts.append(name)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
