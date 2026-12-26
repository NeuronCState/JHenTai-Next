import SwiftUI

enum LanSyncPermission: String, CaseIterable, Identifiable, Sendable {
    case downloads, imageCache, translationResults, translationCompute, ocrCompute
    case loginState, applicationHistory, applicationSettings
    case superResolutionCompute, modelManagement

    var id: String { rawValue }
    var titleKey: String { "lanPerm" + rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    static func selection(from saved: [String]?) -> Set<Self> {
        guard let saved else { return [.downloads, .imageCache, .applicationHistory, .superResolutionCompute] }
        var result = Set(saved.compactMap(Self.init(rawValue:)))
        if saved.contains("readProgress") { result.insert(.applicationHistory) }
        if saved.contains("compute") { result.formUnion([.translationCompute, .ocrCompute]) }
        return result
    }

    static func keys(for selection: Set<Self>) -> [String] {
        allCases.filter { selection.contains($0) }.map(\.rawValue)
    }
}

/// iOS 26 native connection review. Merely opening or cancelling this sheet
/// does not change grants or start a pairing request.
@available(iOS 26.0, macOS 26.0, *)
struct LanSyncOptionsSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let peer: LanPeerDTO?
    let request: LanPairingRequestDTO?
    let onConnected: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<LanSyncPermission>
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var acceptLegacy = false

    private var needsLegacyConsent: Bool { request?.isLegacy == true && !acceptLegacy }

    init(client: JHenTaiBridgeClient, peer: LanPeerDTO, savedPermissions: [String]?, onConnected: @escaping ([String]) -> Void) {
        self.client = client
        self.peer = peer
        self.request = nil
        self.onConnected = onConnected
        _selection = State(initialValue: LanSyncPermission.selection(from: savedPermissions))
    }

    init(client: JHenTaiBridgeClient, request: LanPairingRequestDTO, onConnected: @escaping ([String]) -> Void) {
        self.client = client
        self.peer = nil
        self.request = request
        self.onConnected = onConnected
        // A request lists available capabilities, not the user's consent.
        _selection = State(initialValue: LanSyncPermission.selection(from: nil))
    }

    var body: some View {
        NavigationStack {
            JHSettingsForm {
                Section {
                    Label(peer?.name ?? request?.deviceName ?? "", systemImage: "desktopcomputer")
                    Text(peer.map { "\($0.host):\($0.port)" } ?? request?.host ?? "")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let code = request?.formattedCode {
                    Section {
                        Text(code)
                            .font(.largeTitle.monospacedDigit().weight(.semibold))
                            .frame(maxWidth: .infinity)
                    } header: {
                        Text(client.t("lanPairingCodeTitle"))
                    } footer: {
                        Text(client.t("lanPairingCodeHint"))
                    }
                }
                if request?.isLegacy == true {
                    Section {
                        Toggle(client.t("lanLegacyPairingContinue"), isOn: $acceptLegacy)
                    } footer: {
                        Text(client.t("lanLegacyPairingWarning")).foregroundStyle(.red)
                    }
                }
                Section {
                    ForEach(LanSyncPermission.allCases) { permission in
                        Toggle(client.t(permission.titleKey), isOn: Binding(
                            get: { selection.contains(permission) },
                            set: { enabled in
                                if enabled { selection.insert(permission) }
                                else { selection.remove(permission) }
                            }
                        ))
                    }
                } header: {
                    Text(client.t("lanSyncOptionsTitle"))
                } footer: {
                    Text(client.t("lanSyncOptionsHint"))
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .disabled(isSubmitting)
            .navigationTitle(client.t("lanSyncOptionsTitle"))
            .navigationBarTitleDisplayModeForSyncSheet()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(client.t(request == nil ? "cancel" : "lanDecline")) {
                        Task { await cancel() }
                    }
                    .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(client.t("lanConnectSelected")) { Task { await connect() } }
                        .disabled(selection.isEmpty || isSubmitting || needsLegacyConsent)
                }
            }
            .overlay { if isSubmitting { ProgressView() } }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isSubmitting)
        .modifier(LanOutgoingPairingAlert(client: client))
    }

    private func cancel() async {
        guard let request else { dismiss(); return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let response = try await client.respondLanPairingRequest(requestId: request.requestId, approve: false)
            if response.ok { onConnected([]); dismiss() }
        } catch {
            errorMessage = error.localizedDescription
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func connect() async {
        guard !selection.isEmpty, !isSubmitting, !needsLegacyConsent else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        let permissions = LanSyncPermission.keys(for: selection)
        do {
            if let request {
                let result = try await client.respondLanPairingRequest(requestId: request.requestId, approve: true, permissions: permissions, reviewSyncOptions: true, acceptInsecureLegacy: request.isLegacy && acceptLegacy)
                guard result.ok && result.approved else {
                    errorMessage = client.t("unableToLoad")
                    client.showLocalToast(errorMessage ?? "")
                    return
                }
            } else if let peer {
                let result = try await client.trustLanPeer(peerId: peer.peerId, deviceName: peer.name, permissions: permissions, reviewSyncOptions: true)
                guard result.ok else {
                    errorMessage = client.t("unableToLoad")
                    client.showLocalToast(errorMessage ?? "")
                    return
                }
            }
            onConnected(permissions)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            client.showLocalToast(error.localizedDescription)
        }
    }
}

/// Asks the user of the initiating device to compare the pairing code (or to
/// accept the legacy warning) before the access token is sent. Attach it to the
/// topmost view so it also appears over the sheet that started the pairing.
@available(iOS 26.0, macOS 26.0, *)
struct LanOutgoingPairingAlert: ViewModifier {
    @ObservedObject var client: JHenTaiBridgeClient
    var isActive = true

    func body(content: Content) -> some View {
        content.alert(
            client.outgoingPairing?.deviceName ?? client.t("lanPairingCodeTitle"),
            isPresented: Binding(
                get: { isActive && !client.isLocked && client.outgoingPairing != nil },
                set: { _ in }
            ),
            presenting: client.outgoingPairing
        ) { request in
            Button(client.t(request.isLegacy ? "lanLegacyPairingContinue" : "lanPairingCodeMatches")) {
                respond(request, approve: true)
            }
            Button(client.t("cancel"), role: .cancel) { respond(request, approve: false) }
        } message: { request in
            if let code = request.formattedCode {
                Text("\(code)\n\(client.t("lanPairingCodeHint"))")
            } else {
                Text(client.t("lanLegacyPairingWarning"))
            }
        }
    }

    private func respond(_ request: LanPairingRequestDTO, approve: Bool) {
        client.outgoingPairing = nil
        Task {
            do {
                _ = try await client.respondLanPairingRequest(requestId: request.requestId, approve: approve)
            } catch {
                client.showLocalToast(error.localizedDescription)
            }
        }
    }
}

private extension View {
    func navigationBarTitleDisplayModeForSyncSheet() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
