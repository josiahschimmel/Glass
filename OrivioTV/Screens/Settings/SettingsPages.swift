import SwiftUI
import GlassCore

/// The root page of each category (§11).
struct SettingsCategoryPage: View {
    let category: SettingsCategory

    var body: some View {
        VStack(alignment: .leading, spacing: 44) {
            switch category {
            case .account: AccountSettings()
            case .streams: StreamsSettings()
            case .appearance: AppearanceSettingsPage()
            case .playback: PlaybackSettings()
            case .subtitles: SubtitlesAudioSettings()
            case .trackers: TrackerSettings()
            case .about: AboutSettings()
            }
        }
    }
}

// MARK: - Account

private struct AccountSettings: View {
    @EnvironmentObject private var nav: SettingsNav
    @ObservedObject private var hub = SyncHub.shared
    @ObservedObject private var account = OrivioAccount.shared
    @State private var confirm: ConfirmAction?
    @State private var showQR = false
    @State private var backup: BackupSheet?

    enum BackupSheet: String, Identifiable { case export, restore; var id: String { rawValue } }

    private var syncValue: String {
        if hub.isSyncing { return "Syncing…" }
        guard let d = hub.lastSync else { return "Never" }
        return RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date())
    }

    var body: some View {
        SettingsGroup(header: "Glass account",
                      footer: hub.lastError.map { "Last error: \($0)" }
                        ?? (hub.isSignedIn ? "Profiles, add-ons, library, progress, watched, collections and settings sync with your other devices."
                                           : "Sign in to sync profiles, add-ons, library, and progress across your devices.")) {
            if hub.isSignedIn {
                SettingsRow(label: "Signed in", value: hub.accountEmail ?? "Glass account") {}
                SettingsRow(label: "Sync Now", value: syncValue) { Task { await hub.syncNow() } }
            } else if account.isConfigured {
                SettingsRow(label: "Sign In with QR Code", icon: "qrcode") {
                    account.startQRLogin()
                    showQR = true
                }
                SettingsRow(label: "Sign In with Email", chevron: true, icon: "envelope") {
                    nav.push("Sign In") { EmailSignInPage() }
                }
            } else {
                SettingsRow(label: "Glass account", value: "Not configured in this build") {}
            }
        }
        SettingsGroup(header: "Local Backup", footer: "This profile's add-ons, library, progress, watched marks, collections and settings as one file. It includes your add-on links — your AIOStreams link opens your AIOStreams setup — but no passwords, account tokens or TMDB key. Restoring merges; nothing here is removed.") {
            SettingsRow(label: "Export Backup", icon: "square.and.arrow.up") { backup = .export }
            SettingsRow(label: "Restore Backup", icon: "square.and.arrow.down") { backup = .restore }
        }
        SettingsGroup(footer: "Removes Continue Watching and watched marks for this profile on this Apple TV.") {
            SettingsRow(label: "Clear Watch History", destructive: true) {
                confirm = ConfirmAction(title: "Clear Watch History?", message: "Continue Watching and every watched mark on this Apple TV will be removed.",
                                        button: "Clear") {
                    AppStores.shared.progress.clearAll()
                    AppStores.shared.watched.clearAll()
                    ToastCenter.shared.show("Watch history cleared")
                }
            }
        }
        if hub.isSignedIn {
            SettingsGroup {
                SettingsRow(label: "Sign Out", destructive: true) {
                    confirm = ConfirmAction(title: "Sign out of Glass?", message: "This Apple TV stops syncing. Your data stays on the account.",
                                            button: "Sign Out") { hub.signOut() }
                }
            }
        }
        Color.clear.frame(height: 1)
            .confirmation($confirm)
            .fullScreenCover(isPresented: $showQR) { QRSignInSheet { account.cancelQRLogin(); showQR = false } }
            .fullScreenCover(item: $backup) { kind in
                switch kind {
                case .export:
                    PhoneInputSheet(title: "Export Backup", prompt: "Download the file and keep it private: it includes your add-on links, and your AIOStreams link opens your AIOStreams setup. It has no passwords, account tokens or TMDB key.",
                                    exportFilename: LocalBackup.filename, exportText: LocalBackup.export()) { backup = nil }
                case .restore:
                    PhoneInputSheet(title: "Restore Backup", prompt: "Paste the contents of a Glass backup file.", multiline: true) { text in
                        Task {
                            do {
                                let r = try await LocalBackup.importBackup(text)
                                backup = nil
                                ToastCenter.shared.show("Restored \(r.library) library, \(r.watched) watched, \(r.addons) add-ons", systemImage: "checkmark.circle")
                            } catch {
                                ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
                            }
                        }
                    } onDone: { backup = nil }
                }
            }
            .onChange(of: hub.isSignedIn) { _, signedIn in if signedIn { showQR = false } }
    }
}

/// The Orivio QR sign-in: the code page on the phone, the app never sees the password.
private struct QRSignInSheet: View {
    @ObservedObject private var account = OrivioAccount.shared
    let onCancel: () -> Void

    var body: some View {
        SignInSheet(title: "Sign In to Glass", url: account.qrLogin?.webURL, code: account.qrLogin?.code,
                    status: account.errorMessage ?? account.qrLogin?.status ?? "Getting a code…", onCancel: onCancel)
    }
}

private struct EmailSignInPage: View {
    @ObservedObject private var account = OrivioAccount.shared
    @EnvironmentObject private var nav: SettingsNav
    @State private var email = ""
    @State private var password = ""
    @State private var working = false

    var body: some View {
        SettingsGroup(footer: account.errorMessage ?? "Signing in with the QR code is safer — your password never touches the TV.") {
            TextEntryRow(label: "Email", text: $email, keyboard: .emailAddress)
            TextEntryRow(label: "Password", text: $password, masked: true)
            SettingsRow(label: working ? "Signing In…" : "Sign In", icon: "person.crop.circle.badge.checkmark") {
                guard !working else { return }
                working = true
                Task {
                    await account.signIn(email: email, password: password)
                    working = false
                    password = ""
                    if account.isSignedIn { nav.pop() }
                }
            }
        }
    }
}

// MARK: - Appearance

private struct AppearanceSettingsPage: View {
    @EnvironmentObject private var home: HomeSettingsStore
    @EnvironmentObject private var appearance: AppearanceStore

    var body: some View {
        SettingsGroup(header: "Navigation") {
            PickerRow(label: "Navigation style", options: NavigationStyle.allCases, selection: $appearance.value.navigationStyle, title: \.label)
            if appearance.value.navigationStyle == .rail {
                ToggleRow(label: "Hide side rail when closed", detail: "Pages use the full width; press Left at the edge or Back to open it",
                          isOn: $appearance.value.railAutoHide)
            }
        }
        SettingsGroup(header: "Colour", footer: "Artwork-tinted backgrounds take their colour from the title's artwork; off keeps the Ambience colour everywhere.") {
            PickerRow(label: "Ambience", options: Ambience.allCases, selection: $appearance.value.ambience, title: \.label,
                      swatch: { Color.hex($0.hexes.0) },
                      onPreview: { a in appearance.preview = a.map { var s = appearance.value; s.ambience = $0; return s } })
            PickerRow(label: "Accent color", options: AccentChoice.allCases, selection: $appearance.value.accent, title: \.label,
                      swatch: { Color.hex($0.hex) },
                      onPreview: { a in appearance.preview = a.map { var s = appearance.value; s.accent = $0; return s } })
            ToggleRow(label: "Artwork-tinted backgrounds", isOn: $appearance.value.artworkTint)
        }
        SettingsGroup(header: "Home") {
            ToggleRow(label: "Recommendation rows", detail: "\"… to Watch After …\" rows built from what you finished last",
                      isOn: $home.value.afterWatchingRows)
        }
        SettingsGroup(header: "Trailers") {
            ToggleRow(label: "Hero video", detail: "Automatically play trailers behind the artwork on Home", isOn: $home.value.heroVideo)
            ToggleRow(label: "Trailer sound", detail: "Play trailers with sound on Home and title pages", isOn: $home.value.trailerSound)
        }
    }
}

// MARK: - AIOStreams

private struct StreamsSettings: View {
    @EnvironmentObject private var addons: AddonManager
    @State private var draft = ""
    @State private var saving = false
    @State private var status: String?

    var body: some View {
        SettingsGroup(header: "Manifest", footer: footer) {
            TextEntryRow(label: "Manifest URL",
                         detail: "One AIOStreams URL. Catalogs and streams come from this manifest.",
                         text: Binding(get: { draft }, set: { value in
                             draft = value
                             Task { await save(value) }
                         }),
                         placeholder: AIOStreamsManifestURL.example,
                         footer: "Paste the manifest from aiostreams.fortheweak.cloud, or a LAN / Tailscale URL later. stremio:// links work.",
                         keyboard: .URL)
            SettingsRow(label: saving ? "Checking…" : "Use this manifest", value: status) {
                guard !saving else { return }
                Task { await save(draft) }
            }
        }
        .onAppear {
            if draft.isEmpty { draft = addons.streamManifestURL ?? "" }
        }
    }

    private var footer: String {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "OpenSubtitles stays installed for English subtitles. Saving a URL replaces every other catalog and stream add-on."
        }
        switch AIOStreamsManifestURL.parse(trimmed) {
        case .failure(let error):
            return error.localizedDescription
        case .success(let parsed):
            switch parsed.kind {
            case .fortheweak: return "AIOStreams on aiostreams.fortheweak.cloud. \(parsed.normalized)"
            case .lan: return "LAN manifest. \(parsed.normalized)"
            case .tailscale: return "Tailscale manifest. \(parsed.normalized)"
            case .other: return "Custom host. \(parsed.normalized)"
            }
        }
    }

    private func save(_ raw: String) async {
        saving = true
        defer { saving = false }
        switch await addons.setSingleManifest(raw) {
        case .success(let saved):
            status = saved.isEmpty ? "Cleared" : "Saved"
            if !saved.isEmpty { draft = saved }
        case .failure(let error):
            status = error.localizedDescription
        }
    }
}

/// State for a device-code / PIN sign-in shown in `SignInSheet`.
@MainActor
final class DeviceFlow: ObservableObject, Identifiable {
    let id = UUID()
    let title: String
    @Published var url: String?
    @Published var code: String?
    @Published var status = "Getting a code…"
    /// The last attempt ended (expired, denied, network): offer a new code.
    @Published var failed = false
    var task: Task<Void, Never>?

    init(title: String) { self.title = title }
    func cancel() { task?.cancel() }
}

/// Trakt's device-code sign-in, shared by Settings › Trakt and first launch:
/// fills `flow` as the code arrives, polls until approved, saves the tokens
/// and the username, then starts a sync. Throws on expiry, denial, network
/// errors and cancellation.
enum TraktConnect {
    static let notConfiguredMessage = "Trakt isn't set up in this build (it has no Trakt client ID), so it can't be connected here."

    @MainActor static func run(_ flow: DeviceFlow, trakt: TraktStore) async throws {
        flow.failed = false
        flow.url = nil
        flow.code = nil
        flow.status = "Getting a code…"
        guard TraktService.isConfigured else { throw HTTPError.other(notConfiguredMessage) }
        let info = try await TraktService.startDeviceCode()
        flow.url = info.verificationURL
        flow.code = info.userCode
        flow.status = "Waiting for you to approve…"
        let tokens = try await TraktService.pollDeviceToken(info)
        trakt.set(tokens, user: nil)
        let name = await TraktService.username()
        trakt.set(tokens, user: name)
        Task { await TraktSync.sync() }
    }
}

// MARK: - Playback

private struct PlaybackSettings: View {
    @EnvironmentObject private var player: PlayerSettingsStore

    var body: some View {
        SettingsGroup(header: "Auto-play", footer: "A credits chapter in the file shows Up Next earlier than this.") {
            ToggleRow(label: "Auto-play next episode", isOn: $player.value.autoPlayNextEpisode)
            PickerRow(label: "Show Up Next", options: [10, 15, 20, 30, 45, 60, 90, 120, 180], selection: $player.value.upNextSecondsBeforeEnd) {
                "\($0) s before the end"
            }
            PickerRow(label: "Auto-play countdown", options: [0, 5, 10, 15, 20, 30, -1], selection: $player.value.autoPlayCountdown) {
                $0 < 0 ? "Unlimited" : ($0 == 0 ? "Immediately" : "\($0) s")
            }
            ToggleRow(label: "Still watching?", isOn: $player.value.stillWatchingEnabled)
            if player.value.stillWatchingEnabled {
                PickerRow(label: "Ask after", options: [2, 3, 4, 5, 6, 8], selection: $player.value.stillWatchingAfter) { "\($0) episodes" }
            }
            ToggleRow(label: "Keep next episode on the same source", isOn: $player.value.keepSameSourceForNext)
        }
        SettingsGroup(header: "Seeking") {
            PickerRow(label: "Skip amount", options: [5, 10, 15, 30], selection: $player.value.skipAmount) { "\($0) s" }
            PickerRow(label: "Scrubber jump", options: [30, 60, 120, 300], selection: $player.value.scrubberJump) { $0 >= 60 ? "\($0 / 60) min" : "\($0) s" }
            ToggleRow(label: "Skip Intro button", isOn: $player.value.skipIntroButton)
            ToggleRow(label: "Auto-skip intros", isOn: $player.value.autoSkipIntros)
            ToggleRow(label: "AniSkip for anime", isOn: $player.value.aniSkip)
        }
        SettingsGroup(header: "Sources") {
            ToggleRow(label: "Use AIOStreams order", isOn: $player.value.useAIOStreamsOrder)
            ToggleRow(label: "Link filters", isOn: $player.value.linkFilters)
            PickerRow(label: "Links per resolution", options: [2, 4, 6, 8, 10, 20], selection: $player.value.linksPerResolution) { "\($0)" }
            PickerRow(label: "Source search patience", options: [15, 30, 45, 60, 90], selection: $player.value.sourceSearchPatience) { "\($0) s" }
            PickerRow(label: "Minimum resolution", options: [nil, "720p", "1080p", "2160p"], selection: $player.value.minimumResolution) { $0 ?? "Any" }
            ToggleRow(label: "Hide AV1", isOn: $player.value.hideAV1)
            ToggleRow(label: "HDR only", isOn: $player.value.hdrOnly)
            ToggleRow(label: "Dolby Vision only", isOn: $player.value.dolbyVisionOnly)
            ToggleRow(label: "Cached only", isOn: $player.value.cachedOnly)
        }
        SettingsGroup(header: "Auto-play source") {
            ToggleRow(label: "Auto-play best source", isOn: $player.value.autoPlayBestSource)
            ToggleRow(label: "Cached sources only", isOn: $player.value.autoPlayCachedOnly)
            ToggleRow(label: "Reuse last link", isOn: $player.value.reuseLastLink)
            if player.value.reuseLastLink {
                PickerRow(label: "Reuse window", options: [6, 12, 24, 48, 72, 168], selection: $player.value.reuseWindowHours) {
                    $0 >= 48 ? "\($0 / 24) days" : "\($0) hours"
                }
            }
        }
        SettingsGroup(header: "Player", footer: "Glass plays everything in AetherEngine: TrueHD Atmos as 5.1.2, Dolby Vision Profile 7 as 8.1.") {
            PickerRow(label: "Video scaling", options: VideoScaling.allCases, selection: $player.value.videoScaling, title: \.label)
        }
        SettingsGroup(header: "Disk cache", footer: "Experimental. Keeps the film you're watching on disk so rewinds and seeks land on cached bytes. Off by default; turn it off again if a film is slow to start.") {
            ToggleRow(label: "Hybrid disk cache", isOn: $player.value.hybridCache)
        }
        CacheStorageGroup()
        SettingsGroup(header: "Content & trailers") {
            ToggleRow(label: "Parental guide", isOn: $player.value.parentalGuide)
            PickerRow(label: "Auto-play trailer on Detail", options: [-1, 0, 1, 2, 3, 5], selection: $player.value.detailTrailerDelay) {
                $0 < 0 ? "Off" : ($0 == 0 ? "Immediately" : "After \($0) s")
            }
        }
    }
}

/// Settings › Playback › Storage: what Glass's cache holds, and Clear cache.
private struct CacheStorageGroup: View {
    @ObservedObject private var presenter = PlayerPresenter.shared
    @State private var usage: StorageUsage?
    @State private var clearing = false
    @State private var confirm: ConfirmAction?

    private var blocked: Bool { _ = presenter.request; return CacheCleaner.isBlocked }

    var body: some View {
        SettingsGroup(header: "Storage", footer: "The total includes your library and watch progress, which are kept. Clear cache removes images and data and engine temp files; settings, Trakt sign-in, watch progress, collections and the Home snapshot stay. Diagnostics are deleted by turning Capture diagnostics off. Not available while something is playing.") {
            SettingsRow(label: "Cache", detail: usage?.breakdown,
                        value: usage.map { StoragePolicy.format(bytes: $0.total) } ?? "Measuring…") {
                refresh()
            }
            SettingsRow(label: clearing ? "Clearing…" : "Clear cache",
                        value: blocked ? "Stop playback first" : usage.map { StoragePolicy.format(bytes: $0.clearable) },
                        destructive: !blocked) {
                guard !clearing, !CacheCleaner.isBlocked else { return }
                confirm = ConfirmAction(title: "Clear cache?", message: "Artwork and catalogs will download again.", button: "Clear") {
                    clear()
                }
            }
        }
        .confirmation($confirm)
        .task { refresh() }
    }

    private func refresh() {
        Task {
            let measured = await Task.detached(priority: .utility) { CacheCleaner.measure() }.value
            usage = measured
        }
    }

    private func clear() {
        // Checked again: playback can start while the confirmation is up.
        guard !clearing, !CacheCleaner.isBlocked else { return }
        clearing = true
        Task {
            let before = usage
            let after = await Task.detached(priority: .userInitiated) { () -> StorageUsage in
                CacheCleaner.clear()
                return CacheCleaner.measure()
            }.value
            usage = after
            clearing = false
            PlayerProbe.event("storage", "cleared before=\(before?.total ?? -1) \(after.diagnosticLine)")
            ToastCenter.shared.show("Cache cleared")
        }
    }
}

// MARK: - Subtitles & Audio

private struct SubtitlesAudioSettings: View {
    @EnvironmentObject private var player: PlayerSettingsStore
    @ObservedObject private var audioSetup = AudioSetup.shared

    private var languages: [String] { Languages.common }

    var body: some View {
        SettingsGroup(header: "Audio", footer: "Audio system ranks sources for what you're listening on. Auto reads the audio output: HDMI with more than 8 channels is Atmos, 6 to 8 is Surround, anything else is Stereo. Now: \(audioSetup.label).") {
            PickerRow(label: "Preferred language", options: languages, selection: $player.value.preferredAudioLanguage, title: Languages.name)
            PickerRow(label: "Audio system", options: AudioSystem.allCases, selection: $player.value.audioSystem, title: \.label)
        }
        RearSpeakerSettings()
        SettingsGroup(header: "Subtitles", footer: "Embedded tracks and OpenSubtitles are limited to English (en, eng, english).") {
            SettingsRow(label: "Language", value: "English") {}
            ToggleRow(label: "On by default", isOn: $player.value.subtitlesOnByDefault)
            ToggleRow(label: "Prefer forced subtitles", isOn: $player.value.preferForcedSubtitles)
            ToggleRow(label: "Prefer add-on subtitles", detail: "OpenSubtitles when a file has no English embedded track", isOn: $player.value.preferAddonSubtitles)
            ToggleRow(label: "Full styled subtitles", detail: "Keep ASS/SSA styling on screen", isOn: $player.value.fullStyledSubtitles)
        }
        SettingsGroup(header: "Style", footer: "Changes apply to captions right away, including during playback.") {
            PickerRow(label: "Size", options: SubtitleStyle.sizes, selection: $player.value.subtitleSize) { "\(Int($0)) pt" }
            PickerRow(label: "Font", options: SubtitleStyle.fonts, selection: $player.value.subtitleFont) { $0 }
            PickerRow(label: "Color", options: SubtitleStyle.colors, selection: $player.value.subtitleColor) { $0 }
            ToggleRow(label: "Bold", isOn: $player.value.subtitleBold)
            ToggleRow(label: "Outline", isOn: $player.value.subtitleOutline)
            if player.value.subtitleOutline {
                PickerRow(label: "Outline color", options: SubtitleStyle.colors, selection: $player.value.subtitleOutlineColor) { $0 }
                PickerRow(label: "Outline thickness", options: SubtitleStyle.outlineWidths, selection: $player.value.subtitleOutlineWidth) { "\(Int($0))" }
            }
            ToggleRow(label: "Background plate", isOn: $player.value.subtitleBackground)
            if player.value.subtitleBackground {
                PickerRow(label: "Background opacity", options: [0.15, 0.25, 0.35, 0.45, 0.55, 0.65, 0.75, 0.85, 1.0],
                          selection: $player.value.subtitleBackgroundOpacity) { "\(Int($0 * 100))%" }
            }
            PickerRow(label: "Vertical position", options: [-40, -20, 0, 20, 40, 60, 80, 100, 120, 140, 160],
                      selection: $player.value.subtitleVerticalOffset) { $0 == 0 ? "Default" : ($0 > 0 ? "Up \(Int($0))" : "Down \(Int(-$0))") }
            PickerRow(label: "Timing offset", options: stride(from: -5.0, through: 5.0, by: 0.5).map { $0 }, selection: $player.value.subtitleDelay) {
                $0 == 0 ? "Off" : String(format: "%+.1f s", $0)
            }
        }
    }
}

/// Rear speaker test and Atmos layout: both off/default until changed, both kept
/// on this Apple TV only.
private struct RearSpeakerSettings: View {
    @ObservedObject private var test = RearSpeakerTest.shared

    var body: some View {
        SettingsGroup(header: "Rear speaker test (experimental)",
                      footer: "Sends the rear channels of a TrueHD Atmos film to a laptop on your network, to test other rear speakers in time with the Sonos Arc. Type the address and code into the laptop program. DD+ Atmos films are not covered. Turn it off when you're done: while it is on, anyone on your network with the code can hear what is playing.") {
            ToggleRow(label: "Rear speaker test", isOn: Binding(get: { test.isOn }, set: { test.setOn($0) }))
            if test.isOn {
                SettingsRow(label: "Apple TV address", value: test.address) {}
                SettingsRow(label: "Code", value: test.code) {}
                SettingsRow(label: "Laptop", value: test.laptop) {}
            }
        }
        .onAppear { test.startIfOn() }
        SettingsGroup(footer: "5.1.2 is the normal setting for the Sonos Arc. 7.1.4 is an experiment and changes the next film you open.") {
            PickerRow(label: "Atmos layout (experimental)", options: AtmosLayout.allCases,
                      selection: Binding(get: { RearSpeakerTest.atmosLayout }, set: { RearSpeakerTest.setAtmosLayout($0) })) { $0.rawValue }
        }
    }
}

// MARK: - Trakt

private struct TrackerSettings: View {
    @EnvironmentObject private var trakt: TraktStore
    @EnvironmentObject private var flags: TraktFlagsStore
    @State private var syncing = false
    @State private var flow: DeviceFlow?
    @State private var confirm: ConfirmAction?

    var body: some View {
        SettingsGroup(header: "Trakt", footer: trakt.needsReconnect ? "Trakt needs you to sign in again." : nil) {
            if trakt.isSignedIn {
                SettingsRow(label: "Trakt", value: trakt.needsReconnect ? "Reconnect Needed" : "Connected as \(trakt.username ?? "you")",
                            valueColor: trakt.needsReconnect ? Palette.destructive : nil) {
                    if trakt.needsReconnect { connect() }
                }
            } else {
                SettingsRow(label: "Connect Trakt", icon: "qrcode") { connect() }
            }
            ToggleRow(label: "Scrobble", detail: "Tell Trakt what you're watching as you play", isOn: $flags.value.scrobble)
            ToggleRow(label: "Sync watch history", isOn: $flags.value.syncHistory)
            ToggleRow(label: "Sync Continue Watching", isOn: $flags.value.syncContinueWatching)
            ToggleRow(label: "Sync watchlist", isOn: $flags.value.syncWatchlist)
            ToggleRow(label: "Sync ratings", isOn: $flags.value.syncRatings)
        }
        if trakt.isSignedIn {
            SettingsGroup(footer: trakt.lastError.map { "Last error: \($0)" }) {
                SettingsRow(label: "Sync Now", value: syncing ? "Syncing…" : trakt.lastSync.map { RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: Date()) }) {
                    syncing = true
                    Task { await TraktSync.sync(); syncing = false }
                }
                SettingsRow(label: "Clear Trakt Continue Watching") {
                    confirm = ConfirmAction(title: "Clear Trakt Continue Watching?", message: "Every in-progress item on Trakt is removed.", button: "Clear") {
                        Task { await TraktSync.clearPlayback(); ToastCenter.shared.show("Trakt Continue Watching cleared") }
                    }
                }
            }
            SettingsGroup {
                SettingsRow(label: "Disconnect Trakt", destructive: true) {
                    confirm = ConfirmAction(title: "Disconnect Trakt?", message: "Scrobbling and sync stop for this profile.", button: "Disconnect") {
                        trakt.set(nil, user: nil)
                    }
                }
            }
        }
        Color.clear.frame(height: 1)
            .fullScreenCover(item: $flow) { f in
                DeviceFlowSheet(flow: f) { f.cancel(); flow = nil }
            }
            .confirmation($confirm)
    }

    private func connect() {
        let f = DeviceFlow(title: "Connect Trakt")
        flow = f
        f.task = Task { @MainActor in
            do {
                try await TraktConnect.run(f, trakt: trakt)
                flow = nil
                ToastCenter.shared.show("Trakt connected")
            } catch is CancellationError {
            } catch {
                f.status = error.localizedDescription
                f.failed = true
            }
        }
    }
}

/// Observes a `DeviceFlow` so the sheet updates as the code arrives.
struct DeviceFlowSheet: View {
    @ObservedObject var flow: DeviceFlow
    let onCancel: () -> Void
    var body: some View {
        SignInSheet(title: flow.title, url: flow.url, code: flow.code, status: flow.status, onCancel: onCancel)
    }
}

// MARK: - About

private struct AboutSettings: View {
    @State private var captureDiagnostics = ProbeGate.isEnabled

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "play.tv.fill")
                .font(.system(size: 80, weight: .semibold))
                .frame(width: 160, height: 160)
                .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(LinearGradient(
                    colors: [Color.hex("#7B5CFF"), Color.hex("#3E63DD")], startPoint: .topLeading, endPoint: .bottomTrailing)))
            Text("Glass").font(.system(size: 40, weight: .bold))
            Text("Version \(version)").textStyle(.meta)
        }
        .frame(maxWidth: .infinity)
        SettingsGroup(header: "System") {
            SettingsRow(label: "tvOS", value: UIDevice.current.systemVersion) {}
            SettingsRow(label: "Device", value: PerformanceProfile.deviceName) {}
        }
        SettingsGroup(header: "Advanced", footer: "Anyone on your local network can read the last 24 hours of playback logs in a browser at http://<Apple TV IP>:8123 (add /recent for just the latest events) while capture is on. Logs are kept in the cache for up to 24 hours, 25 MB at most. Only enable on a trusted network. Turning it off deletes the saved logs.") {
            ToggleRow(label: "Capture diagnostics (LAN log server)", isOn: Binding(
                get: { captureDiagnostics },
                set: { on in
                    UserDefaults.standard.set(on, forKey: ProbeGate.defaultsKey)
                    ProbeGate.set(on)
                    captureDiagnostics = on
                }
            ))
        }
    }
}

/// Measures and clears Glass's cache (`StoragePolicy` decides what is what).
/// Never touches OrivioData (progress, history, settings overflow), settings,
/// Trakt sign-in, collections, the Home snapshot, the avatar catalog or the
/// diagnostics log (that goes with its own toggle). Runs off the main actor.
enum CacheCleaner {
    /// Playback (or Picture in Picture) is running: the hybrid cache and the
    /// engine's spools are in use, so Clear cache waits.
    @MainActor static var isBlocked: Bool {
        PlayerPresenter.shared.hasPlayback || MediaCacheServer.shared.hasLiveSession
    }

    static func measure() -> StorageUsage {
        let fm = FileManager.default
        var usage = StorageUsage()
        let caches = Persistence.cachesURL
        for name in (try? fm.contentsOfDirectory(atPath: caches.path)) ?? [] {
            let url = caches.appendingPathComponent(name)
            if name == "OrivioCache" {
                for child in (try? fm.contentsOfDirectory(atPath: url.path)) ?? [] {
                    usage.add(size(of: url.appendingPathComponent(child)), to: StoragePolicy.bucket(orivioCacheEntry: child))
                }
            } else {
                usage.add(size(of: url), to: StoragePolicy.bucket(cachesEntry: name))
            }
        }
        let tmp = fm.temporaryDirectory
        for name in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? [] {
            usage.add(size(of: tmp.appendingPathComponent(name)), to: StoragePolicy.bucket(tmpEntry: name) ?? .other)
        }
        return usage
    }

    /// Clears in place: the URLCache's own store (so space comes back now), the
    /// in-memory images, derived art caches, and engine temp older than this call.
    static func clear() {
        let started = Date()
        HTTP.urlCache?.removeAllCachedResponses()
        URLCache.shared.removeAllCachedResponses()
        ImagePipeline.shared.purge()
        let fm = FileManager.default
        let orivio = Persistence.orivioCacheURL
        for name in (try? fm.contentsOfDirectory(atPath: orivio.path)) ?? []
        where StoragePolicy.bucket(orivioCacheEntry: name).clearable {
            let url = orivio.appendingPathComponent(name)
            var isDir: ObjCBool = false
            // Folders stay (FocusArtStore made its own once); their files go.
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                for child in (try? fm.contentsOfDirectory(atPath: url.path)) ?? [] {
                    try? fm.removeItem(at: url.appendingPathComponent(child))
                }
            } else {
                try? fm.removeItem(at: url)
            }
        }
        let scratch = PlayerScratch.directory
        for entry in (try? fm.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: entry)
        }
        PlayerTempSweep.sweepHybridLeftovers()
        PlayerTempSweep.sweepEngineTemp(olderThan: started)
        PlayerTempSweep.sweepSpools(olderThan: started)
    }

    private static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey]
        let values = try? url.resourceValues(forKeys: keys)
        guard values?.isDirectory == true else {
            return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        var total: Int64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        while let file = walker?.nextObject() as? URL {
            let v = try? file.resourceValues(forKeys: keys)
            if v?.isDirectory != true { total += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0) }
        }
        return total
    }
}
