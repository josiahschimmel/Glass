import Foundation

/// When a load should stop because HDMI dropped, and when it may go again.
///
/// A Dolby Vision mode switch can take the HDMI audio route down for about two
/// seconds. A film loaded across that came back with 8 channels instead of 32,
/// and Atmos stayed gone. Left alone, the same receiver came back at 8 and
/// climbed to 32 a few seconds later. One recovery per open.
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

    /// Plain multichannel PCM. A route that can carry Atmos reports more.
    public static let surroundChannels = 8
    /// Then the film opens on whatever HDMI offers.
    public static let longestWait: Double = 8
    public static let checkEvery: Double = 0.25

    /// The most channels HDMI offered since this open began.
    public private(set) var channelsBefore: Int?
    private var used = false

    public init() {}

    /// Feed every route reading taken during the load. True, once, when an
    /// Atmos-capable HDMI route has just disappeared.
    public mutating func dropped(_ route: Route) -> Bool {
        guard !used else { return false }
        if route.isHDMI {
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

    /// Everything HDMI had before is back, or the sound now goes elsewhere.
    public func isBack(_ route: Route) -> Bool {
        route.isHDMI ? route.maxChannels >= (channelsBefore ?? 0) : route.hasOutput
    }
}
