import UIKit
import AVFoundation
import AVKit
import GlassCore

/// AetherEngine owns display matching. Glass can reapply the current window's
/// criteria on demand and releases them when returning to the menus.
@MainActor
final class DisplayModeManager {
    static let shared = DisplayModeManager()

    var onLog: ((String) -> Void)?

    private var displayManager: AVDisplayManager? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first?.avDisplayManager
    }

    var supportsDolbyVision: Bool { AVPlayer.availableHDRModes.contains(.dolbyVision) }

    /// Waits out a requested mode switch using tvOS's own signal
    /// (`isDisplayModeSwitchInProgress`), then a settling beat for HDMI link
    /// training. Guessing from the refresh rate missed range-only switches
    /// (SDR → Dolby Vision at the same rate, e.g. with Match Frame Rate off):
    /// the picture went in mid-renegotiation and the panel wedged grey.
    /// Returns whether a switch actually happened.
    @discardableResult
    func waitForSwitch(limit: Double = 12, startWithin: Double = 1.5) async -> Bool {
        guard let dm = displayManager else { return false }
        // tvOS starts the switch a beat after the request (or not at all when
        // nothing needs to change, or Match Content's toggles exclude it).
        var started = dm.isDisplayModeSwitchInProgress
        var waited = 0
        while !started, Double(waited) < startWithin * 10 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return false }
            waited += 1
            started = dm.isDisplayModeSwitchInProgress
        }
        guard started else {
            onLog?("display: no mode switch needed")
            return false
        }
        var elapsed = 0
        while dm.isDisplayModeSwitchInProgress, Double(elapsed) < limit * 10 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return true }
            elapsed += 1
        }
        onLog?("display: switch finished after \(Double(elapsed + waited) / 10) s")
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        return true
    }

    /// Triple Play/Pause replays the exact criteria, including Dolby Vision metadata.
    func blindResync() -> Task<Void, Never>? {
        guard let dm = displayManager,
              let restore = DisplayResync.begin(read: { dm.preferredDisplayCriteria },
                                                write: { dm.preferredDisplayCriteria = $0 }) else {
            onLog?("display: no preferred criteria to re-sync")
            return nil
        }
        onLog?("display: blind re-sync")
        return restore
    }

    /// The exit sequence's release (menus otherwise stay at 24 Hz). Returns
    /// whether the panel may now be switching back (the caller waits it out).
    @discardableResult
    func releaseForExit() -> Bool {
        guard let dm = displayManager else { return false }
        let hadCriteria = dm.preferredDisplayCriteria != nil
        dm.preferredDisplayCriteria = nil
        return hadCriteria
    }
}
