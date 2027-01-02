import SwiftUI
import GlassCore

/// Settings → Content Filter.
/// All filter controls, swearing level selection, PIN management, forgotten-PIN
/// phone recovery, and scene list management live exclusively in this Settings menu.
struct ContentFilterSettingsPage: View {
    @EnvironmentObject private var contentFilter: ContentFilterStore
    @EnvironmentObject private var sceneFilters: SceneFilterStore
    @EnvironmentObject private var nav: SettingsNav
    @ObservedObject private var account = OrivioAccount.shared
    @Environment(\.theme) private var theme

    @State private var pinSheet: PINSheet?
    @State private var showPhoneReset = false
    /// Set while a cover closes; the next one opens from its `onDismiss`.
    @State private var forgotPIN = false
    @State private var verifiedOwner: (id: String, email: String?)?

    private enum PINSheet: Identifiable {
        case firstEnable
        case toggle(targetOn: Bool)
        case changePIN
        case resetNewPIN(verifiedUserID: String, verifiedEmail: String?)

        var id: String {
            switch self {
            case .firstEnable: return "firstEnable"
            case .toggle(let on): return "toggle:\(on)"
            case .changePIN: return "changePIN"
            case .resetNewPIN(let uid, _): return "resetNewPIN:\(uid)"
            }
        }
    }

    var body: some View {
        SettingsGroup(header: "Content Filter", footer: mainFooter) {
            SettingsRow(
                label: "Content Filter",
                value: contentFilter.isEnabled ? "On" : "Off",
                valueColor: contentFilter.isEnabled ? (theme.isSystemWhite ? .white : theme.accent) : nil
            ) {
                guard !contentFilter.keychainUnreadable else {
                    ToastCenter.shared.show("Filter settings can't be changed right now", systemImage: "exclamationmark.triangle")
                    return
                }
                if !contentFilter.hasPIN {
                    pinSheet = .firstEnable
                } else {
                    pinSheet = .toggle(targetOn: !contentFilter.isEnabled)
                }
            }

            if contentFilter.isEnabled {
                SettingsRow(
                    label: "Swearing level",
                    value: contentFilter.level.label,
                    chevron: true
                ) {
                    nav.push("Swearing level") {
                        SwearingLevelPickerPage()
                    }
                }

                SettingsRow(label: "Change PIN", chevron: true) {
                    pinSheet = .changePIN
                }

                SettingsRow(
                    label: "Scene lists",
                    value: sceneFilters.lists.isEmpty ? "None" : "\(sceneFilters.lists.count)",
                    chevron: true
                ) {
                    nav.push("Scene lists") {
                        SceneFilterSettingsPage()
                    }
                }
            }

            if contentFilter.hasPIN {
                SettingsRow(label: "Forgot PIN?", detail: "Verify your Glass account on your phone to set a new PIN", chevron: true) {
                    startForgottenPINReset()
                }
            }
        }
        .fullScreenCover(item: $pinSheet, onDismiss: {
            guard forgotPIN else { return }
            forgotPIN = false
            startForgottenPINReset()
        }) { sheet in
            switch sheet {
            case .firstEnable:
                ContentFilterPINPad(
                    mode: .create(
                        title: "Create Content Filter PIN",
                        detail: account.isSignedIn
                            ? "Required to change filter settings on this Apple TV. Never required to watch."
                            : "Required to change filter settings on this Apple TV. Never required to watch. Sign in to your Glass account first if you want to be able to reset a forgotten PIN."
                    ) { pin in
                        pinSheet = nil
                        if contentFilter.enableFirstTime(pin: pin) {
                            ToastCenter.shared.show("Content Filter enabled")
                        } else {
                            ToastCenter.shared.show("Couldn't save PIN to Keychain", systemImage: "exclamationmark.triangle")
                        }
                    },
                    onCancel: { pinSheet = nil }
                )

            case .toggle(let targetOn):
                ContentFilterPINPad(
                    mode: .verify(
                        title: targetOn ? "Turn Content Filter On" : "Turn Content Filter Off",
                        detail: "Enter your 4-digit Content Filter PIN.",
                        onVerified: { pin in
                            pinSheet = nil
                            if contentFilter.setEnabled(targetOn, pin: pin) {
                                ToastCenter.shared.show(targetOn ? "Content Filter on" : "Content Filter off")
                            }
                        },
                        onForgot: {
                            forgotPIN = true
                            pinSheet = nil
                        }
                    ),
                    onCancel: { pinSheet = nil }
                )

            case .changePIN:
                ContentFilterPINPad(
                    mode: .change(
                        onChanged: { currentPIN, newPIN in
                            pinSheet = nil
                            if contentFilter.changePIN(currentPIN: currentPIN, newPIN: newPIN) {
                                ToastCenter.shared.show("PIN updated")
                            } else {
                                ToastCenter.shared.show("Couldn't update PIN", systemImage: "exclamationmark.triangle")
                            }
                        },
                        onForgot: {
                            forgotPIN = true
                            pinSheet = nil
                        }
                    ),
                    onCancel: { pinSheet = nil }
                )

            case .resetNewPIN(let verifiedUserID, let verifiedEmail):
                ContentFilterPINPad(
                    mode: .create(
                        title: "Set New PIN",
                        detail: "Account verified. Choose a new 4-digit Content Filter PIN."
                    ) { newPIN in
                        pinSheet = nil
                        if contentFilter.resetPINAfterAccountVerification(
                            verifiedAccountID: verifiedUserID,
                            verifiedEmail: verifiedEmail,
                            newPIN: newPIN
                        ) {
                            ToastCenter.shared.show("Content Filter PIN reset")
                        } else {
                            ToastCenter.shared.show("Account didn't match PIN owner", systemImage: "exclamationmark.triangle")
                        }
                    },
                    onCancel: { pinSheet = nil }
                )
            }
        }
        .fullScreenCover(isPresented: $showPhoneReset, onDismiss: {
            guard let owner = verifiedOwner else { return }
            verifiedOwner = nil
            pinSheet = .resetNewPIN(verifiedUserID: owner.id, verifiedEmail: owner.email)
        }) {
            AccountPINResetSheet(
                expectedUserID: contentFilter.ownerAccountID ?? "",
                onVerified: { userID, email in
                    verifiedOwner = (id: userID, email: email)
                    showPhoneReset = false
                },
                onCancel: { showPhoneReset = false }
            )
        }
        .onAppear {
            if contentFilter.keychainUnreadable { contentFilter.reload() }
        }
    }

    private var mainFooter: String {
        if contentFilter.recordMissing {
            return "The saved PIN is no longer on this Apple TV, so the filter stays on and locked. Use Forgot PIN? to set a new one."
        }
        if contentFilter.keychainUnreadable {
            return "The device Keychain record for Content Filter couldn't be read. Settings changes are locked until it is readable."
        }
        if contentFilter.isEnabled {
            return "Swearing filtering needs English text subtitles. Nudity skipping needs a matching scene list for the release. Picture in Picture is disabled while the filter is on. These settings and your PIN stay on this Apple TV only."
        }
        return "Filter settings and PIN stay on this Apple TV only and never sync across devices or appear in backups."
    }

    private func startForgottenPINReset() {
        guard !contentFilter.keychainUnreadable || contentFilter.recordMissing else {
            ToastCenter.shared.show("Keychain is unavailable right now", systemImage: "exclamationmark.triangle")
            return
        }
        guard account.isSignedIn else {
            ToastCenter.shared.show("Sign in to your Glass account in Settings → Account first", systemImage: "person.crop.circle.badge.exclamationmark")
            return
        }
        guard account.isConfigured else {
            ToastCenter.shared.show("Glass account verification isn't configured in this build", systemImage: "exclamationmark.triangle")
            return
        }
        guard contentFilter.ownerAccountID != nil else {
            ToastCenter.shared.show("No account was signed in when this PIN was created", systemImage: "exclamationmark.triangle")
            return
        }
        guard contentFilter.canRecoverWithSignedInAccount else {
            ToastCenter.shared.show("Sign in with the same Glass account that created this PIN", systemImage: "exclamationmark.triangle")
            return
        }
        showPhoneReset = true
    }
}

private struct SwearingLevelPickerPage: View {
    @EnvironmentObject private var contentFilter: ContentFilterStore
    @EnvironmentObject private var nav: SettingsNav
    @State private var pinRequest: FilterPINRequest?
    @FocusState private var focused: ProfanityLevel?

    var body: some View {
        SettingsGroup(footer: "Changing the swearing level requires your Content Filter PIN.") {
            ForEach(ProfanityLevel.allCases) { level in
                Button { pick(level) } label: {
                    HStack(spacing: 18) {
                        Text(level.label).font(.system(size: 26, weight: .semibold))
                        Spacer()
                        if level == contentFilter.level {
                            Image(systemName: "checkmark").font(.system(size: 24, weight: .bold))
                        }
                    }
                }
                .buttonStyle(SettingsRowStyle())
                .focused($focused, equals: level)
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { focused = contentFilter.level }
        }
        .filterPINGate($pinRequest)
    }

    private func pick(_ level: ProfanityLevel) {
        guard level != contentFilter.level else {
            nav.pop()
            return
        }
        guard !contentFilter.keychainUnreadable else {
            ToastCenter.shared.show("Filter settings can't be changed right now", systemImage: "exclamationmark.triangle")
            return
        }
        pinRequest = FilterPINRequest(
            title: "Change Swearing Level",
            detail: "Enter your PIN to switch to \"\(level.label)\"."
        ) { pin in
            guard contentFilter.setLevel(level, pin: pin) else {
                ToastCenter.shared.show("Couldn't save the swearing level", systemImage: "exclamationmark.triangle")
                return
            }
            nav.pop()
            ToastCenter.shared.show("Swearing level updated")
        }
    }
}

/// Phone QR account verification flow for forgotten PIN recovery.
private struct AccountPINResetSheet: View {
    let expectedUserID: String
    let onVerified: (String, String?) -> Void
    let onCancel: () -> Void

    @State private var url: String?
    @State private var code: String?
    @State private var status = "Starting verification…"
    @State private var task: Task<Void, Never>?

    var body: some View {
        SignInSheet(
            title: "Reset Content Filter PIN",
            url: url,
            code: code,
            status: status,
            onCancel: {
                task?.cancel()
                onCancel()
            }
        )
        .onAppear { begin() }
        .onDisappear { task?.cancel() }
    }

    private func begin() {
        task?.cancel()
        task = Task { @MainActor in
            do {
                let session = try await OrivioAccount.shared.startOwnerVerificationSession()
                guard !Task.isCancelled else { return }
                url = session.webURL
                code = session.code
                status = session.status
                var failures = 0
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(session.pollInterval) * 1_000_000_000)
                    guard !Task.isCancelled else { return }
                    do {
                        let poll = try await OrivioAccount.shared.pollOwnerVerification(session)
                        failures = 0
                        switch poll {
                        case "approved":
                            status = "Verifying account…"
                            let identity = try await OrivioAccount.shared.completeOwnerVerification(session)
                            guard !Task.isCancelled else { return }
                            if identity.userID == expectedUserID {
                                onVerified(identity.userID, identity.email)
                                return
                            } else {
                                status = "Approved with a different account. Use the account that created this PIN."
                                return
                            }
                        case "expired", "used", "cancelled":
                            status = "Verification code \(poll). Close and try again."
                            return
                        default:
                            status = "Waiting for approval on your phone…"
                        }
                    } catch {
                        failures += 1
                        status = "Trouble reaching server — retrying…"
                        if failures >= 5 {
                            status = error.localizedDescription
                            return
                        }
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                status = error.localizedDescription
            }
        }
    }
}
