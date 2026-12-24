/// The transport and failover follow intent. Only playback advances history.
public struct PlaybackPosition {
    public private(set) var watched: Double
    public private(set) var wanted: Double
    public private(set) var seeking = false
    private var awaitingMotion = false
    private var firstSample: Double?

    public init(resume: Double = 0) {
        watched = resume
        wanted = resume
    }

    public mutating func seek(to target: Double) {
        wanted = target
        seeking = true
    }

    public mutating func reopen(at target: Double) {
        wanted = target
        seeking = false
        awaitingMotion = true
        firstSample = nil
    }

    public mutating func landed(at time: Double) {
        reopen(at: time)
    }

    public mutating func rejected() {
        reopen(at: watched)
    }

    public mutating func observe(_ time: Double, playing: Bool) {
        guard !seeking, playing, time.isFinite, time >= 0 else { return }
        // Even after a landing, a paused frame or a stationary clock at the
        // target is not evidence the viewer has watched into the credits.
        if awaitingMotion {
            guard let firstSample else {
                self.firstSample = time
                return
            }
            guard time > firstSample else {
                self.firstSample = time
                return
            }
            awaitingMotion = false
        }
        watched = time
        wanted = time
    }

    public func savedPosition(duration: Double, credits: Double?) -> Double {
        if let credits, watched >= credits { return duration }
        return min(watched, duration)
    }
}
