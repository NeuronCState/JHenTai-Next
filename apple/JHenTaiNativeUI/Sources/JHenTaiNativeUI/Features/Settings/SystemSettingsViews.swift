import SwiftUI

// MARK: - Performance

@available(iOS 26.0, macOS 26.0, *)
public struct PerformanceSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section {
                Toggle(
                    l10n.t("coverDecodeOptimization"),
                    isOn: Binding(
                        get: { values["enableCoverDecodeOptimization"]?.boolValue ?? true },
                        set: { next in
                            values["enableCoverDecodeOptimization"] = .bool(next)
                            Task {
                                _ = try? await client.updateDetailedSettingsSection(
                                    "performance",
                                    values: ["enableCoverDecodeOptimization": .bool(next)]
                                )
                            }
                        }
                    )
                )
                LabeledContent("ImageIO", value: l10n.t("active"))
                LabeledContent(l10n.t("liquidGlassStatus"), value: client.bootstrapState.isOS26Plus ? l10n.t("active") : l10n.t("fallback"))
            } header: {
                Text(l10n.t("performance"))
            } footer: {
                Text(l10n.t("coverDecodeOptimizationHint"))
            }
        }
        .navigationTitle(l10n.t("performance"))
        .task {
            if let res = try? await client.getDetailedSettingsSection("performance") {
                values = res.values
            }
        }
    }
}

// MARK: - Security & Privacy

@available(iOS 26.0, macOS 26.0, *)
public struct SecuritySettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    private var isAppLockEnabled: Bool {
        (values["enableBiometricAuth"]?.boolValue ?? client.bootstrapState.lockEnabled) ||
            (values["enablePasswordAuth"]?.boolValue ?? false)
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("appLockAndPrivacy")) {
                Toggle(
                    l10n.t("requireBiometric"),
                    isOn: boolBinding(key: "enableBiometricAuth", defaultValue: client.bootstrapState.lockEnabled)
                )
                Toggle(
                    l10n.t("blurInBackground"),
                    isOn: boolBinding(key: "enableBlur", defaultValue: false)
                )
                Toggle(
                    l10n.t("authOnResume"),
                    isOn: boolBinding(key: "enableAuthOnResume", defaultValue: client.bootstrapState.enableAuthOnResume ?? false)
                )
                Button {
                    client.lockNow()
                } label: {
                    Label(l10n.t("lockNow"), systemImage: "lock.fill")
                }
                .disabled(!isAppLockEnabled)
            }
        }
        .navigationTitle(l10n.t("securityAndLock"))
        .task {
            if let res = try? await client.getDetailedSettingsSection("security") {
                values = res.values
                let lockEnabled = (res.values["enableBiometricAuth"]?.boolValue ?? false) ||
                    (res.values["enablePasswordAuth"]?.boolValue ?? false)
                client.applyLocalSecuritySettings(
                    lockEnabled: lockEnabled,
                    enableAuthOnResume: res.values["enableAuthOnResume"]?.boolValue
                )
            }
        }
    }

    private func boolBinding(key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { values[key]?.boolValue ?? defaultValue },
            set: { next in
                values[key] = .bool(next)
                if key == "enableBiometricAuth" {
                    let passwordEnabled = values["enablePasswordAuth"]?.boolValue ?? false
                    client.applyLocalSecuritySettings(lockEnabled: next || passwordEnabled)
                } else if key == "enableAuthOnResume" {
                    client.applyLocalSecuritySettings(enableAuthOnResume: next)
                    if next {
                        values["enableBlur"] = .bool(true)
                    }
                }
                Task {
                    _ = try? await client.updateDetailedSettingsSection("security", values: [key: .bool(next)])
                }
            }
        )
    }
}

// MARK: - Advanced & Logs

@available(iOS 26.0, macOS 26.0, *)
public struct AdvancedSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]
    @State private var isLoading = true

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("diagnostics")) {
                NavigationLink {
                    LogListView(client: client)
                } label: {
                    Label(l10n.t("applicationLogs"), systemImage: "doc.text.magnifyingglass")
                }

                Toggle(
                    l10n.t("enableLogging"),
                    isOn: Binding(
                        get: { values["enableLogging"]?.boolValue ?? true },
                        set: { next in
                            values["enableLogging"] = .bool(next)
                            Task { _ = try? await client.updateDetailedSettingsSection("advanced", values: ["enableLogging": .bool(next)]) }
                        }
                    )
                )
            }
        }
        .navigationTitle(l10n.t("advanced"))
        .task {
            defer { isLoading = false }
            if let res = try? await client.getDetailedSettingsSection("advanced") {
                values = res.values
            }
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
public struct LogListView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var files: [LogFileDTO] = []
    @State private var isLoading = true

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        Group {
            if isLoading && files.isEmpty {
                ProgressView(l10n.t("loading"))
            } else if files.isEmpty {
                ContentUnavailableView(
                    l10n.t("noLogFiles"),
                    systemImage: "doc.text",
                    description: Text(l10n.t("noLogFilesHint"))
                )
            } else {
                List(files) { file in
                    NavigationLink {
                        LogDetailView(client: client, file: file)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(file.name)
                                .font(.subheadline.weight(.medium))
                            HStack {
                                Text(ByteCountFormatter.string(fromByteCount: Int64(file.sizeBytes), countStyle: .file))
                                Text("·")
                                Text(file.modifiedAt)
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle(l10n.t("logs"))
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button(role: .destructive) {
                    Task {
                        if let res = try? await client.clearAllLogs() {
                            client.showLocalToast("\(l10n.t("clearAll")): \(res.deletedCount)")
                            await load()
                        }
                    }
                } label: {
                    Label(l10n.t("clearAll"), systemImage: "trash")
                }
                .disabled(files.isEmpty)
            }
        }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        files = (try? await client.listLogFiles()) ?? []
    }
}

@available(iOS 26.0, macOS 26.0, *)
public struct LogDetailView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let file: LogFileDTO

    @State private var content: String = ""
    @State private var truncated: Bool = false
    @State private var isLoading = true

    public init(client: JHenTaiBridgeClient, file: LogFileDTO) {
        self.client = client
        self.file = file
    }

    public var body: some View {
        let l10n = client.l10n
        Group {
            if isLoading {
                ProgressView(l10n.t("loading"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if truncated {
                            Text(l10n.t("logTruncated"))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        Text(content)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding()
                }
            }
        }
        .navigationTitle(file.name)
        .task {
            defer { isLoading = false }
            if let res = try? await client.readLogFile(path: file.path) {
                content = res.content
                truncated = res.truncated
            }
        }
    }
}

// MARK: - About

@available(iOS 26.0, macOS 26.0, *)
public struct AboutSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]
    @State private var isCheckingUpdate = false
    @State private var updateResult: AppUpdateCheckResultDTO?
    @State private var updateErrorMessage: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section("JHenTai-Next") {
                LabeledContent(l10n.t("bridgeProtocol"), value: "v\(client.bootstrapState.protocolVersion)")
                LabeledContent(l10n.t("activeLocale"), value: client.bootstrapState.locale)
                LabeledContent(
                    l10n.t("liquidGlassStatus"),
                    value: client.bootstrapState.isOS26Plus ? l10n.t("active") : l10n.t("fallback")
                )
            }

            Section {
                Button {
                    Task { await checkForUpdates() }
                } label: {
                    HStack {
                        Label(
                            isCheckingUpdate ? l10n.t("checkingUpdate") : l10n.t("checkUpdate"),
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                        Spacer()
                        if isCheckingUpdate {
                            ProgressView()
                        }
                    }
                }
                .disabled(isCheckingUpdate)

                if let updateErrorMessage {
                    Text(updateErrorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if let result = updateResult {
                    if result.hasUpdate, let latest = result.latestVersion {
                        LabeledContent(
                            l10n.t("availableUpdate"),
                            value: "\(result.currentVersion) -> \(latest)"
                        )
                        if let url = URL(string: result.releasesUrl) {
                            Link(destination: url) {
                                Label(l10n.t("openReleasesPage"), systemImage: "arrow.up.right.square")
                            }
                        }
                    } else {
                        Label(l10n.t("alreadyLatestVersion"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
            }

            if !values.isEmpty {
                Section(l10n.t("buildInfo")) {
                    if let appName = values["appName"]?.stringValue, !appName.isEmpty {
                        LabeledContent(l10n.t("appName"), value: appName)
                    }
                    if let version = values["version"]?.stringValue, !version.isEmpty {
                        LabeledContent(l10n.t("appVersion"), value: version)
                    }
                    if let buildNumber = values["buildNumber"]?.stringValue, !buildNumber.isEmpty {
                        LabeledContent(l10n.t("buildNumber"), value: buildNumber)
                    }
                    if let repo = values["repositoryUrl"]?.stringValue, !repo.isEmpty {
                        LabeledContent(l10n.t("repositoryUrl"), value: repo)
                    }
                }
            }
        }
        .navigationTitle(l10n.t("aboutJHenTai"))
        .task {
            if let res = try? await client.getDetailedSettingsSection("about") {
                values = res.values
            }
        }
    }

    @MainActor
    private func checkForUpdates() async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        updateErrorMessage = nil
        defer { isCheckingUpdate = false }

        do {
            let result = try await client.checkAppUpdate(ignoreDismiss: true)
            updateResult = result
            if !result.ok {
                updateErrorMessage = client.t("checkUpdateFailed")
            }
        } catch {
            updateErrorMessage = client.t("checkUpdateFailed")
        }
    }
}
