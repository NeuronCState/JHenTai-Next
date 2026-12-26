import CryptoKit
import Foundation
import LocalAuthentication
import SwiftUI

/// App-lock policy shared by the overlay and unit tests.
///
/// Device passcode (`deviceOwnerAuthentication`) is never a substitute for the app PIN.
public struct AppLockPolicy: Sendable, Equatable {
    public var enablePasswordAuth: Bool
    public var enableBiometricAuth: Bool
    public var supportBiometricAuth: Bool
    public var encryptedPassword: String

    public init(
        enablePasswordAuth: Bool = false,
        enableBiometricAuth: Bool = false,
        supportBiometricAuth: Bool = false,
        encryptedPassword: String = ""
    ) {
        self.enablePasswordAuth = enablePasswordAuth
        self.enableBiometricAuth = enableBiometricAuth
        self.supportBiometricAuth = supportBiometricAuth
        self.encryptedPassword = encryptedPassword
    }

    public var offersPassword: Bool {
        enablePasswordAuth && !encryptedPassword.isEmpty
    }

    public var offersBiometric: Bool {
        enableBiometricAuth && supportBiometricAuth
    }

    /// A lock is only enforceable when at least one unlock method is actually
    /// available. This prevents a stale/imported `enablePasswordAuth=true`
    /// without a hash (or biometric flag on unsupported hardware) from locking
    /// the user out with no way to authenticate.
    public var lockEnabled: Bool {
        offersPassword || offersBiometric
    }
}

/// MD5 hex of a 4-character PIN, matching Dart `md5.convert(utf8.encode(key)).toString()`.
public enum AppLockPin {
    public static func md5Hex(_ text: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func unlocks(pin: String, encryptedPassword: String) -> Bool {
        // Flutter's Pinput only limits length, so existing PINs may contain
        // characters other than digits. Do not reject them in the native UI.
        guard pin.count == 4 else { return false }
        let expected = encryptedPassword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !expected.isEmpty else { return false }
        return md5Hex(pin) == expected
    }
}

public enum AppLockPresentation {
    /// Sheets stay interactive above a root ZStack overlay, so they must not be presented while locked.
    public static func shouldPresentSheet(isLocked: Bool, sourcePresented: Bool) -> Bool {
        !isLocked && sourcePresented
    }

    /// With an app password configured, biometrics must never fall back to the
    /// device passcode (that would bypass the app PIN). Biometric-only users
    /// have no app secret to protect, so the normal device-auth fallback is
    /// still available to avoid an unrecoverable lock screen.
    /// Visible binding value while locked is always false, and the stored flag is cleared.
    public static func gatedBool(isLocked: Bool, source: Bool) -> Bool {
        !isLocked && source
    }

    public static func storedBool(isLocked: Bool, proposed: Bool) -> Bool {
        isLocked ? false : proposed
    }

    public static func storedOptional<T>(isLocked: Bool, proposed: T?) -> T? {
        isLocked ? nil : proposed
    }

    public static func authenticationPolicy(
        enableBiometricAuth: Bool,
        hasAppPassword: Bool = true
    ) -> LAPolicy? {
        guard enableBiometricAuth else { return nil }
        return hasAppPassword ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
    }
}

/// Native app lock: 4-digit PIN (MD5) and/or biometrics. Device passcode never unlocks an app-password lock.
@available(iOS 26.0, macOS 26.0, *)
public struct AppLockOverlayView: View {
    public let l10n: JHL10n
    public let onUnlocked: @MainActor () -> Void
    private let refreshPolicy: (@MainActor () async -> AppLockPolicy)?

    @State private var passwordEnabled: Bool
    @State private var biometricEnabled: Bool
    @State private var passwordHash: String
    @State private var pin = ""
    @State private var authError: String?
    @State private var isAuthenticating = false
    @State private var didRetrySystemCancel = false
    @FocusState private var isPinFocused: Bool

    public init(
        l10n: JHL10n = JHL10n(),
        policy: AppLockPolicy = AppLockPolicy(),
        refreshPolicy: (@MainActor () async -> AppLockPolicy)? = nil,
        onUnlocked: @escaping @MainActor () -> Void
    ) {
        self.l10n = l10n
        self.refreshPolicy = refreshPolicy
        self.onUnlocked = onUnlocked
        _passwordEnabled = State(initialValue: policy.offersPassword)
        _biometricEnabled = State(initialValue: policy.offersBiometric)
        _passwordHash = State(initialValue: policy.encryptedPassword)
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

                Text(hint)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)

                if passwordEnabled {
                    SecureField(l10n.t("password"), text: $pin)
                        .textContentType(.password)
                        .focused($isPinFocused)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 180)
                        .onChange(of: pin) { _, newValue in
                            let limited = String(newValue.prefix(4))
                            if limited != newValue {
                                pin = limited
                                return
                            }
                            if limited.count == 4 {
                                submitPin()
                            }
                        }
                    Button(l10n.t("unlock")) {
                        submitPin()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pin.count != 4)
                }

                if biometricEnabled {
                    Button {
                        Task { await authenticateBiometric() }
                    } label: {
                        Label(isAuthenticating ? l10n.t("authenticating") : l10n.t("unlock"), systemImage: "faceid")
                            .font(.headline)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                    }
                    .disabled(isAuthenticating)
                    .jhGlassCapsule(interactive: true)
                }

                if let authError {
                    Text(authError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
            }
            .padding(32)
            .jhGlassCard(cornerRadius: 28)
            .padding(24)
        }
        .task {
            if let refreshPolicy {
                let policy = await refreshPolicy()
                passwordEnabled = policy.offersPassword
                biometricEnabled = policy.offersBiometric
                passwordHash = policy.encryptedPassword
            }
            #if os(macOS)
            // Typing must reach the PIN field, not the view behind the lock.
            isPinFocused = passwordEnabled
            #endif
            if biometricEnabled {
                await authenticateBiometric()
            }
        }
    }

    private var hint: String {
        if passwordEnabled && biometricEnabled {
            switch l10n.language {
            case .zhHans: return "输入 4 位应用密码，或使用面容 ID / 触控 ID。"
            case .zhHant: return "輸入 4 位應用程式密碼，或使用 Face ID / Touch ID。"
            default: return "Enter the 4-digit app password, or use Face ID / Touch ID."
            }
        }
        if passwordEnabled {
            switch l10n.language {
            case .zhHans: return "输入 4 位应用密码。"
            case .zhHant: return "輸入 4 位應用程式密碼。"
            default: return "Enter the 4-digit app password."
            }
        }
        if biometricEnabled {
            return l10n.t("appLockedHint")
        }
        switch l10n.language {
        case .zhHans: return "应用锁已开启，但没有可用的解锁方式。"
        case .zhHant: return "應用程式鎖已開啟，但沒有可用的解鎖方式。"
        default: return "App lock is on, but no unlock method is available."
        }
    }

    private func submitPin() {
        guard AppLockPin.unlocks(pin: pin, encryptedPassword: passwordHash) else {
            pin = ""
            switch l10n.language {
            case .zhHans: authError = "密码不正确"
            case .zhHant: authError = "密碼不正確"
            default: authError = "Incorrect password"
            }
            return
        }
        onUnlocked()
    }

    @MainActor
    private func authenticateBiometric(allowSystemCancelRetry: Bool = true) async {
        guard biometricEnabled, !isAuthenticating else { return }
        guard let policy = AppLockPresentation.authenticationPolicy(
            enableBiometricAuth: true,
            hasAppPassword: passwordEnabled
        ) else { return }
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        let context = LAContext()
        var error: NSError?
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
        } catch let laError as LAError where laError.code == .systemCancel && allowSystemCancelRetry && !didRetrySystemCancel {
            didRetrySystemCancel = true
            isAuthenticating = false
            await authenticateBiometric(allowSystemCancelRetry: false)
        } catch {
            authError = error.localizedDescription
        }
    }
}

extension Binding where Value == Bool {
    /// A presentation binding that refuses to present while the app lock is active.
    /// Locking also clears the underlying flag so the sheet cannot reappear on unlock.
    func gated(by isLocked: Bool) -> Binding<Bool> {
        Binding(
            get: {
                let visible = AppLockPresentation.gatedBool(isLocked: isLocked, source: wrappedValue)
                if isLocked, wrappedValue {
                    wrappedValue = false
                }
                return visible
            },
            set: { newValue in
                wrappedValue = AppLockPresentation.storedBool(isLocked: isLocked, proposed: newValue)
            }
        )
    }
}

extension Binding {
    /// Item-based presentation binding gated by the app lock.
    /// Locking clears the underlying item so it is not presented again after unlock.
    func gated<Wrapped>(by isLocked: Bool) -> Binding<Wrapped?> where Value == Wrapped? {
        Binding<Wrapped?>(
            get: {
                if isLocked {
                    if wrappedValue != nil { wrappedValue = nil }
                    return nil
                }
                return wrappedValue
            },
            set: { newValue in
                wrappedValue = AppLockPresentation.storedOptional(isLocked: isLocked, proposed: newValue)
            }
        )
    }
}
