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
                            let previous = values["enableCoverDecodeOptimization"]
                            SettingsWrite.commit(
                                client: client,
                                apply: { values["enableCoverDecodeOptimization"] = .bool(next) },
                                restore: { values["enableCoverDecodeOptimization"] = previous },
                                save: {
                                    _ = try await client.updateDetailedSettingsSection(
                                        "performance",
                                        values: ["enableCoverDecodeOptimization": .bool(next)]
                                    )
                                }
                            )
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

            Section {
                performanceFlagToggle(
                    title: l10n.t("readerEngine2"),
                    hint: l10n.t("readerEngine2Hint"),
                    key: "enableReaderEngine2",
                    defaultValue: true
                )
                performanceFlagToggle(
                    title: l10n.t("progressiveImagePipeline"),
                    hint: l10n.t("progressiveImagePipelineHint"),
                    key: "enableProgressiveImagePipeline",
                    defaultValue: true
                )
                performanceFlagToggle(
                    title: l10n.t("performanceGovernor"),
                    hint: l10n.t("performanceGovernorHint"),
                    key: "enablePerformanceGovernor",
                    defaultValue: false
                )
            } header: {
                Text(l10n.t("readerPerformanceExperiments"))
            }
        }
        .navigationTitle(l10n.t("performance"))
        .task {
            if let res = try? await client.getDetailedSettingsSection("performance") {
                values = res.values
            }
        }
    }

    private func performanceFlagToggle(
        title: String,
        hint: String,
        key: String,
        defaultValue: Bool
    ) -> some View {
        Toggle(
            isOn: Binding(
                get: { values[key]?.boolValue ?? defaultValue },
                set: { next in
                    let previous = values[key]
                    SettingsWrite.commit(
                        client: client,
                        apply: { values[key] = .bool(next) },
                        restore: { values[key] = previous },
                        save: {
                            _ = try await client.updateDetailedSettingsSection(
                                "performance",
                                values: [key: .bool(next)]
                            )
                        }
                    )
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Security & Privacy

@available(iOS 26.0, macOS 26.0, *)
public struct SecuritySettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]
    @State private var isPasswordSetupPresented = false
    @State private var isPasswordSetupEnabling = false
    @State private var loadError: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    private var isAppLockEnabled: Bool {
        (values["enableBiometricAuth"]?.boolValue ?? false) ||
            (values["enablePasswordAuth"]?.boolValue ?? false)
    }

    private var supportsBiometricAuth: Bool {
        values["supportBiometricAuth"]?.boolValue ?? client.bootstrapState.supportBiometricAuth ?? false
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button(l10n.t("retry")) { Task { await loadSecurity() } }
                }
            }
            Section(l10n.t("appLockAndPrivacy")) {
                Toggle(
                    l10n.t("enablePasswordAuth"),
                    isOn: boolBinding(key: "enablePasswordAuth", defaultValue: false)
                )
                if !(values["encryptedPassword"]?.stringValue ?? "").isEmpty {
                    Button {
                        isPasswordSetupEnabling = false
                        isPasswordSetupPresented = true
                    } label: {
                        Label(l10n.t("changeAppPassword"), systemImage: "key")
                    }
                }
                if supportsBiometricAuth {
                    Toggle(
                        l10n.t("requireBiometric"),
                        isOn: boolBinding(key: "enableBiometricAuth", defaultValue: false)
                    )
                }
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
        .task { await loadSecurity() }
        .sheet(isPresented: $isPasswordSetupPresented.gated(by: client.isLocked)) {
            AppPasswordSetupSheet(
                client: client,
                alsoEnablePasswordAuth: isPasswordSetupEnabling
            ) { hash in
                if isPasswordSetupEnabling {
                    values["enablePasswordAuth"] = .bool(true)
                }
                values["encryptedPassword"] = .string(hash)
                let passwordEnabled = values["enablePasswordAuth"]?.boolValue ?? false
                let policy = AppLockPolicy(
                    enablePasswordAuth: passwordEnabled,
                    enableBiometricAuth: values["enableBiometricAuth"]?.boolValue ?? false,
                    supportBiometricAuth: values["supportBiometricAuth"]?.boolValue ?? false,
                    encryptedPassword: hash
                )
                client.applyLocalSecuritySettings(
                    lockEnabled: policy.lockEnabled,
                    enablePasswordAuth: passwordEnabled,
                    encryptedPassword: hash
                )
                isPasswordSetupPresented = false
            }
            .interactiveDismissDisabled(true)
        }
    }

    private func loadSecurity() async {
        do {
            let res = try await client.getDetailedSettingsSection("security")
            values = res.values
            loadError = nil
            let passwordEnabled = res.values["enablePasswordAuth"]?.boolValue ?? false
            let biometricEnabled = res.values["enableBiometricAuth"]?.boolValue ?? false
            let policy = AppLockPolicy(
                enablePasswordAuth: passwordEnabled,
                enableBiometricAuth: biometricEnabled,
                supportBiometricAuth: res.values["supportBiometricAuth"]?.boolValue ?? false,
                encryptedPassword: res.values["encryptedPassword"]?.stringValue ?? ""
            )
            client.applyLocalSecuritySettings(
                lockEnabled: policy.lockEnabled,
                enableAuthOnResume: res.values["enableAuthOnResume"]?.boolValue,
                enablePasswordAuth: passwordEnabled,
                enableBiometricAuth: biometricEnabled,
                supportBiometricAuth: res.values["supportBiometricAuth"]?.boolValue,
                encryptedPassword: res.values["encryptedPassword"]?.stringValue
            )
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func boolBinding(key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { values[key]?.boolValue ?? defaultValue },
            set: { next in
                if key == "enablePasswordAuth", next,
                   (values["encryptedPassword"]?.stringValue ?? "").isEmpty {
                    // Flutter prompts for and stores the PIN before enabling the
                    // switch. Without a hash the lock screen has no unlock method.
                    isPasswordSetupEnabling = true
                    isPasswordSetupPresented = true
                    return
                }
                let previousValues = values
                let previousLock = client.bootstrapState.lockEnabled
                let previousResume = client.bootstrapState.enableAuthOnResume
                let previousPassword = client.bootstrapState.enablePasswordAuth
                let previousBiometric = client.bootstrapState.enableBiometricAuth
                values[key] = .bool(next)
                if key == "enablePasswordAuth" || key == "enableBiometricAuth" {
                    let passwordEnabled = values["enablePasswordAuth"]?.boolValue ?? false
                    let biometricEnabled = values["enableBiometricAuth"]?.boolValue ?? false
                    let policy = AppLockPolicy(
                        enablePasswordAuth: passwordEnabled,
                        enableBiometricAuth: biometricEnabled,
                        supportBiometricAuth: values["supportBiometricAuth"]?.boolValue
                            ?? client.bootstrapState.supportBiometricAuth ?? false,
                        encryptedPassword: values["encryptedPassword"]?.stringValue ?? ""
                    )
                    client.applyLocalSecuritySettings(
                        lockEnabled: policy.lockEnabled,
                        enablePasswordAuth: passwordEnabled,
                        enableBiometricAuth: biometricEnabled
                    )
                } else if key == "enableAuthOnResume" {
                    client.applyLocalSecuritySettings(enableAuthOnResume: next)
                    if next {
                        values["enableBlur"] = .bool(true)
                    }
                }
                Task {
                    do {
                        _ = try await client.updateDetailedSettingsSection("security", values: [key: .bool(next)])
                        if key == "enableAuthOnResume", next {
                            _ = try await client.updateDetailedSettingsSection("security", values: ["enableBlur": .bool(true)])
                        }
                    } catch {
                        values = previousValues
                        client.applyLocalSecuritySettings(
                            lockEnabled: previousLock,
                            enableAuthOnResume: previousResume,
                            enablePasswordAuth: previousPassword,
                            enableBiometricAuth: previousBiometric
                        )
                        client.showLocalToast(client.t("saveFailed"))
                    }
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
                            let previous = values["enableLogging"]
                            values["enableLogging"] = .bool(next)
                            Task {
                                do {
                                    _ = try await client.updateDetailedSettingsSection("advanced", values: ["enableLogging": .bool(next)])
                                } catch {
                                    values["enableLogging"] = previous
                                    client.showLocalToast(client.t("saveFailed"))
                                }
                            }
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
    @State private var isUploading = false
    @State private var isConfirmingClear = false
    @State private var loadError: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        Group {
            if isLoading && files.isEmpty {
                ProgressView(l10n.t("loading"))
            } else if loadError != nil && files.isEmpty {
                ContentUnavailableView {
                    Label(l10n.t("retry"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError ?? "")
                } actions: {
                    Button(l10n.t("retry")) {
                        Task { await load() }
                    }
                }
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
                Button {
                    Task {
                        isUploading = true
                        defer { isUploading = false }
                        do {
                            let count = try await client.uploadLogsToLan()
                            if count > 0 {
                                client.showLocalToast("\(l10n.t("uploadLogsDone")): \(count)")
                            } else {
                                client.showLocalToast(l10n.t("lanNoConnectedPeer"))
                            }
                        } catch {
                            client.showLocalToast(error.localizedDescription)
                        }
                    }
                } label: {
                    if isUploading {
                        ProgressView()
                    } else {
                        Label(l10n.t("uploadLogsToLan"), systemImage: "square.and.arrow.up")
                    }
                }
                .disabled(files.isEmpty || isUploading)
            }
            ToolbarItem(placement: .automatic) {
                Button(role: .destructive) {
                    isConfirmingClear = true
                } label: {
                    Label(l10n.t("clearAll"), systemImage: "trash")
                }
                .disabled(files.isEmpty)
            }
        }
        .confirmationDialog(
            l10n.t("clearAll"),
            isPresented: $isConfirmingClear.gated(by: client.isLocked),
            titleVisibility: .visible
        ) {
            Button(l10n.t("clearAll"), role: .destructive) {
                Task {
                    do {
                        let res = try await client.clearAllLogs()
                        client.showLocalToast("\(l10n.t("clearAll")): \(res.deletedCount)")
                        await load()
                    } catch {
                        client.showLocalToast(error.localizedDescription)
                    }
                }
            }
            Button(l10n.t("cancel"), role: .cancel) {}
        } message: {
            Text(l10n.t("clearLogsConfirm"))
        }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            files = try await client.listLogFiles()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
            files = []
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
public struct LogDetailView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let file: LogFileDTO

    @State private var content: String = ""
    @State private var truncated: Bool = false
    @State private var isLoading = true
    @State private var loadError: String?

    public init(client: JHenTaiBridgeClient, file: LogFileDTO) {
        self.client = client
        self.file = file
    }

    public var body: some View {
        let l10n = client.l10n
        Group {
            if isLoading {
                ProgressView(l10n.t("loading"))
            } else if let loadError {
                ContentUnavailableView {
                    Label(l10n.t("unableToLoad"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button(l10n.t("retry")) { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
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
            await load()
        }
    }

    private func load() async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            let res = try await client.readLogFile(path: file.path)
            content = res.content
            truncated = res.truncated
        } catch {
            loadError = error.localizedDescription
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
    @State private var selectedChannel = "stable"
    @State private var showReleaseSheet = false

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
                Picker(l10n.t("updateChannel"), selection: $selectedChannel) {
                    Text(l10n.t("stableChannel")).tag("stable")
                    Text(l10n.t("prereleaseChannel")).tag("prerelease")
                }
                .onChange(of: selectedChannel) { _, next in
                    Task { await checkForUpdates(force: false, channel: next) }
                }

                Button {
                    Task { await checkForUpdates(force: true, channel: selectedChannel) }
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
                }

                if let result = updateResult, let latest = result.latestVersion {
                    if result.hasUpdate {
                        Button {
                            showReleaseSheet = true
                        } label: {
                            HStack {
                                Label(
                                    "\(l10n.t("newVersionAvailable")): \(latest)",
                                    systemImage: "sparkles"
                                )
                                .foregroundStyle(.tint)
                                Spacer()
                                Text(l10n.t("viewUpdate"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        Button {
                            showReleaseSheet = true
                        } label: {
                            HStack {
                                Label(l10n.t("alreadyLatestVersion"), systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                Spacer()
                                Text(latest)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if let issuesUrl = URL(string: updateResult?.issuesUrl ?? "https://github.com/NeuronCState/JHenTai-Next/issues") {
                    Link(destination: issuesUrl) {
                        Label(l10n.t("feedbackIssue"), systemImage: "exclamationmark.bubble")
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
        .sheet(isPresented: $showReleaseSheet) {
            if let result = updateResult {
                AppReleaseDetailSheet(client: client, result: result)
            }
        }
        .task {
            if let res = try? await client.getDetailedSettingsSection("about") {
                values = res.values
            }
            if updateResult == nil {
                await checkForUpdates(force: false, channel: nil)
            }
        }
    }

    @MainActor
    private func checkForUpdates(force: Bool, channel: String?) async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        updateErrorMessage = nil
        defer { isCheckingUpdate = false }

        do {
            let result = try await client.checkAppUpdate(
                ignoreDismiss: true,
                channel: channel,
                force: force
            )
            updateResult = result
            if let nextChannel = result.channel, !nextChannel.isEmpty {
                selectedChannel = nextChannel
            }
            if !result.ok && result.latestVersion == nil {
                updateErrorMessage = client.t("checkUpdateFailed")
            }
        } catch {
            updateErrorMessage = client.t("checkUpdateFailed")
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct AppReleaseDetailSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let result: AppUpdateCheckResultDTO

    @Environment(\.dismiss) private var dismiss
    @State private var selectedEdition: String = "full"
    @State private var downloadStatus: AppReleaseDownloadStatusDTO?
    @State private var isPolling = false

    private var activeAsset: AppReleaseAssetDTO? {
        selectedEdition == "lite" ? result.liteAsset : result.fullAsset
    }

    var body: some View {
        let l10n = client.l10n
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if result.fromCache == true && !result.ok {
                        Label(l10n.t("cachedReleaseHint"), systemImage: "icloud.slash")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if !result.hasUpdate {
                        Label(l10n.t("alreadyLatestVersion"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(result.releaseTitle ?? result.latestVersion ?? "JHenTai-Next")
                            .font(.title2.bold())
                        HStack(spacing: 8) {
                            if let tag = result.latestVersion {
                                Text(tag)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.tint)
                            }
                            if let date = formattedDate(result.publishedAt) {
                                Text("·  \(date)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text("\(l10n.t("CurrentVersion")): \(result.currentVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    #if os(macOS)
                    if result.fullAsset != nil || result.liteAsset != nil {
                        Picker("", selection: $selectedEdition) {
                            Text(editionLabel(l10n.t("editionFull"), asset: result.fullAsset))
                                .tag("full")
                            Text(editionLabel(l10n.t("editionLite"), asset: result.liteAsset))
                                .tag("lite")
                        }
                        .pickerStyle(.segmented)

                        downloadControls(l10n: l10n)
                    }
                    #endif

                    HStack(spacing: 12) {
                        if let url = URL(string: result.releasesUrl) {
                            Link(destination: url) {
                                Label(l10n.t("openReleasesPage"), systemImage: "arrow.up.right.square")
                            }
                            .buttonStyle(.bordered)
                        }
                        if let issuesUrl = URL(string: result.issuesUrl ?? "https://github.com/NeuronCState/JHenTai-Next/issues") {
                            Link(destination: issuesUrl) {
                                Label(l10n.t("feedbackIssue"), systemImage: "exclamationmark.bubble")
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    Divider()

                    Text(l10n.t("releaseNotes"))
                        .font(.headline)

                    if let notes = result.releaseNotes, !notes.isEmpty {
                        if let attributed = try? AttributedString(
                            markdown: notes,
                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                        ) {
                            Text(attributed)
                                .textSelection(.enabled)
                        } else {
                            Text(notes)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle(l10n.t("appRelease"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("confirm")) { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
        #endif
        .onAppear {
            selectedEdition = result.currentEdition ?? "full"
            Task { await refreshDownloadStatus() }
        }
    }

    #if os(macOS)
    @ViewBuilder
    private func downloadControls(l10n: JHL10n) -> some View {
        if let asset = activeAsset {
            let phase = downloadStatus?.phase ?? (asset.downloaded ? "completed" : "idle")
            if phase == "running" || phase == "paused" {
                VStack(alignment: .leading, spacing: 6) {
                    let received = downloadStatus?.receivedBytes ?? 0
                    let total = max(downloadStatus?.totalBytes ?? asset.sizeBytes, 1)
                    ProgressView(value: Double(received), total: Double(total))
                    HStack {
                        Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(phase == "running" ? l10n.t("pause") : l10n.t("resume")) {
                            Task { await performDownloadAction(phase == "running" ? "pause" : "resume") }
                        }
                        Button(l10n.t("cancel")) {
                            Task { await performDownloadAction("cancel") }
                        }
                    }
                }
            } else if phase == "completed" {
                HStack(spacing: 10) {
                    Label(l10n.t("updateDownloadCompleted"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Button(l10n.t("openContainingFolder")) {
                        Task { await performDownloadAction("openFolder", filePath: downloadStatus?.filePath ?? asset.filePath) }
                    }
                    .buttonStyle(.bordered)
                }
            } else if result.hasUpdate {
                Button {
                    Task { await performDownloadAction("start") }
                } label: {
                    Label(l10n.t("downloadUpdate"), systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    Task { await performDownloadAction("start") }
                } label: {
                    Label(l10n.t("downloadCurrentRelease"), systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
            }
        } else {
            Text(l10n.t("noAssetForCurrentPlatform"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func editionLabel(_ base: String, asset: AppReleaseAssetDTO?) -> String {
        guard let asset, asset.sizeBytes > 0 else { return base }
        return "\(base) (\(ByteCountFormatter.string(fromByteCount: asset.sizeBytes, countStyle: .file)))"
    }

    @MainActor
    private func performDownloadAction(_ action: String, filePath: String? = nil) async {
        guard let tag = result.latestVersion, let asset = activeAsset else { return }
        if let status = try? await client.releaseDownloadAction(
            action: action,
            tagName: tag,
            asset: asset,
            filePath: filePath
        ) {
            downloadStatus = status
            if status.phase == "running" || status.phase == "paused" {
                startPolling()
            }
        }
    }

    private func startPolling() {
        guard !isPolling else { return }
        isPolling = true
        Task {
            defer { isPolling = false }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                await refreshDownloadStatus()
                let phase = downloadStatus?.phase
                if phase != "running" && phase != "paused" {
                    break
                }
            }
        }
    }
    #endif

    @MainActor
    private func refreshDownloadStatus() async {
        guard let tag = result.latestVersion, let asset = activeAsset else { return }
        if let status = try? await client.releaseDownloadAction(
            action: "status",
            tagName: tag,
            asset: asset
        ) {
            downloadStatus = status
        }
    }

    private func formattedDate(_ iso: String?) -> String? {
        guard let iso, iso.count >= 10 else { return nil }
        return String(iso.prefix(10))
    }
}
