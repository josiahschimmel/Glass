import Foundation

/// When a load should stop because HDMI dropped, and when it may go again.
///
/// A Dolby Vision mode switch can take the HDMI audio route down for about two
/// seconds. A film loaded across that came back with 8 channels instead of 32,
/// and Atmos stayed gone. Left alone, the same receiver came back at 8 after
/// 2.5 s and climbed to 32 another 5.8 s later. One recovery per open.
public struct HDMIRecovery: Sendable {
    public struct Route: Equatable, Sendable {
        public var isHDMI: Bool
        /// False while HDMI renegotiates: there is no output at all.
        public var hasOutput: Bool
        public var maxChannels: Int

        public init(isHDMI: Bool, hasOutput: Bool, maxChannels: Int) {
            self.isHDMI = isHDMI
            self.hasOutput = hasOutput
            self.maxChannels = maxChannels
        }
    }

    public enum Step: Equatable, Sendable {
        case wait
        /// Load again. False when time ran out first.
        case open(recovered: Bool)
    }

    /// Plain multichannel PCM. A route that can carry Atmos reports more.
    public static let surroundChannels = 8
    /// How long to wait for any HDMI output.
    public static let longestWithoutHDMI: Double = 8
    /// And, once it is back, for the channels it had.
    public static let longestForChannels: Double = 8
    public static let checkEvery: Double = 0.25
    /// How long the second load has to show a picture.
    public static let longestWithoutPicture: Double = 30

    /// The most channels HDMI offered since this open began.
    public private(set) var channelsBefore: Int?
    /// Seconds waited with the app in front.
    public private(set) var waited: Double = 0
    private var returnedAt: Double?
    private var used = false

    public init() {}

    /// Feed every route reading taken during the load. True, once, when an
    /// Atmos-capable HDMI route has just disappeared.
    ///
    /// `hdmiWentAway`: the system announced the loss. The reading comes later,
    /// and a quick reconnect can already be back in it with fewer channels.
    public mutating func dropped(_ route: Route, hdmiWentAway: Bool = false) -> Bool {
        guard !used else { return false }
        if route.isHDMI {
            if hdmiWentAway, let before = channelsBefore, route.maxChannels < before {
                used = true
                return true
            }
            if route.maxChannels > Self.surroundChannels {
                channelsBefore = max(channelsBefore ?? 0, route.maxChannels)
            }
            return false
        }
        // Moving to another output (AirPods) is a choice, not a drop.
        guard channelsBefore != nil, !route.hasOutput else { return false }
        used = true
        return true
    }

    /// Start the wait, or start it over when the viewer comes back from Home:
    /// HDMI may have changed again meanwhile.
    public mutating func restartWait() {
        waited = 0
        returnedAt = nil
    }

    /// One check, every `checkEvery` seconds with the app in front. `route` is
    /// nil until there has been a reading since the wait (re)started.
    public mutating func check(_ route: Route?) -> Step {
        waited += Self.checkEvery
        if let route {
            if isBack(route) { return .open(recovered: true) }
            if route.isHDMI, returnedAt == nil { returnedAt = waited }
        }
        let deadline = returnedAt.map { $0 + Self.longestForChannels } ?? Self.longestWithoutHDMI
        return waited >= deadline ? .open(recovered: false) : .wait
    }

    /// Everything HDMI had before is back, or the sound now goes elsewhere.
    private func isBack(_ route: Route) -> Bool {
        route.isHDMI ? route.maxChannels >= (channelsBefore ?? 0) : route.hasOutput
    }
}
