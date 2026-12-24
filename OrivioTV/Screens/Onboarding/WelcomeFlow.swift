import SwiftUI

/// First launch, two steps. The manifest is required; Trakt is optional:
/// 1. the one AIOStreams manifest URL, then
/// 2. Connect Trakt by QR code (device code), started on appear. "Continue to
///    Glass" is always there and finishes without Trakt.
/// Menu/Back does nothing here: it can't dismiss the flow or skip a step. It
/// still closes the "Paste from Phone" sheet back to step 1. A relaunch with a
/// manifest saved but step 2 not finished resumes at step 2. Installs that
/// finished onboarding never see this again (`onboarding.completed.v1`, RootView).
struct WelcomeFlow: View {
    enum Step { case manifest, trakt }

    let onDone: () -> Void
    @EnvironmentObject private var addons: AddonManager
    @EnvironmentObject private var trakt: TraktStore
    @State private var step: Step
    @State private var posters: [String] = []
    @State private var fromPhone = false
    @State private var manifest = ""
    @State private var manifestStatus: String?
    @State private var finished = false
    @StateObject private var traktFlow = DeviceFlow(title: "Connect Trakt")
    @FocusState private var focus: String?

    init(onDone: @escaping () -> Void) {
        self.onDone = onDone
        let saved = AppStores.shared.addons.streamManifestURL ?? ""
        _step = State(initialValue: saved.isEmpty ? .manifest : .trakt)
    }

    var body: some View {
        ZStack {
            Color.clear
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            switch step {
            case .manifest: manifestStep.transition(.opacity)
            case .trakt: traktStep.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { PosterMosaic(posters: posters) }
        .task { await loadPosters() }
        // Swallowed: Menu/Back must not leave onboarding or skip a step.
        .onExitCommand {}
        .fullScreenCover(isPresented: $fromPhone) {
            PhoneInputSheet(title: "AIOStreams", prompt: "Paste your AIOStreams manifest URL.", multiline: false) { text in
                manifest = text
                Task { await saveManifest(text) }
            } onDone: { fromPhone = false }
        }
    }

    // MARK: Step 1: manifest

    private var manifestStep: some View {
        VStack(spacing: 26) {
            stepLabel(1)
            Image(systemName: "link").font(.system(size: 60))
            Text("AIOStreams").font(.system(size: 52, weight: .bold))
            TextField("https://aiostreams.fortheweak.cloud/…/manifest.json", text: $manifest)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(.system(size: 28))
                .frame(maxWidth: 860)
            if let manifestStatus {
                Text(manifestStatus).font(.system(size: 24, weight: .semibold))
            }
            HStack(spacing: 24) {
                Button { fromPhone = true } label: { Label("Paste from Phone", systemImage: "iphone") }
                    .buttonStyle(PrimaryCapsuleStyle(minWidth: 320))
                    .focused($focus, equals: "phone")
                Button("Save") { Task { await saveManifest(manifest) } }
                    .buttonStyle(GlassCapsuleStyle(font: TypeStyle.button.font, horizontalPadding: 40, height: 64))
            }
            .padding(.top, 12)
        }
        .padding(60)
        .frame(width: 1200)
        .background { GlassSurface(shape: RoundedRectangle(cornerRadius: 40, style: .continuous), dark: true) }
        .defaultFocus($focus, "phone")
    }

    private func saveManifest(_ raw: String) async {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A manifest is required: there is nothing to browse or play without one.
        guard !trimmed.isEmpty else { manifestStatus = "Enter your AIOStreams manifest URL."; return }
        switch await addons.setSingleManifest(trimmed) {
        case .success:
            manifestStatus = "Saved"
            fromPhone = false
            // Step 2 only after the manifest is saved; nothing left to do if Trakt is already connected.
            if trakt.isSignedIn { finish() } else { withAnimation(Motion.pageOpen) { step = .trakt } }
        case .failure(let error):
            manifestStatus = error.localizedDescription
        }
    }

    // MARK: Step 2: Trakt

    private var traktStep: some View {
        HStack(alignment: .center, spacing: 70) {
            Group {
                if let url = traktFlow.url, let img = QRCode.image(url) {
                    Image(uiImage: img).interpolation(.none).resizable()
                } else if traktFlow.failed {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 110)).foregroundStyle(.black.opacity(0.6))
                } else {
                    ProgressView().tint(.black)
                }
            }
            .frame(width: 340, height: 340)
            .padding(26)
            .background(RoundedRectangle(cornerRadius: 32, style: .continuous).fill(.white))
            VStack(alignment: .leading, spacing: 20) {
                stepLabel(2)
                Text("Connect Trakt").font(.system(size: 52, weight: .bold))
                Text("Glass keeps your watch history, Continue Watching and watchlist in step with Trakt.")
                    .textStyle(.body, color: Palette.textSecondary)
                if let url = traktFlow.url {
                    Text("Scan the code, or go to").textStyle(.body, color: Palette.textSecondary)
                    Text(url).font(.system(size: 36, weight: .semibold))
                }
                if let code = traktFlow.code {
                    Text("and enter").textStyle(.body, color: Palette.textSecondary)
                    Text(code).font(.system(size: 76, weight: .bold, design: .monospaced)).tracking(8)
                }
                HStack(spacing: 14) {
                    if !traktFlow.failed { ProgressView() }
                    Text(traktFlow.status).textStyle(.meta)
                }
                .padding(.top, 6)
                HStack(spacing: 24) {
                    if traktFlow.failed, TraktService.isConfigured {
                        Button("Get New Code") { startTrakt() }
                            .buttonStyle(PrimaryCapsuleStyle(minWidth: 320))
                    }
                    // Outside any condition, so it keeps focus as the code arrives or fails.
                    Button("Continue to Glass") { finish() }
                        .buttonStyle(PrimaryCapsuleStyle(minWidth: 320))
                        .focused($focus, equals: "skip")
                }
                .padding(.top, 12)
            }
            .frame(maxWidth: 780, alignment: .leading)
        }
        .padding(60)
        .background { GlassSurface(shape: RoundedRectangle(cornerRadius: 40, style: .continuous), dark: true) }
        // The button holds focus while the code waits, so Menu reaches
        // `onExitCommand` above instead of sending the app to the Home screen.
        // The step itself must not be focusable: it would take the button's focus.
        .defaultFocus($focus, "skip")
        .onAppear {
            if trakt.isSignedIn { finish() } else { startTrakt() }
        }
        .onDisappear { traktFlow.cancel() }
    }

    private func startTrakt() {
        traktFlow.cancel()
        // Before "Get New Code" goes away, so focus is never lost.
        focus = "skip"
        let flow = traktFlow
        guard TraktService.isConfigured else {
            flow.url = nil
            flow.code = nil
            flow.status = TraktConnect.notConfiguredMessage
            flow.failed = true
            return
        }
        flow.task = Task { @MainActor in
            do {
                try await TraktConnect.run(flow, trakt: trakt)
                ToastCenter.shared.show("Trakt connected")
                finish()
            } catch {
                // A cancelled attempt (a new code, leaving the step) shows nothing.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                flow.status = error.localizedDescription
                flow.failed = true
            }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        traktFlow.cancel()
        onDone()
    }

    private func stepLabel(_ n: Int) -> some View {
        Text("STEP \(n) OF 2").font(.system(size: 22, weight: .semibold)).tracking(2)
            .foregroundStyle(Palette.textSecondary)
    }

    private func loadPosters() async {
        guard posters.isEmpty, let cinemeta = addons.enabled.first(where: \.isCinemeta) ?? addons.enabled.first else { return }
        var urls: [String] = []
        for type in ["movie", "series"] {
            let items = (try? await AddonClient.catalog(cinemeta, type: type, id: "top")) ?? []
            urls += items.compactMap(\.poster).prefix(24)
        }
        posters = urls.shuffled()
    }
}

/// Apple's bundle-banner mosaic: posters drifting slowly on a diagonal.
private struct PosterMosaic: View {
    let posters: [String]
    @State private var drift = false

    var body: some View {
        let columns = 9
        let w: CGFloat = 230, h: CGFloat = 345, gap: CGFloat = 26
        ZStack {
            Color.black
            if !posters.isEmpty {
                VStack(spacing: gap) {
                    ForEach(0..<5, id: \.self) { row in
                        HStack(spacing: gap) {
                            ForEach(0..<columns, id: \.self) { col in
                                let url = posters[(row * columns + col) % posters.count]
                                RemoteImage(url: url, maxPixel: PerformanceProfile.isConstrained ? 260 : ImageSize.poster)
                                    .frame(width: w, height: h)
                                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                        }
                        .offset(x: row.isMultiple(of: 2) ? 0 : (w + gap) / 2)
                    }
                }
                .rotationEffect(.degrees(-12))
                .offset(x: drift ? -260 : 60, y: drift ? -200 : 40)
                .onAppear {
                    guard !PerformanceProfile.reduceMotion, !PerformanceProfile.isConstrained else { return }
                    withAnimation(.linear(duration: 60).repeatForever(autoreverses: true)) { drift = true }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
