import SwiftUI

/// First launch: the one AIOStreams manifest URL. Accounts are never
/// configured in this build, so there is no welcome or sign-in step.
struct WelcomeFlow: View {
    let onDone: () -> Void
    @EnvironmentObject private var addons: AddonManager
    @State private var posters: [String] = []
    @State private var fromPhone = false
    @State private var manifest = ""
    @State private var manifestStatus: String?
    @FocusState private var focus: String?

    var body: some View {
        ZStack {
            Color.clear
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            manifestStep
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { PosterMosaic(posters: posters) }
        .task { await loadPosters() }
        .fullScreenCover(isPresented: $fromPhone) {
            PhoneInputSheet(title: "AIOStreams", prompt: "Paste your AIOStreams manifest URL.", multiline: false) { text in
                manifest = text
                Task { await saveManifest(text) }
            } onDone: { fromPhone = false }
        }
    }

    // MARK: Manifest

    private var manifestStep: some View {
        VStack(spacing: 26) {
            Image(systemName: "link").font(.system(size: 60))
            Text("AIOStreams").font(.system(size: 52, weight: .bold))
            Text("Paste one manifest URL. Glass uses it for catalogs and streams. OpenSubtitles stays on for English subtitles. You can point this at a LAN or Tailscale address later in Settings.")
                .textStyle(.body, color: Palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 900)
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
                Button("Skip") { onDone() }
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
        guard !trimmed.isEmpty else { onDone(); return }
        switch await addons.setSingleManifest(trimmed) {
        case .success:
            manifestStatus = "Saved"
            fromPhone = false
            onDone()
        case .failure(let error):
            manifestStatus = error.localizedDescription
        }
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
