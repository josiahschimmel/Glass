/// A provider's video ID and the season/episode key used by sync can differ.
/// Check both against live state, including when a previously opened menu fires.
public enum NextUpEligibility {
    public static func allowsActions(
        videoID: String?, showID: String, season: Int?, episode: Int?,
        isWatched: (String) -> Bool, isFinished: (String) -> Bool
    ) -> Bool {
        guard let videoID, !videoID.isEmpty, !isWatched(videoID), !isFinished(videoID) else { return false }
        guard let season, let episode else { return true }
        let syncID = "\(showID):\(season):\(episode)"
        return syncID == videoID || (!isWatched(syncID) && !isFinished(syncID))
    }
}
