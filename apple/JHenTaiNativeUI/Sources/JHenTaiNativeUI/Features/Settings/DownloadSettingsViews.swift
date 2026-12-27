import SwiftUI

/// Download Settings hub + Extra Scan Paths & Archive Bot subpages.
@available(iOS 26.0, macOS 26.0, *)
public struct DownloadSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]
    @State private var isLoading = true
    @State private var savePathError = false
    @State private var loadError: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button(l10n.t("retry")) { Task { await loadDownload() } }
                }
            }
            #if os(macOS)
            Section(l10n.t("settingSecStorage")) {
                Button {
                    Task {
                        do {
                            _ = try await client.updateDetailedSettingsSection("download", values: ["pickSingleImageSavePath": .bool(true)])
                            values = try await client.getDetailedSettingsSection("download").values
                        } catch {
                            savePathError = true
                        }
                    }
                } label: {
                    LabeledContent(l10n.t("singleImageSavePath"), value: values["singleImageSavePath"]?.stringValue ?? "")
                }
            }
            #endif

            Section(l10n.t("settingSecSpeed")) {
                Stepper(
                    "\(l10n.t("downloadTaskConcurrency")): \(values["downloadTaskConcurrency"]?.intValue ?? 6)",
                    value: intBinding("downloadTaskConcurrency", defaultValue: 6),
                    in: 1...20
                )

                Toggle(
                    l10n.t("downloadAllSamePriority"),
                    isOn: boolBinding("downloadAllGalleriesOfSamePriority", defaultValue: false)
                )

                Toggle(
                    l10n.t("restoreTasksAutomatically"),
                    isOn: boolBinding("restoreTasksAutomatically", defaultValue: false)
                )
            }

            Section(l10n.t("settingSecContent")) {
                Toggle(
                    l10n.t("downloadOriginalImageByDefault"),
                    isOn: boolBinding("downloadOriginalImageByDefault", defaultValue: false)
                )

                Toggle(
                    l10n.t("deleteArchiveAfterDownload"),
                    isOn: boolBinding("deleteArchiveFileAfterDownload", defaultValue: true)
                )
            }

            Section {
                NavigationLink {
                    ExtraScanPathsView(client: client)
                } label: {
                    Label(l10n.t("extraScanPaths"), systemImage: "folder.badge.plus")
                }

                NavigationLink {
                    ArchiveBotSettingsView(client: client)
                } label: {
                    Label(l10n.t("archiveBot"), systemImage: "shippingbox.fill")
                }
            }
        }
        .navigationTitle(l10n.t("downloadAndArchiveBot"))
        .alert(l10n.t("invalidPath"), isPresented: $savePathError.gated(by: client.isLocked)) {
            Button(l10n.t("ok"), role: .cancel) {}
        }
        .overlay {
            if isLoading && values.isEmpty {
                ProgressView()
            }
        }
        .task { await loadDownload() }
    }

    private func loadDownload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            values = try await client.getDetailedSettingsSection("download").values
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func boolBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { values[key]?.boolValue ?? defaultValue },
            set: { next in
                let previous = values[key]
                SettingsWrite.commit(
                    id: "download.\(key)",
                    client: client,
                    apply: { values[key] = .bool(next) },
                    restore: { values[key] = previous },
                    save: { try await client.updateDetailedSettingsSection("download", values: [key: .bool(next)]) }
                )
            }
        )
    }

    private func intBinding(_ key: String, defaultValue: Int) -> Binding<Int> {
        Binding(
            get: { values[key]?.intValue ?? defaultValue },
            set: { next in
                let previous = values[key]
                SettingsWrite.commit(
                    id: "download.\(key)",
                    client: client,
                    apply: { values[key] = .int(next) },
                    restore: { values[key] = previous },
                    save: { try await client.updateDetailedSettingsSection("download", values: [key: .int(next)]) }
                )
            }
        )
    }
}

/// Manages extra local gallery scan directories via `download.getExtraScanPaths`,
/// `download.addExtraScanPath`, and `download.removeExtraScanPath`.
@available(iOS 26.0, macOS 26.0, *)
public struct ExtraScanPathsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var paths: [String] = []
    @State private var newPath: String = ""
    @State private var isLoading = true
    @State private var errorMessage: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("addDirectoryPath")) {
                HStack {
                    TextField("/path/to/galleries", text: $newPath)
                    Button(l10n.t("add")) {
                        Task { await addPath() }
                    }
                    .disabled(newPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section("\(l10n.t("configuredPaths")) (\(paths.count))") {
                if isLoading && paths.isEmpty {
                    ProgressView()
                } else if let errorMessage, paths.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                        Button(l10n.t("retry")) { Task { await load() } }
                    }
                } else if paths.isEmpty {
                    Text(l10n.t("noExtraScanPaths"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(paths, id: \.self) { path in
                        Text(path)
                            .font(.caption.monospaced())
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task { await removePath(path) }
                                } label: {
                                    Label(l10n.t("remove"), systemImage: "trash")
                                }
                            }
                    }
                }
            }
        }
        .navigationTitle(l10n.t("extraScanPaths"))
        .task {
            await load()
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            paths = try await client.getExtraScanPaths()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func addPath() async {
        let trimmed = newPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            paths = try await client.addExtraScanPath(trimmed)
            newPath = ""
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func removePath(_ path: String) async {
        do {
            paths = try await client.removeExtraScanPath(path)
        } catch {
            errorMessage = error.localizedDescription
            client.showLocalToast(error.localizedDescription)
        }
    }
}

/// Archive Bot configuration & GP check-in subpage (`archiveBot.*`).
@available(iOS 26.0, macOS 26.0, *)
public struct ArchiveBotSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient

    @State private var botType: String = "ehArBot"
    @State private var apiAddress: String = ""
    @State private var apiKey: String = ""
    @State private var hasApiKey: Bool = false
    @State private var isReady: Bool = false
    @State private var useProxyServer: Bool = false
    @State private var supportsCheckIn: Bool = false
    @State private var isSaving: Bool = false
    @State private var isCheckingIn: Bool = false
    @State private var loadError: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button(l10n.t("retry")) { Task { await load() } }
                }
            }
            Section(l10n.t("configuration")) {
                Picker(l10n.t("botType"), selection: $botType) {
                    Text("EhArBot").tag("ehArBot")
                    Text("Archive@Home").tag("archiveAtHome")
                }
                TextField(l10n.t("apiAddress"), text: $apiAddress)
                    .jhURLInput()
                SecureField(hasApiKey ? l10n.t("apiKeySavedHint") : "API Key", text: $apiKey)
                Toggle(l10n.t("preferBotSource"), isOn: $useProxyServer)
                LabeledContent(l10n.t("status"), value: isReady ? l10n.t("ready") : l10n.t("notConfigured"))
            }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    if isSaving { ProgressView() } else { Text(l10n.t("saveConfiguration")) }
                }
                .disabled(isSaving)

                if hasApiKey {
                    Button(role: .destructive) {
                        Task { await save(clearApiKey: true) }
                    } label: {
                        Label(l10n.t("clearSavedApiKey"), systemImage: "key.slash")
                    }
                    .disabled(isSaving)
                }

                if supportsCheckIn {
                    Button {
                        Task { await checkIn() }
                    } label: {
                        if isCheckingIn {
                            ProgressView()
                        } else {
                            Label(l10n.t("dailyGPCheckIn"), systemImage: "gift.fill")
                        }
                    }
                    .disabled(isCheckingIn)
                }
            }
        }
        .navigationTitle(l10n.t("archiveBot"))
        .task {
            await load()
        }
    }

    private func load() async {
        do {
            let status = try await client.getArchiveBotStatus()
            botType = status.botType
            apiAddress = status.apiAddress ?? ""
            hasApiKey = status.hasApiKey
            isReady = status.isReady
            useProxyServer = status.useProxyServer
            supportsCheckIn = status.supportsCheckIn
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func save(clearApiKey: Bool = false) async {
        isSaving = true
        defer { isSaving = false }
        let address = apiAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            var args = ClearedCredentialFields.archiveBot(
                apiAddress: address,
                apiKey: key,
                clearApiKey: clearApiKey
            )
            args["botType"] = botType
            args["useProxyServer"] = useProxyServer
            let box = try await client.transport.invoke(method: "archiveBot.saveConfig", arguments: args)
            let res = try box.decode(ArchiveBotSaveResponse.self)
            guard res.ok else {
                throw NativeBridgeError.remoteError(code: "SAVE_FAILED", message: client.t("unableToLoad"))
            }
            isReady = res.isReady
            apiKey = ""
            await load()
            client.showLocalToast(client.t("save"))
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func checkIn() async {
        isCheckingIn = true
        defer { isCheckingIn = false }
        do {
            let res = try await client.checkInArchiveBot()
            if let getGP = res.getGP {
                client.showLocalToast("+\(getGP) GP")
            } else if let msg = res.message {
                client.showLocalToast(msg)
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}
