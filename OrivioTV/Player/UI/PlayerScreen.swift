import SwiftUI
import GlassCore

enum PlayerFocus: Hashable {
    case catcher
    case bar
    case glyph(String)
    case popover(String)
    case skipIntro
    case pill(InfoTab)
    case row(String)
    case picker(String)
    case button(String)

    var area: PlayerFocusArea {
        switch self {
        case .catcher: return .video
        case .bar: return .bar
        case .glyph: return .glyphs
        case .popover: return .popover
        case .skipIntro: return .skipIntro
        case .pill, .row: return .sheet
        case .picker: return .picker
        case .button: return .overlay
        }
    }
}

/// The player: a full-screen cover over the root. Layers follow §7.8, bottom → top.
struct PlayerScreen: View {
    let request: PlaybackRequest
    @StateObject private var vm: PlayerViewModel
    @EnvironmentObject private var playerSettings: PlayerSettingsStore
    @FocusState private var focus: PlayerFocus?
    @Environment(\.theme) private var theme

    init(request: PlaybackRequest) {
        self.request = request
        // Returning from Picture in Picture adopts the parked model.
        if let parked = PlayerPresenter.shared.parkedModel, parked.currentRequest.id == request.id {
            _vm = StateObject(wrappedValue: parked)
        } else {
            _vm = StateObject(wrappedValue: PlayerViewModel(request: request))
        }
    }

    var body: some View {
        ZStack {
            // 1. Black.
            Color.black
            // 2. Video view.
            VideoHost(engineView: vm.engine?.view, vm: vm)
            // 3. Subtitles.
            SubtitleOverlay(subtitles: vm.subtitles, settings: playerSettings.value,
                            bottomInset: 84 + (vm.overlay.transportVisible ? 240 : 0))
                .allowsHitTesting(false)
            // 5. Remote catchers + the invisible focusable catcher button.
            RemoteInputLayer(vm: vm, focus: $focus).allowsHitTesting(false)
            catcher
            // 6. Black cover while re-syncing after background.
            if vm.resyncCover { Color.black }
            // 6b. Non-animated opaque cover for nudity scene skipping / blackout fallback.
            if vm.filterSceneCover {
                Color.black
                    .allowsHitTesting(false)
                    .transaction { $0.animation = nil }
            }
            // 7. Initial loading backdrop / rebuffer spinner.
            if !vm.firstFrameShown { PlayerLoadingBackdrop(vm: vm) }
            else if vm.showRebuffer { ProgressView().scaleEffect(1.6).allowsHitTesting(false) }
            // 8–10. Scrim, scrub HUD, transport.
            if vm.overlay.transportVisible || vm.scrub != nil {
                PlayerTransport(vm: vm, focus: $focus)
                    .transition(.opacity)
            }
            // 11. Full-screen pickers.
            if vm.overlay.isPicker { PlayerPickers(vm: vm, focus: $focus).transition(.opacity) }
            // 12. Info sheet.
            if vm.overlay == .info { PlayerInfoSheet(vm: vm, focus: $focus).transition(.opacity) }
            // 13. Switching source cover.
            if vm.isSwitchingSource, vm.firstFrameShown { SwitchingCover(label: vm.loadingStatus) }
            // 14. Up Next / Still watching / Post-play / Error.
            PlayerEndOverlays(vm: vm, focus: $focus)
            // 15. Toast (top-right).
            if let t = vm.toast { PlayerToast(text: t) }
            // 16. Quick-seek HUD.
            if let d = vm.quickSeekHUD, vm.overlay == .none { QuickSeekHUD(delta: d) }
            // 17. Skip Intro pill.
            if vm.skipIntroShown { skipIntroPill }
            // Each track gets its own fade timer and first Atmos confirmation.
            if vm.firstFrameShown, let id = vm.audioInfo.trackID, let badge = vm.audioInfo.badge {
                AudioFormatOverlay(badge: badge, schedule: vm.audioBadge)
                    .id(id)
                    // Never over a scrub or a seek HUD (the timer keeps running).
                    .opacity(vm.scrub == nil && vm.quickSeekHUD == nil ? 1 : 0)
                    .allowsHitTesting(false)
                    .focusable(false)
            }
            // 18. Exit black cover.
            if vm.exitCover { Color.black }
        }
        .ignoresSafeArea()
        .animation(Motion.chromeIn, value: vm.overlay)
        .onAppear {
            guard PlayerPresenter.shared.attach(vm) else { return }
            vm.screenVisible = true
            vm.onExit = { [id = request.id] in
                guard PlayerPresenter.shared.request?.id == id else { return }
                PlayerPresenter.shared.request = nil
            }
            vm.onNowPlayingChanged = { meta, video in NowPlayingReporter.changed(meta: meta, video: video) }
            if vm.started {
                PlayerPresenter.shared.parkedModel = nil
                vm.stopPiP()
            }
            vm.start()
            focus = .catcher
        }
        .onDisappear {
            // SwiftUI can briefly drop and re-add a just-presented cover.
            // Delay teardown so the new session survives that transient disappearance.
            // Entering PiP dismisses the cover but keeps the session alive.
            vm.screenVisible = false
            guard !vm.isTornDown else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [vm] in
                guard vm.isActive, !vm.screenVisible, !vm.pipActive else { return }
                vm.endForHandoff()
            }
        }
        .onPlayPauseCommand { vm.handle(.playPause(source: "focused")) }
        // Swallow Menu here so the cover never dismisses itself; the ladder decides (deduped with the window catcher).
        .onExitCommand { vm.handle(.menu) }
        .onChange(of: focus) { old, f in
            vm.focusArea = f?.area ?? .video
            if case .glyph(let id) = f { vm.focusedGlyph = id } else { vm.focusedGlyph = nil }
            // Areas and glyph ids only: popover and row ids can name add-on subtitles.
            PlayerProbe.event("input", "focus \(Self.probeName(old)) -> \(Self.probeName(f))")
            vm.noteInteraction()
            // Down off a track popover (onto its glyph) closes it.
            if vm.overlay == .audio || vm.overlay == .subtitles, let f, f.area != .popover {
                let glyph = vm.overlay == .audio ? "audio" : "subtitles"
                vm.overlay = vm.isPaused ? .pauseInfo : .controls
                vm.scheduleAutoHide()
                // The focus engine may skip past the glyph onto the bar; land on the popover's glyph.
                if f == .bar {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focus = .glyph(glyph) }
                }
            }
            if f == nil {
                DispatchQueue.main.async { if focus == nil, let d = defaultFocus { focus = d } }
            }
        }
        .onChange(of: vm.controlsSession) { _, _ in focus = .bar }
        .onChange(of: vm.overlay) { old, new in
            switch new {
            case .none: focus = .catcher
            case .controls, .pauseInfo: if !(old.transportVisible) { focus = .bar }
            case .info: focus = .pill(vm.infoTab)
            default: break
            }
        }
        .onChange(of: vm.requestedFocus) { _, r in
            guard let r else { return }
            switch r {
            case .skipIntro: focus = .skipIntro
            case .bar: focus = .bar
            case .glyphs: focus = .glyph("subtitles")
            case .video: focus = .catcher
            default: break
            }
            vm.requestedFocus = nil
        }
        .onChange(of: vm.requestedGlyph) { _, id in
            guard let id else { return }
            focus = .glyph(id)
            vm.requestedGlyph = nil
        }
    }

    /// A focus target for the diagnostics capture: the area, plus the glyph id.
    private static func probeName(_ f: PlayerFocus?) -> String {
        guard let f else { return "none" }
        if case .glyph(let id) = f { return "glyph:\(id)" }
        return "\(f.area)"
    }

    /// Where focus goes when it's lost (nil = the overlay places it itself).
    private var defaultFocus: PlayerFocus? {
        switch vm.overlay {
        case .none: return .catcher
        case .controls, .pauseInfo: return .bar
        case .info: return vm.infoPickerOpen ? nil : .pill(vm.infoTab)
        default: return nil
        }
    }

    /// Owns focus over bare video — without it remote commands stop arriving.
    private var catcher: some View {
        Button(action: {}) { Color.clear.frame(width: 2, height: 2) }
            .buttonStyle(BareFocusStyle())
            .focused($focus, equals: .catcher)
            .opacity(0.01)
            .disabled(vm.overlay != .none)
    }

    private var skipIntroPill: some View {
        let underTransport = vm.overlay.transportVisible
        return VStack {
            Spacer()
            HStack {
                Spacer()
                if underTransport {
                    Label("Skip Intro", systemImage: "playpause.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 28).frame(height: 64)
                        .glassBackground(Capsule(), dark: true)
                } else {
                    Button { vm.skipIntro() } label: {
                        Label("Skip Intro", systemImage: "forward.end.fill").font(.system(size: 26, weight: .semibold))
                    }
                    .buttonStyle(SkipIntroStyle())
                    .focused($focus, equals: .skipIntro)
                }
            }
            .padding(.trailing, 86)
            .padding(.bottom, underTransport ? 260 : 110)
        }
    }
}

struct SkipIntroStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Chrome(configuration: configuration) }
    private struct Chrome: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Palette.focusInk : .white)
                .padding(.horizontal, 28).frame(height: 64)
                .background { if focused { Capsule().fill(.white) } else { GlassSurface(shape: Capsule(), dark: true) } }
                .scaleEffect(focused ? 1.06 : 1)
                .animation(Motion.focus, value: focused)
        }
    }
}

/// Hosts the engine's video view. Zoom/aspect/shift are a transform that is
/// identity in Fit (a CA transform on the Metal layer breaks direct scan-out).
struct VideoHost: UIViewRepresentable {
    let engineView: UIView?
    @ObservedObject var vm: PlayerViewModel

    /// What was last applied to the engine view (P7): the gravity and the
    /// transform are set again only when one of these changes, not on every
    /// body pass.
    struct Applied: Equatable {
        var view: ObjectIdentifier
        var zoom: VideoScaling
        var aspect: AspectChoice
        var shift: VerticalShift
        var natural: CGSize
        var bounds: CGSize
    }

    final class Coordinator { var applied: Applied? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ host: UIView, context: Context) {
        // Never reclaim a view the Picture in Picture window is showing: between
        // "will start" and this cover's dismissal an update here would pull it
        // out of the PiP window and leave that window black.
        if let ev = engineView, vm.pipHolds(ev) { return }
        if let ev = engineView, ev.superview !== host {
            host.subviews.forEach { $0.removeFromSuperview() }
            ev.frame = host.bounds
            ev.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(ev)
        } else if engineView == nil {
            host.subviews.forEach { $0.removeFromSuperview() }
        }
        guard let ev = engineView else { context.coordinator.applied = nil; return }
        let natural = vm.videoNaturalSize
        let state = Applied(view: ObjectIdentifier(ev), zoom: vm.zoom, aspect: vm.aspect, shift: vm.shift,
                            natural: natural, bounds: host.bounds.size)
        guard state != context.coordinator.applied else { return }
        context.coordinator.applied = state
        switch vm.zoom {
        case .normal: vm.engine?.setContentMode(.scaleAspectFit)
        case .crop: vm.engine?.setContentMode(.scaleAspectFill)
        case .stretch: vm.engine?.setContentMode(.scaleToFill)
        }
        ev.transform = transform(natural: natural, bounds: host.bounds.size)
    }

    private func transform(natural: CGSize, bounds: CGSize) -> CGAffineTransform {
        guard natural.width > 0, natural.height > 0, bounds.width > 0 else { return .identity }
        var t = CGAffineTransform.identity
        let na = natural.width / natural.height
        let screen = bounds.width / bounds.height
        var shownAspect = na
        if let ar = vm.aspect.ratio, vm.zoom == .normal {
            // Re-shape the fitted picture to the chosen ratio, then re-fit it.
            let sx = ar / na
            let fitted = na >= screen ? CGSize(width: bounds.width, height: bounds.width / na) : CGSize(width: bounds.height * na, height: bounds.height)
            var scaleX = sx, scaleY: CGFloat = 1
            let newW = fitted.width * sx
            if newW > bounds.width { let k = bounds.width / newW; scaleX *= k; scaleY *= k }
            t = t.scaledBy(x: scaleX, y: scaleY)
            shownAspect = ar
        }
        if vm.shift != .none, shownAspect > screen {
            // Park a letterboxed picture against the top or bottom.
            let pictureH = bounds.width / shownAspect
            let bar = (bounds.height - pictureH) / 2
            t = t.translatedBy(x: 0, y: vm.shift == .up ? -bar : bar)
        }
        return t
    }
}

/// Reports every now-playing change (episode advances inside the cover).
@MainActor
enum NowPlayingReporter {
    static func changed(meta: MetaItem, video: MetaVideo?) {
        TopShelfNotifier.contentChanged()
    }
}

private struct AudioFormatOverlay: View {
    let badge: PlaybackBadges.Audio
    /// Pause holds the badge up; first frame and resume give it 15 s.
    let schedule: AudioBadgeSchedule
    @State private var visible = true
    @State private var hasShownTrueHDAtmos = false
    private static let textSize: CGFloat = 50
    /// The logo is sized to the badge text's cap height.
    private static let capHeight = UIFont.systemFont(ofSize: textSize, weight: .semibold).capHeight

    var body: some View {
        content
            .font(.system(size: Self.textSize, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 36)
            .padding(.vertical, 22)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 24))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(badge.text)
            .opacity(visible ? 1 : 0)
            // Top-left as before; the top moves from 58 to 60 to stay inside
            // tvOS's 60 pt top safe-area inset (the leading 90 already clears 80).
            .padding(.leading, 90)
            .padding(.top, 60)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // Once confirmed, keep the timer ID stable even if telemetry drops out.
            // One timer: a new key (Atmos confirmed, pause, resume) cancels the old one.
            .task(id: TimerKey(atmosConfirmed: hasShownTrueHDAtmos || badge.isTrueHDAtmos, schedule: schedule)) {
                if badge.isTrueHDAtmos { hasShownTrueHDAtmos = true }
                visible = true
                guard let hideAfter = schedule.hideAfter else { return }
                do { try await Task.sleep(for: .seconds(hideAfter)) } catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.3)) { visible = false }
            }
    }

    private struct TimerKey: Hashable {
        let atmosConfirmed: Bool
        let schedule: AudioBadgeSchedule
    }

    /// Atmos: the codec, then the Atmos mark in place of the word, then the
    /// layout ("TrueHD [mark] · 5.1.2", "DD+ [mark]"). Anything else: the text.
    @ViewBuilder private var content: some View {
        if badge.isAtmos {
            HStack(spacing: 20) {
                Text(badge.codecText)
                AtmosLogo(height: Self.capHeight)
                if let layout = badge.layoutText { Text("· " + layout) }
            }
        } else {
            Text(badge.text)
        }
    }
}

/// The Atmos logo on the badge: the "DolbyAtmosLogo" image from the asset
/// catalog when the app has one (a single-colour vector, rendered as a white
/// template, aspect ratio kept), otherwise Glass's own `AtmosMark`.
private struct AtmosLogo: View {
    let height: CGFloat
    private static let assetName = "DolbyAtmosLogo"
    private static let hasAsset = UIImage(named: assetName) != nil

    var body: some View {
        if Self.hasAsset {
            Image(Self.assetName)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(height: height)
                .foregroundStyle(.white)
                .accessibilityHidden(true)
        } else {
            AtmosMark(height: height)
        }
    }
}

/// The badge's Atmos mark: Glass's own design, white, built in SwiftUI (no
/// asset): rising height arcs and "ATMOS" in an outlined capsule, sized to
/// the badge's cap height. Not a reproduction of Dolby's logo.
private struct AtmosMark: View {
    let height: CGFloat

    var body: some View {
        HStack(spacing: height * 0.2) {
            HeightArcs()
                .stroke(style: StrokeStyle(lineWidth: height * 0.09, lineCap: .round))
                .frame(width: height * 0.9, height: height * 0.62)
            Text("ATMOS")
                .font(.system(size: height * 0.6, weight: .heavy))
                .tracking(height * 0.08)
        }
        .padding(.horizontal, height * 0.32)
        .frame(height: height)
        .overlay(Capsule().stroke(lineWidth: height * 0.07))
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// Three arcs rising from a point at the bottom centre: sound above you.
private struct HeightArcs: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let base = CGPoint(x: rect.midX, y: rect.maxY)
        let dot = rect.height * 0.12
        p.addEllipse(in: CGRect(x: base.x - dot / 2, y: base.y - dot, width: dot, height: dot))
        for step in 1...3 {
            let r = min(rect.width / 2, rect.height) * CGFloat(step) / 3
            p.move(to: CGPoint(x: base.x - r * cos(.pi / 5), y: base.y - r * sin(.pi / 5)))
            p.addArc(center: base, radius: r, startAngle: .radians(-.pi + .pi / 5),
                     endAngle: .radians(-.pi / 5), clockwise: false)
        }
        return p
    }
}
