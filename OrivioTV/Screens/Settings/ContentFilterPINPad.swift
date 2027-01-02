import SwiftUI
import UIKit
import GlassCore

/// Full-screen tvOS remote-friendly 4-digit PIN entry sheet for Content Filter Settings.
/// Clears any entered digits on dismiss or app backgrounding.
struct ContentFilterPINPad: View {
    enum Mode {
        case create(title: String, detail: String, onCreate: (String) -> Void)
        case verify(title: String, detail: String, onVerified: (String) -> Void, onForgot: (() -> Void)?)
        case change(onChanged: (String, String) -> Void, onForgot: (() -> Void)?)
    }

    let mode: Mode
    let onCancel: () -> Void

    @EnvironmentObject private var contentFilter: ContentFilterStore
    @State private var stage: Stage = .enter
    @State private var digits = ""
    @State private var verifiedCurrentPIN = ""
    @State private var firstNewPIN = ""
    @State private var errorMessage: String?
    @FocusState private var focusedKey: Key?

    private enum Stage {
        case verifyCurrent
        case enter
        case confirm
    }

    private enum Key: Hashable {
        case digit(String)
        case clear
        case delete
        case cancel
        case forgot
    }

    private let rows: [[Key]] = [
        [.digit("1"), .digit("2"), .digit("3")],
        [.digit("4"), .digit("5"), .digit("6")],
        [.digit("7"), .digit("8"), .digit("9")],
        [.clear, .digit("0"), .delete],
    ]

    var body: some View {
        ZStack {
            Color.clear.background { GlassSurface(shape: Rectangle(), dark: true) }.ignoresSafeArea()
            Color.black.opacity(0.55).ignoresSafeArea()

            VStack(spacing: 34) {
                VStack(spacing: 10) {
                    Text(heading).font(.system(size: 44, weight: .bold)).foregroundStyle(.white)
                    Text(subtitle)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(Palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 760)
                }

                // 4 masked PIN indicators
                HStack(spacing: 28) {
                    ForEach(0..<4, id: \.self) { index in
                        let filled = index < digits.count
                        Circle()
                            .fill(filled ? Color.white : Color.white.opacity(0.18))
                            .frame(width: 24, height: 24)
                            .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 2))
                    }
                }
                .padding(.vertical, 8)

                if let message = statusBanner {
                    Text(message)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Palette.destructive)
                        .frame(minHeight: 30)
                } else {
                    Color.clear.frame(height: 30)
                }

                // 3x4 numeric keypad
                VStack(spacing: 16) {
                    ForEach(rows.indices, id: \.self) { r in
                        HStack(spacing: 18) {
                            ForEach(rows[r], id: \.self) { key in
                                keypadButton(for: key)
                            }
                        }
                    }
                }
                .focusSection()

                HStack(spacing: 24) {
                    Button("Cancel", action: cancelAndClear)
                        .buttonStyle(GlassCapsuleStyle(font: TypeStyle.button.font, horizontalPadding: 34, height: 60))
                        .focused($focusedKey, equals: .cancel)

                    if let forgot = forgotAction, stage == .verifyCurrent {
                        Button("Forgot PIN?") {
                            clearDigits()
                            forgot()
                        }
                        .buttonStyle(GlassCapsuleStyle(font: TypeStyle.button.font, horizontalPadding: 34, height: 60))
                        .focused($focusedKey, equals: .forgot)
                    }
                }
                .focusSection()
            }
            .padding(50)
        }
        .onAppear {
            configureInitialStage()
            contentFilter.refreshLockout()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                focusedKey = .digit("1")
            }
        }
        .onDisappear { clearDigits() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            cancelAndClear()
        }
        .onExitCommand(perform: cancelAndClear)
    }

    private func configureInitialStage() {
        switch mode {
        case .create:
            stage = .enter
        case .verify, .change:
            stage = .verifyCurrent
        }
    }

    private var heading: String {
        switch (mode, stage) {
        case (.create(let title, _, _), .enter): return title
        case (.create, .confirm): return "Confirm PIN"
        case (.verify(let title, _, _, _), _): return title
        case (.change, .verifyCurrent): return "Enter Current PIN"
        case (.change, .enter): return "Enter New PIN"
        case (.change, .confirm): return "Confirm New PIN"
        default: return "Content Filter PIN"
        }
    }

    private var subtitle: String {
        switch (mode, stage) {
        case (.create(_, let detail, _), .enter): return detail
        case (.create, .confirm): return "Enter the same 4-digit PIN again to confirm."
        case (.verify(_, let detail, _, _), _): return detail
        case (.change, .verifyCurrent): return "Verify your current 4-digit PIN before setting a new one."
        case (.change, .enter): return "Choose a new 4-digit PIN for this Apple TV."
        case (.change, .confirm): return "Enter the new 4-digit PIN again to confirm."
        default: return ""
        }
    }

    private var forgotAction: (() -> Void)? {
        switch mode {
        case .verify(_, _, _, let onForgot): return onForgot
        case .change(_, let onForgot): return onForgot
        case .create: return nil
        }
    }

    private var statusBanner: String? {
        if stage == .verifyCurrent && contentFilter.isLockedOut {
            let secs = contentFilter.lockoutSecondsRemaining
            let mins = secs / 60
            let rem = secs % 60
            let wait = mins > 0 ? String(format: "%d:%02d", mins, rem) : "\(secs)s"
            return "Too many incorrect attempts. Try again in \(wait)."
        }
        return errorMessage
    }

    @ViewBuilder
    private func keypadButton(for key: Key) -> some View {
        Button { press(key) } label: {
            switch key {
            case .digit(let d):
                Text(d).font(.system(size: 34, weight: .bold).monospacedDigit())
            case .clear:
                Text("Clear").font(.system(size: 22, weight: .semibold))
            case .delete:
                Image(systemName: "delete.left").font(.system(size: 26, weight: .semibold))
            case .cancel, .forgot:
                EmptyView()
            }
        }
        .buttonStyle(PINKeyButtonStyle())
        .focused($focusedKey, equals: key)
    }

    private func press(_ key: Key) {
        if stage == .verifyCurrent && contentFilter.isLockedOut {
            contentFilter.refreshLockout()
            return
        }
        errorMessage = nil
        switch key {
        case .digit(let d):
            guard digits.count < 4 else { return }
            digits.append(d)
            if digits.count == 4 {
                submit(digits)
            }
        case .clear:
            digits = ""
        case .delete:
            if !digits.isEmpty { digits.removeLast() }
        case .cancel, .forgot:
            break
        }
    }

    private func submit(_ entered: String) {
        switch (mode, stage) {
        case (.create, .enter):
            firstNewPIN = entered
            digits = ""
            stage = .confirm
        case (.create(_, _, let onCreate), .confirm):
            if entered == firstNewPIN {
                let pin = entered
                clearDigits()
                onCreate(pin)
            } else {
                firstNewPIN = ""
                digits = ""
                stage = .enter
                errorMessage = "PINs didn't match. Try again."
            }

        case (.verify(_, _, let onVerified, _), .verifyCurrent):
            if contentFilter.verifyPIN(entered) {
                clearDigits()
                onVerified(entered)
            } else {
                digits = ""
                errorMessage = contentFilter.isLockedOut ? nil : "Incorrect PIN."
            }

        case (.change, .verifyCurrent):
            if contentFilter.verifyPIN(entered) {
                verifiedCurrentPIN = entered
                digits = ""
                stage = .enter
            } else {
                digits = ""
                errorMessage = contentFilter.isLockedOut ? nil : "Incorrect PIN."
            }
        case (.change, .enter):
            firstNewPIN = entered
            digits = ""
            stage = .confirm
        case (.change(let onChanged, _), .confirm):
            if entered == firstNewPIN {
                let current = verifiedCurrentPIN
                let next = entered
                clearDigits()
                onChanged(current, next)
            } else {
                firstNewPIN = ""
                digits = ""
                stage = .enter
                errorMessage = "New PINs didn't match. Try again."
            }

        default:
            break
        }
    }

    private func clearDigits() {
        digits = ""
        verifiedCurrentPIN = ""
        firstNewPIN = ""
    }

    private func cancelAndClear() {
        clearDigits()
        onCancel()
    }
}

/// One change waiting for the PIN. `run` gets the verified PIN after the pad has closed.
struct FilterPINRequest: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let run: (String) -> Void
}

/// Asks for the PIN over the page that shows it. Settings mounts only the top page of
/// its stack, so every page that changes something hosts its own gate; state set on a
/// page underneath never presents anything.
private struct FilterPINGate: ViewModifier {
    @Binding var request: FilterPINRequest?
    @State private var verified: (() -> Void)?

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $request, onDismiss: {
            let run = verified
            verified = nil
            run?()
        }) { pending in
            ContentFilterPINPad(
                mode: .verify(
                    title: pending.title,
                    detail: pending.detail,
                    onVerified: { pin in
                        verified = { pending.run(pin) }
                        request = nil
                    },
                    onForgot: nil
                ),
                onCancel: { request = nil }
            )
        }
    }
}

extension View {
    func filterPINGate(_ request: Binding<FilterPINRequest?>) -> some View {
        modifier(FilterPINGate(request: request))
    }
}

private struct PINKeyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Palette.focusInk : .white)
                .frame(width: 140, height: 74)
                .background {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(focused ? Palette.focusFill : Palette.glassSolid)
                }
                .scaleEffect(focused ? 1.07 : 1)
                .animation(Motion.focus, value: focused)
        }
    }
}
