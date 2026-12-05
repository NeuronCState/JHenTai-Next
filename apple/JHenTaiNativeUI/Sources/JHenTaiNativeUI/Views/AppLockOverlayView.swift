import LocalAuthentication
import SwiftUI

/// Native biometric / passcode lock screen powered by `LocalAuthentication` (Face ID / Touch ID).
@available(iOS 26.0, macOS 26.0, *)
public struct AppLockOverlayView: View {
    public let l10n: JHL10n
    public let onUnlocked: @MainActor () -> Void

    @State private var authError: String?
    @State private var isAuthenticating = false

    public init(l10n: JHL10n = JHL10n(), onUnlocked: @escaping @MainActor () -> Void) {
        self.l10n = l10n
        self.onUnlocked = onUnlocked
    }

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(.tint)

                Text(l10n.t("appLocked"))
                    .font(.title2.weight(.semibold))

                Text(l10n.t("appLockedHint"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)

                if let authError {
                    Text(authError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }

                Button {
                    Task { await authenticate() }
                } label: {
                    Label(isAuthenticating ? l10n.t("authenticating") : l10n.t("unlock"), systemImage: "faceid")
                        .font(.headline)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                }
                .disabled(isAuthenticating)
                .jhGlassCapsule(interactive: true)
            }
            .padding(32)
            .jhGlassCard(cornerRadius: 28)
            .padding(24)
        }
        .task {
            await authenticate()
        }
    }

    @MainActor
    private func authenticate() async {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        let context = LAContext()
        var error: NSError?
        let policy: LAPolicy = .deviceOwnerAuthentication

        guard context.canEvaluatePolicy(policy, error: &error) else {
            authError = error?.localizedDescription ?? "Biometric authentication is unavailable."
            return
        }

        do {
            let success = try await context.evaluatePolicy(
                policy,
                localizedReason: "Unlock JHenTai-Next"
            )
            if success {
                onUnlocked()
            }
        } catch {
            authError = error.localizedDescription
        }
    }
}
