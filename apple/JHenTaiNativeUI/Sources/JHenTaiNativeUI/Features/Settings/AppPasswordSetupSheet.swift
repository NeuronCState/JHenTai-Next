import SwiftUI

/// Creates the app's 4-character PIN before `enablePasswordAuth` is switched on.
///
/// The Flutter security page runs `EHAppPasswordSettingDialog` before enabling
/// the switch. SwiftUI had no equivalent, so enabling the switch without a
/// stored hash could produce an un-unlockable app lock screen.
@available(iOS 26.0, macOS 26.0, *)
struct AppPasswordSetupSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    /// The initial "enable password lock" flow must also flip the switch;
    /// "Change App Password" must only replace the hash.
    let alsoEnablePasswordAuth: Bool
    let onSaved: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var confirmation = ""
    @State private var errorMessage: String?
    @State private var isSaving = false

    private var l10n: JHL10n { client.l10n }

    private var matches: Bool {
        pin == confirmation && pin.count == 4
    }

    init(
        client: JHenTaiBridgeClient,
        alsoEnablePasswordAuth: Bool = true,
        onSaved: @escaping (String) -> Void
    ) {
        self._client = ObservedObject(wrappedValue: client)
        self.alsoEnablePasswordAuth = alsoEnablePasswordAuth
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            JHSettingsForm {
                Section {
                    SecureField(l10n.t("password"), text: $pin)
                        .textContentType(.newPassword)
                        .jhPinInput()
                        .onChange(of: pin) { _, newValue in
                            let limited = String(newValue.prefix(4))
                            if limited != newValue {
                                pin = limited
                            }
                            errorMessage = nil
                        }
                    SecureField(l10n.t("confirmPasswordHint"), text: $confirmation)
                        .textContentType(.newPassword)
                        .jhPinInput()
                        .onChange(of: confirmation) { _, newValue in
                            let limited = String(newValue.prefix(4))
                            if limited != newValue {
                                confirmation = limited
                            }
                            errorMessage = nil
                        }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text(confirmation.count == 4 && pin != confirmation
                         ? l10n.t("passwordNotMatchHint")
                         : l10n.t("setPasswordHint"))
                }
            }
            .navigationTitle(l10n.t("enablePasswordAuth"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("save")) {
                        Task { await save() }
                    }
                    .disabled(pin.count != 4 || confirmation.count != 4 || isSaving)
                }
            }
        }
        .jhSettingsSheet()
    }

    @MainActor
    private func save() async {
        guard matches else {
            errorMessage = l10n.t("passwordNotMatchHint")
            return
        }
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            // Dart hashes the raw PIN in securitySetting.savePassword().
            var values: [String: JSONValue] = ["password": .string(pin)]
            if alsoEnablePasswordAuth {
                values["enablePasswordAuth"] = .bool(true)
            }
            _ = try await client.updateDetailedSettingsSection(
                "security",
                values: values
            )
            onSaved(AppLockPin.md5Hex(pin))
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
