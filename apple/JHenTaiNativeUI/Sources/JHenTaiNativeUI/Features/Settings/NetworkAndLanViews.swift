import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Flutter smart-cache size dropdown: 0 (unlimited), 512MB, 1GB, 2GB, 5GB, 10GB.
enum SmartCacheSizeOptions {
    static let megabytes = [0, 512, 1024, 2048, 5120, 10240]

    static func label(megabytes value: Int, unlimited: String) -> String {
        switch value {
        case 0: return unlimited
        case 512: return "512MB"
        case 1024: return "1GB"
        case 2048: return "2GB"
        case 5120: return "5GB"
        case 10240: return "10GB"
        default: return "\(value) MB"
        }
    }

    static func options(including current: Int) -> [Int] {
        guard !megabytes.contains(current) else { return megabytes }
        return (megabytes + [current]).sorted()
    }
}

/// Secret fields are never prefilled, so an empty value means "leave unchanged".
/// Clearing a stored secret is an explicit user action (`clearPassword`).
enum ClearedCredentialFields {
    static func proxy(
        username: String,
        password: String,
        clearPassword: Bool = false
    ) -> [String: any Sendable] {
        var args: [String: any Sendable] = [:]
        args["proxyUsername"] = username
        if username.isEmpty {
            args["clearProxyUsername"] = true
        }
        if clearPassword {
            args["proxyPassword"] = ""
            args["clearProxyPassword"] = true
        } else if !password.isEmpty {
            args["proxyPassword"] = password
        }
        return args
    }

    static func archiveBot(
        apiAddress: String,
        apiKey: String,
        clearApiKey: Bool = false
    ) -> [String: any Sendable] {
        var args: [String: any Sendable] = [:]
        args["apiAddress"] = apiAddress
        if apiAddress.isEmpty {
            args["clearApiAddress"] = true
        }
        if clearApiKey {
            args["apiKey"] = ""
            args["clearApiKey"] = true
        } else if !apiKey.isEmpty {
            args["apiKey"] = apiKey
        }
        return args
    }
}

/// Network Settings hub + Proxy & LAN Sharing subpages.
@available(iOS 26.0, macOS 26.0, *)
public struct NetworkSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel

    @State private var config = NetworkProxyConfigDTO(smartCacheMaxSizeMB: 0)
    @State private var accountPool: AccountPoolSnapshotDTO?
    @State private var isLoading = true
    @State private var loadError: String?

    public init(client: JHenTaiBridgeClient, navModel: JHenTaiNavigationModel) {
        self.client = client
        self.navModel = navModel
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section {
                NavigationLink {
                    AccountSettingsView(client: client)
                } label: {
                    HStack {
                        Label(l10n.t("accountPool"), systemImage: "person.2.circle")
                        Spacer()
                        if let pool = accountPool {
                            Text("\(pool.activeCount)/\(pool.totalCount)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button(l10n.t("retry")) { Task { await loadProxy() } }
                }
            }
            ImageRoutesSection(client: client)

            Section(l10n.t("connectivity")) {
                NavigationLink {
                    ProxySettingsView(client: client, config: $config)
                } label: {
                    HStack {
                        Label(l10n.t("proxy"), systemImage: "network.badge.shield.half.filled")
                        Spacer()
                        Text(proxyTypeName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                NavigationLink {
                    LanSharingSettingsView(client: client, navModel: navModel)
                } label: {
                    Label(l10n.t("lanSharing"), systemImage: "wifi")
                }
            }

            Section(l10n.t("domainFrontingAndCache")) {
                Toggle(
                    l10n.t("enableDomainFronting"),
                    isOn: Binding(
                        get: { config.enableDomainFronting },
                        set: { next in
                            let previous = config.enableDomainFronting
                            SettingsWrite.commit(
                                client: client,
                                apply: { config.enableDomainFronting = next },
                                restore: { config.enableDomainFronting = previous },
                                save: { try await client.saveProxyConfig(enableDomainFronting: next) }
                            )
                        }
                    )
                )
                Toggle(
                    l10n.t("enableSmartCache"),
                    isOn: Binding(
                        get: { config.enableSmartCache },
                        set: { next in
                            let previous = config.enableSmartCache
                            SettingsWrite.commit(
                                client: client,
                                apply: { config.enableSmartCache = next },
                                restore: { config.enableSmartCache = previous },
                                save: { try await client.saveProxyConfig(enableSmartCache: next) }
                            )
                        }
                    )
                )

                Picker(
                    l10n.t("smartCacheMax"),
                    selection: Binding(
                        get: { config.smartCacheMaxSizeMB },
                        set: { next in
                            let previous = config.smartCacheMaxSizeMB
                            SettingsWrite.commit(
                                client: client,
                                apply: { config.smartCacheMaxSizeMB = next },
                                restore: { config.smartCacheMaxSizeMB = previous },
                                save: { try await client.saveProxyConfig(smartCacheMaxSizeMB: next) }
                            )
                        }
                    )
                ) {
                    ForEach(SmartCacheSizeOptions.options(including: config.smartCacheMaxSizeMB), id: \.self) { size in
                        Text(SmartCacheSizeOptions.label(megabytes: size, unlimited: l10n.t("unlimited"))).tag(size)
                    }
                }
            }

            Section(l10n.t("timeouts")) {
                Stepper(
                    "\(l10n.t("connectTimeout")): \(config.connectTimeout) ms",
                    value: Binding(
                        get: { config.connectTimeout },
                        set: { next in
                            let previous = config.connectTimeout
                            SettingsWrite.commit(
                                client: client,
                                apply: { config.connectTimeout = next },
                                restore: { config.connectTimeout = previous },
                                save: { try await client.saveProxyConfig(connectTimeout: next) }
                            )
                        }
                    ),
                    in: 1000...60000,
                    step: 1000
                )
                Stepper(
                    "\(l10n.t("receiveTimeout")): \(config.receiveTimeout) ms",
                    value: Binding(
                        get: { config.receiveTimeout },
                        set: { next in
                            let previous = config.receiveTimeout
                            SettingsWrite.commit(
                                client: client,
                                apply: { config.receiveTimeout = next },
                                restore: { config.receiveTimeout = previous },
                                save: { try await client.saveProxyConfig(receiveTimeout: next) }
                            )
                        }
                    ),
                    in: 1000...60000,
                    step: 1000
                )
            }
        }
        .navigationTitle(l10n.t("network"))
        .overlay {
            if isLoading && config.proxyAddress.isEmpty {
                ProgressView()
            }
        }
        .task { await loadProxy() }
    }

    private var proxyTypeName: String {
        switch config.proxyType {
        case "system": client.l10n.t("themeSystem")
        case "direct": client.l10n.t("proxyDirect")
        default: config.proxyType.uppercased()
        }
    }

    private func loadProxy() async {
        isLoading = true
        defer { isLoading = false }
        do {
            config = try await client.getProxyConfig()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
        if let loadedPool = try? await client.getAccountPool() {
            accountPool = loadedPool
        }
    }
}

/// Proxy configuration subpage (`network.saveProxyConfig`).
@available(iOS 26.0, macOS 26.0, *)
public struct ProxySettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var config: NetworkProxyConfigDTO

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var isSaving = false

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("proxyType")) {
                Picker(l10n.t("proxyType"), selection: $config.proxyType) {
                    Text(l10n.t("themeSystem")).tag("system")
                    Text("HTTP").tag("http")
                    Text("SOCKS5").tag("socks5")
                    Text("SOCKS4").tag("socks4")
                    Text(l10n.t("proxyDirect")).tag("direct")
                }
                #if os(macOS)
                // Subscriptions need the proxy core, which only runs here.
                Text(l10n.t("proxySettingHint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #endif
            }

            // The system proxy and a direct connection have no address.
            if !["system", "direct"].contains(config.proxyType) {
                Section(l10n.t("server")) {
                    TextField(l10n.t("proxyAddressHint"), text: $config.proxyAddress)
                        .jhURLInput()
                    TextField(l10n.t("usernameOptional"), text: $username)
                    SecureField(
                        config.hasProxyPassword ? l10n.t("passwordSavedHint") : l10n.t("passwordOptional"),
                        text: $password
                    )
                }
            }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    if isSaving {
                        ProgressView()
                    } else {
                        Text(l10n.t("saveProxySettings"))
                    }
                }
                .disabled(isSaving)

                if config.hasProxyPassword {
                    Button(role: .destructive) {
                        Task { await save(clearPassword: true) }
                    } label: {
                        Label(l10n.t("clearSavedPassword"), systemImage: "key.slash")
                    }
                    .disabled(isSaving)
                }
            }
        }
        .navigationTitle(l10n.t("proxy"))
        .task {
            if let loaded = try? await client.getProxyConfig() {
                config = loaded
            }
            username = config.proxyUsername ?? ""
        }
    }

    private func save(clearPassword: Bool = false) async {
        isSaving = true
        defer { isSaving = false }
        do {
            var args = ClearedCredentialFields.proxy(
                username: username,
                password: password,
                clearPassword: clearPassword
            )
            args["proxyType"] = config.proxyType
            args["proxyAddress"] = config.proxyAddress
            let box = try await client.transport.invoke(method: "network.saveProxyConfig", arguments: args)
            let response = try box.decode(SimpleOKResponse.self)
            guard response.ok else {
                throw NativeBridgeError.remoteError(code: "SAVE_FAILED", message: client.t("unableToLoad"))
            }
            config.proxyUsername = username.isEmpty ? nil : username
            if clearPassword {
                config.hasProxyPassword = false
            } else if !password.isEmpty {
                config.hasProxyPassword = true
            }
            if let loaded = try? await client.getProxyConfig() {
                config = loaded
            }
            username = config.proxyUsername ?? ""
            password = ""
            client.showLocalToast(client.t("save"))
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}

/// What the iPhone LAN status card shows, derived only from the LAN switch and
/// the paired devices.
struct LanStatusCard: Equatable {
    enum State: Equatable {
        case lanOff, noDevice, connected, connecting, disconnected
    }

    enum Action: Equatable {
        case enableLan, browse, reconnect, rePair
    }

    let state: State
    /// The paired host the card is about; nil when LAN is off or nothing is paired.
    let device: LanTrustedDeviceDTO?
    /// Localization key used when there is no host name to show.
    let titleKey: String?
    let messageKey: String
    let action: Action?

    var title: String? { device?.name }

    static func make(enabled: Bool, devices: [LanTrustedDeviceDTO]) -> LanStatusCard {
        guard enabled else {
            return LanStatusCard(state: .lanOff, device: nil, titleKey: "lanUiOffTitle",
                                 messageKey: "lanUiOffMessage", action: .enableLan)
        }
        guard let device = host(in: devices) else {
            return LanStatusCard(state: .noDevice, device: nil, titleKey: "lanUiChooseTitle",
                                 messageKey: "lanUiChooseMessage", action: nil)
        }
        let state = self.state(of: device)
        let messageKey: String
        let action: Action
        switch state {
        case .connected:
            messageKey = "lanUiConnectedMessage"
            action = .browse
        case .connecting:
            messageKey = "lanUiConnectingMessage"
            action = .reconnect
        default:
            let issue = self.issue(of: device)
            messageKey = issueMessageKey(issue)
            action = needsRePair(issue) ? .rePair : .reconnect
        }
        return LanStatusCard(state: state, device: device, titleKey: nil,
                             messageKey: messageKey, action: action)
    }

    /// A connected device wins, then the most recently connected one.
    static func host(in devices: [LanTrustedDeviceDTO]) -> LanTrustedDeviceDTO? {
        if let connected = devices.first(where: { state(of: $0) == .connected }) { return connected }
        if let connecting = devices.first(where: { state(of: $0) == .connecting }) { return connecting }
        // ISO-8601 UTC strings sort chronologically.
        var best = devices.first
        for device in devices where (device.lastConnectedAt ?? "") > (best?.lastConnectedAt ?? "") {
            best = device
        }
        return best
    }

    /// Older payloads carry only `connected`.
    static func state(of device: LanTrustedDeviceDTO) -> State {
        switch device.state {
        case "connected": return .connected
        case "connecting": return .connecting
        case nil: return device.connected == true ? .connected : .disconnected
        default: return .disconnected
        }
    }

    static func issue(of device: LanTrustedDeviceDTO) -> String? {
        device.issue ?? (device.state == "identityMismatch" ? "identityChanged" : nil)
    }

    static func needsRePair(_ issue: String?) -> Bool {
        issue == "identityChanged" || issue == "pairingRejected"
    }

    static func statusKey(_ state: State) -> String {
        switch state {
        case .connected: return "lanUiConnected"
        case .connecting: return "lanUiConnecting"
        default: return "lanUiDisconnected"
        }
    }

    /// A missing issue means the device is simply offline.
    static func issueMessageKey(_ issue: String?) -> String {
        switch issue {
        case nil, "hostUnreachable": return "lanUiIssueHostUnreachable"
        case "connectionLost": return "lanUiIssueConnectionLost"
        case "identityChanged": return "lanUiIssueIdentityChanged"
        case "pairingRejected": return "lanUiIssuePairingRejected"
        case "upgradeRequired": return "lanUiIssueUpgradeRequired"
        default: return "lanUiIssueUnknown"
        }
    }
}

/// Localised permission names; unknown keys from newer hosts are kept as-is.
private func lanPermissionNames(_ keys: [String], l10n: JHL10n) -> String {
    keys.map { key in
        LanSyncPermission(rawValue: key).map { l10n.t($0.titleKey) } ?? key
    }
    .joined(separator: " · ")
}

private enum LanPhoneConfirmation {
    case rePair(LanTrustedDeviceDTO)
    case forget(LanTrustedDeviceDTO)
    case revoke(LanTrustedDeviceDTO)
    case moveCache, migrateModels, migrateDownloads
}

/// LAN Handoff & Sharing status, host/compute/cache/downloads/read-progress toggles,
/// handoff reading continuation, discovered peers with permission trust sheet,
/// pending pairing requests, and trusted devices management.
@available(iOS 26.0, macOS 26.0, *)
public struct LanSharingSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel

    @State private var status: LanStatusDTO?
    @State private var isLoading = true
    @Environment(\.nativeImageLoader) private var imageLoader
    @State private var isMovingCache = false
    @State private var isMigratingModels = false
    @State private var isMigratingDownloads = false
    @State private var isSyncingHandoff = false
    @State private var peerToTrust: LanPeerDTO?
    @State private var loadError: String?
    @State private var confirmation: LanPhoneConfirmation?
    #if os(iOS)
    @State private var connectedPeer: LanPeerDTO?
    @State private var reconnectingIds: Set<String> = []
    @State private var showsMoreOptions = false
    @State private var searchTimedOut = false
    @Environment(\.openURL) private var openURL
    #endif

    let onEnterSilentMode: (() -> Void)?
    let onOpenGallery: ((GalleryDTO) -> Void)?

    public init(
        client: JHenTaiBridgeClient,
        navModel: JHenTaiNavigationModel,
        onEnterSilentMode: (() -> Void)? = nil,
        onOpenGallery: ((GalleryDTO) -> Void)? = nil
    ) {
        self.client = client
        self.navModel = navModel
        self.onEnterSilentMode = onEnterSilentMode
        self.onOpenGallery = onOpenGallery
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            if let status {
                #if os(iOS)
                phoneSections(status)
                #else
                Section {
                    Button {
                        Task {
                            do {
                                if !status.enabled {
                                    _ = try await client.setLanEnabled(true)
                                }
                                _ = try await client.setLanSilentMode(true)
                                if let onEnterSilentMode {
                                    onEnterSilentMode()
                                } else {
                                    navModel.isLanSilentModePresented = true
                                }
                            } catch {
                                client.showLocalToast(error.localizedDescription)
                            }
                        }
                    } label: {
                        Label(l10n.t("lanEnterSilentMode"), systemImage: "moon.stars.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }

                Section(l10n.t("lanHostSettings")) {
                    // A Lite peer is limited in its own permissions, not here for everyone.
        let aiDisabled = status.localIsLite ?? client.isLiteEdition
                    Toggle(
                        l10n.t("enableLanSharing"),
                        isOn: Binding(
                            get: { status.enabled },
                            set: { next in
                                Task {
                                    do {
                                        _ = try await client.setLanEnabled(next)
                                    } catch {
                                        client.showLocalToast(error.localizedDescription)
                                    }
                                    await load()
                                }
                            }
                        )
                    )

                    Toggle(
                        l10n.t("lanHostRole"),
                        isOn: Binding(
                            get: { status.hostRoleEnabled ?? true },
                            set: { next in Task { await updateConfig(hostRoleEnabled: next) } }
                        )
                    )

                    Toggle(
                        l10n.t("lanShareDownloads"),
                        isOn: Binding(
                            get: { status.shareDownloads ?? true },
                            set: { next in Task { await updateConfig(shareDownloads: next) } }
                        )
                    )

                    Toggle(
                        l10n.t("lanShareImageCache"),
                        isOn: Binding(
                            get: { status.shareImageCache ?? true },
                            set: { next in Task { await updateConfig(shareImageCache: next) } }
                        )
                    )

                    Toggle(
                        l10n.t("lanShareTranslationResults"),
                        isOn: Binding(
                            get: { aiDisabled ? false : (status.shareTranslationResults ?? false) },
                            set: { next in Task { await updateConfig(shareTranslationResults: next) } }
                        )
                    )
                    .disabled(aiDisabled)

                    Toggle(
                        l10n.t("lanShareTranslationCompute"),
                        isOn: Binding(
                            get: { aiDisabled ? false : (status.shareTranslationCompute ?? (status.computeWorkerEnabled ?? false)) },
                            set: { next in Task { await updateConfig(shareTranslationCompute: next) } }
                        )
                    )
                    .disabled(aiDisabled)

                    Toggle(
                        l10n.t("lanShareSuperResolutionCompute"),
                        isOn: Binding(
                            get: { aiDisabled ? false : (status.shareSuperResolutionCompute ?? false) },
                            set: { next in Task { await updateConfig(shareSuperResolutionCompute: next) } }
                        )
                    )
                    .disabled(aiDisabled)

                    Toggle(
                        l10n.t("lanShareModelManagement"),
                        isOn: Binding(
                            get: { aiDisabled ? false : (status.shareModelManagement ?? false) },
                            set: { next in Task { await updateConfig(shareModelManagement: next) } }
                        )
                    )
                    .disabled(aiDisabled)

                    Toggle(
                        l10n.t("lanShareOcrCompute"),
                        isOn: Binding(
                            get: { aiDisabled ? false : (status.shareOcrCompute ?? (status.computeWorkerEnabled ?? false)) },
                            set: { next in Task { await updateConfig(shareOcrCompute: next) } }
                        )
                    )
                    .disabled(aiDisabled)

                    if aiDisabled {
                        Text(l10n.t("lanAiDisabledLiteHint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Toggle(
                        l10n.t("lanShareAccountPool"),
                        isOn: Binding(
                            get: { status.shareAccountPool ?? true },
                            set: { next in Task { await updateConfig(shareAccountPool: next) } }
                        )
                    )

                    Toggle(
                        l10n.t("lanShareLoginState"),
                        isOn: Binding(
                            get: { status.shareLoginState ?? false },
                            set: { next in Task { await updateConfig(shareLoginState: next) } }
                        )
                    )

                    Toggle(
                        l10n.t("lanShareApplicationHistory"),
                        isOn: Binding(
                            get: { status.shareApplicationHistory ?? (status.shareReadProgress ?? true) },
                            set: { next in Task { await updateConfig(shareApplicationHistory: next) } }
                        )
                    )

                    Toggle(
                        l10n.t("lanShareApplicationSettings"),
                        isOn: Binding(
                            get: { status.shareApplicationSettings ?? false },
                            set: { next in Task { await updateConfig(shareApplicationSettings: next) } }
                        )
                    )

                    LabeledContent(l10n.t("deviceName"), value: status.deviceName)
                    LabeledContent(
                        l10n.t("server"),
                        value: status.serverRunning ? "\(l10n.t("running")) (:\(status.serverPort ?? 0))" : l10n.t("stopped")
                    )
                }

                if status.enabled, status.hostRoleEnabled == false {
                    Section(l10n.t("lanMigrationSection")) {
                        Button {
                            confirmation = .moveCache
                        } label: {
                            HStack {
                                Label(l10n.t("lanMoveCacheToHost"), systemImage: "internaldrive.fill")
                                if isMovingCache {
                                    Spacer()
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(isMovingCache)

                        Button {
                            confirmation = .migrateModels
                        } label: {
                            HStack {
                                Label(l10n.t("lanMigrateModelsToHost"), systemImage: "cpu.fill")
                                if isMigratingModels {
                                    Spacer()
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(isMigratingModels)

                        Button {
                            confirmation = .migrateDownloads
                        } label: {
                            HStack {
                                Label(l10n.t("lanMigrateDownloadsToHost"), systemImage: "arrow.down.doc.fill")
                                if isMigratingDownloads {
                                    Spacer()
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(isMigratingDownloads)
                    }
                }

                handoffSection(status, showsSync: true)

                pendingSection(status)

                Section("\(l10n.t("discoveredPeers")) (\(status.peers.count))") {
                    if status.peers.isEmpty {
                        Text(l10n.t("noPeers"))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(status.peers) { peer in
                            let matchedTrusted = status.trustedDevices.first(where: { $0.deviceId == peer.peerId })
                            let isConnected = matchedTrusted?.connected == true
                            NavigationLink {
                                LanGalleryListView(client: client, peer: peer, navModel: navModel)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(peer.name)
                                                .font(.subheadline.weight(.semibold))
                                            if isConnected {
                                                Text(l10n.t("lanUiConnected"))
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.green)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.green.opacity(0.14), in: Capsule())
                                            }
                                        }
                                        Text("\(peer.host):\(peer.port)")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if peer.trusted {
                                        Image(systemName: "checkmark.seal.fill")
                                            .foregroundStyle(isConnected ? .green : .secondary)
                                    } else {
                                        Button(l10n.t("trust")) {
                                            peerToTrust = peer
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                    }
                }

                if !status.trustedDevices.isEmpty {
                    Section(l10n.t("trustedDevices")) {
                        ForEach(status.trustedDevices) { device in
                            let isConnected = device.connected == true
                            let matchingPeer = status.peers.first(where: { $0.peerId == device.deviceId })
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(isConnected ? Color.green : Color.secondary.opacity(0.45))
                                            .frame(width: 8, height: 8)
                                        Text(device.name)
                                            .font(.subheadline.weight(.medium))
                                        Text(l10n.t(isConnected ? "lanUiConnected" : "lanUiDisconnected"))
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(isConnected ? .green : .secondary)
                                    }
                                    if let perms = device.permissions, !perms.isEmpty {
                                        Text(lanPermissionNames(perms, l10n: l10n))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    } else if let trustedAt = device.trustedAt {
                                        Text(trustedAt)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if !isConnected, matchingPeer != nil {
                                    Button(l10n.t("lanUiReconnect")) {
                                        Task {
                                            do {
                                                _ = try await client.reconnectLanPeer(deviceId: device.deviceId)
                                            } catch {
                                                client.showLocalToast(error.localizedDescription)
                                            }
                                            await load()
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                                Button(l10n.t("revoke"), role: .destructive) {
                                    confirmation = .revoke(device)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
                #endif
            } else if let loadError, !isLoading {
                Section {
                    Text(l10n.t("lanUiLoadFailed"))
                    Text(loadError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(l10n.t("retry")) { Task { await load() } }
                        .frame(minHeight: 44)
                }
            } else {
                ProgressView(l10n.t("loading"))
            }
        }
        .navigationTitle(l10n.t("lanHandoffAndSharing"))
        .sheet(item: $peerToTrust.gated(by: client.isLocked)) { peer in
            #if os(iOS)
            LanSyncOptionsSheet(
                client: client, peer: peer,
                savedPermissions: status?.trustedDevices.first(where: { $0.deviceId == peer.peerId })?.permissions
            ) { permissions in
                peerToTrust = nil
                Task { await load() }
                if permissions.contains("downloads") { connectedPeer = peer }
            }
            #else
            LanTrustPermissionSheet(client: client, peer: peer) {
                peerToTrust = nil
                Task { await load() }
            }
            #endif
        }
        #if os(iOS)
        .navigationDestination(item: $connectedPeer) { peer in
            LanGalleryListView(
                client: client,
                peer: peer,
                navModel: navModel,
                onOpenGallery: onOpenGallery
            )
        }
        .onChange(of: client.incomingPairingRequest?.id) { _, requestId in
            if requestId == nil { Task { await load() } }
        }
        #endif
        .alert(
            confirmationTitle,
            isPresented: Binding(
                get: { confirmation != nil && !client.isLocked },
                set: { if !$0 { confirmation = nil } }
            ),
            presenting: confirmation
        ) { pendingConfirmation in
            confirmationButtons(pendingConfirmation)
        } message: { pendingConfirmation in
            Text(confirmationMessage(pendingConfirmation))
        }
        .refreshable { await load() }
        .onReceive(client.$lastSettingsChange) { change in
            guard change?.section == "lan" else { return }
            Task { await load() }
        }
        .task {
            await load()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { break }
                // A failed poll keeps the last good status on screen.
                do {
                    status = try await client.getLanStatus()
                    loadError = nil
                } catch {
                    if status == nil { loadError = error.localizedDescription }
                }
            }
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            status = try await client.getLanStatus()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
            if status != nil { client.showLocalToast(error.localizedDescription) }
        }
    }

    @ViewBuilder
    private func handoffSection(_ status: LanStatusDTO, showsSync: Bool) -> some View {
        let l10n = client.l10n
        let items = status.handoffItems ?? []
        Section(l10n.t("lanHandoffSection")) {
            if items.isEmpty {
                Text(l10n.t("lanNoHandoffItems"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items) { item in
                    HStack(spacing: 12) {
                        EHNativeImage(
                            url: item.coverUrl,
                            galleryId: item.gid,
                            maxPixelSize: 240
                        )
                        .frame(width: 48, height: 68)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            Text("\(item.deviceName) · \(l10n.t("pagePrefix")) \(item.pageIndex + 1)\(item.totalPages.map { "/\($0)" } ?? "")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 4)

                        Button(l10n.t("lanContinueReading")) {
                            let host = client.bootstrapState.site == "EX" ? "https://exhentai.org" : "https://e-hentai.org"
                            navModel.openReader(
                                ReaderLaunchRequest(
                                    source: .online,
                                    gid: item.gid,
                                    token: item.token,
                                    galleryUrl: "\(host)/g/\(item.gid)/\(item.token)/",
                                    title: item.title,
                                    initialIndex: item.pageIndex,
                                    pageCount: item.totalPages
                                )
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        #if os(macOS)
                        .controlSize(.small)
                        #else
                        .controlSize(.large)
                        #endif
                    }
                    .padding(.vertical, 2)
                }
            }

            if showsSync {
                syncHandoffButton
            }
        }
    }

    private var syncHandoffButton: some View {
        let l10n = client.l10n
        return Button {
            Task { await syncHandoff() }
        } label: {
            HStack {
                Label(l10n.t("lanSyncNow"), systemImage: "arrow.triangle.2.circlepath")
                Spacer()
                if isSyncingHandoff {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .disabled(isSyncingHandoff)
    }

    @ViewBuilder
    private func pendingSection(_ status: LanStatusDTO) -> some View {
        let l10n = client.l10n
        let pending = status.pendingPairingRequests ?? []
        if !pending.isEmpty {
            Section(l10n.t("lanPendingRequests")) {
                ForEach(pending) { req in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(req.deviceName)
                                .font(.subheadline.weight(.semibold))
                            Text(req.host)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            if let code = req.formattedCode {
                                Text(code)
                                    .font(.title3.monospacedDigit().weight(.semibold))
                                Text(l10n.t("lanPairingCodeHint"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else if req.isLegacy {
                                Text(l10n.t("lanLegacyPairingWarning"))
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }
                        Spacer()
                        Button(l10n.t(req.isLegacy ? "lanLegacyPairingContinue"
                                       : (req.isOutgoing ? "lanPairingCodeMatches" : "lanAllow"))) {
                            #if os(iOS)
                            if !req.isOutgoing {
                                client.incomingPairingRequest = req
                                return
                            }
                            #endif
                            Task {
                                do {
                                    _ = try await client.respondLanPairingRequest(
                                        requestId: req.requestId,
                                        approve: true,
                                        permissions: req.isOutgoing ? nil : req.permissions,
                                        acceptInsecureLegacy: req.isLegacy
                                    )
                                } catch {
                                    client.showLocalToast(error.localizedDescription)
                                }
                                await load()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        #if os(macOS)
                        .controlSize(.small)
                        #else
                        .controlSize(.large)
                        #endif

                        Button(l10n.t("lanDecline"), role: .destructive) {
                            Task {
                                do {
                                    _ = try await client.respondLanPairingRequest(
                                        requestId: req.requestId,
                                        approve: false
                                    )
                                } catch {
                                    client.showLocalToast(error.localizedDescription)
                                }
                                await load()
                            }
                        }
                        .buttonStyle(.bordered)
                        #if os(macOS)
                        .controlSize(.small)
                        #else
                        .controlSize(.large)
                        #endif
                    }
                }
            }
        }
    }

    #if os(iOS)
    // MARK: - iPhone layout

    @ViewBuilder
    private func phoneSections(_ status: LanStatusDTO) -> some View {
        let l10n = client.l10n
        let card = LanStatusCard.make(enabled: status.enabled, devices: status.trustedDevices)

        statusCardSection(card)

        if status.enabled {
            pendingSection(status)
            nearbySection(status)
            if !(status.handoffItems ?? []).isEmpty {
                handoffSection(status, showsSync: false)
            }
            if status.trustedDevices.count > 1 {
                Section(l10n.t("trustedDevices")) {
                    ForEach(status.trustedDevices) { device in
                        pairedRow(device)
                    }
                }
            }
            Section {
                DisclosureGroup(l10n.t("lanUiMoreOptions"), isExpanded: $showsMoreOptions) {
                    moreOptions(status)
                }
                .frame(minHeight: 44)
            }
        }
    }

    private func statusCardSection(_ card: LanStatusCard) -> some View {
        let l10n = client.l10n
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(card.title ?? l10n.t(card.titleKey ?? "lanSharing"))
                    .font(.title3.weight(.semibold))
                if card.device != nil {
                    statusLine(card.state)
                }
                Text(l10n.t(card.messageKey))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)

            if let action = card.action {
                let busy = card.state == .connecting
                    || (card.device.map { reconnectingIds.contains($0.deviceId) } ?? false)
                Button {
                    perform(action, device: card.device)
                } label: {
                    HStack(spacing: 8) {
                        if busy && action == .reconnect {
                            ProgressView()
                        }
                        Text(l10n.t(actionKey(action)))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy && action == .reconnect)
            }
        }
    }

    private func statusLine(_ state: LanStatusCard.State) -> some View {
        let text = client.l10n.t(LanStatusCard.statusKey(state))
        let color: Color = state == .connected ? .green : (state == .connecting ? .orange : .secondary)
        return HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .accessibilityLabel(text)
            Text(text)
                .font(.subheadline)
                .accessibilityHidden(true)
        }
    }

    private func actionKey(_ action: LanStatusCard.Action) -> String {
        switch action {
        case .enableLan: return "lanUiEnable"
        case .browse: return "lanUiBrowse"
        case .reconnect: return "lanUiReconnect"
        case .rePair: return "lanUiRePair"
        }
    }

    private func perform(_ action: LanStatusCard.Action, device: LanTrustedDeviceDTO?) {
        switch action {
        case .enableLan:
            Task { await setEnabled(true) }
        case .browse:
            if let device { browse(device) }
        case .reconnect:
            if let device { Task { await reconnect(device) } }
        case .rePair:
            if let device { confirmation = .rePair(device) }
        }
    }

    private func browse(_ device: LanTrustedDeviceDTO) {
        // The gallery list only needs the id and name, so a connected host
        // that dropped out of discovery can still be browsed.
        connectedPeer = status?.peers.first(where: { $0.peerId == device.deviceId })
            ?? LanPeerDTO(peerId: device.deviceId, name: device.name, host: "", port: 0,
                          trusted: true, galleryCount: nil)
    }

    private func setEnabled(_ enabled: Bool) async {
        do {
            _ = try await client.setLanEnabled(enabled)
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
        await load()
    }

    private func reconnect(_ device: LanTrustedDeviceDTO) async {
        guard !reconnectingIds.contains(device.deviceId) else { return }
        reconnectingIds.insert(device.deviceId)
        defer { reconnectingIds.remove(device.deviceId) }
        do {
            let result = try await client.reconnectLanPeer(deviceId: device.deviceId)
            if !result.connected {
                client.showLocalToast(client.t(LanStatusCard.issueMessageKey(result.issue)))
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
        await load()
    }

    private func forget(_ device: LanTrustedDeviceDTO, thenPairAgain: Bool) async {
        do {
            _ = try await client.revokeLanPeer(deviceId: device.deviceId)
            if thenPairAgain {
                client.showLocalToast(client.t("lanUiRePairNext"))
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
        await load()
    }

    @ViewBuilder
    private func nearbySection(_ status: LanStatusDTO) -> some View {
        let l10n = client.l10n
        let pairedIds = Set(status.trustedDevices.map(\.deviceId))
        let nearby = status.peers.filter { !$0.trusted && !pairedIds.contains($0.peerId) }
        Section(l10n.t("lanUiNearby")) {
            if nearby.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(l10n.t("lanUiSearching"))
                        .foregroundStyle(.secondary)
                }
                .task {
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                    if !Task.isCancelled { searchTimedOut = true }
                }
                .onDisappear { searchTimedOut = false }
                if searchTimedOut {
                    Text(l10n.t("lanUiSearchHint"))
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(l10n.t("lanUiOpenSettings")) {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                    .frame(minHeight: 44)
                }
            } else {
                ForEach(nearby) { peer in
                    Button {
                        peerToTrust = peer
                    } label: {
                        Label(peer.name, systemImage: "desktopcomputer")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                }
            }
        }
    }

    private func pairedRow(_ device: LanTrustedDeviceDTO) -> some View {
        let state = LanStatusCard.state(of: device)
        let rePair = state == .disconnected && LanStatusCard.needsRePair(LanStatusCard.issue(of: device))
        let action: LanStatusCard.Action = state == .connected ? .browse : (rePair ? .rePair : .reconnect)
        let busy = state == .connecting || reconnectingIds.contains(device.deviceId)
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(device.name)
                statusLine(state)
            }
            Spacer()
            if busy {
                ProgressView()
            } else {
                Button(client.l10n.t(actionKey(action))) {
                    perform(action, device: device)
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
            }
        }
    }

    @ViewBuilder
    private func moreOptions(_ status: LanStatusDTO) -> some View {
        let l10n = client.l10n
        Toggle(
            l10n.t("enableLanSharing"),
            isOn: Binding(
                get: { status.enabled },
                set: { next in Task { await setEnabled(next) } }
            )
        )
        configToggle("lanHostRole", status.hostRoleEnabled ?? true) { await updateConfig(hostRoleEnabled: $0) }
        if status.hostRoleEnabled == false {
            configToggle("lanZeroStorage", status.zeroStorage ?? false) { await updateConfig(zeroStorage: $0) }
            Text(l10n.t("lanZeroStorageHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        // A Lite peer is limited in its own permissions, not here for everyone.
        let aiDisabled = status.localIsLite ?? client.isLiteEdition
        configToggle("lanShareDownloads", status.shareDownloads ?? true) { await updateConfig(shareDownloads: $0) }
        configToggle("lanShareImageCache", status.shareImageCache ?? true) { await updateConfig(shareImageCache: $0) }
        configToggle("lanShareTranslationResults", aiDisabled ? false : (status.shareTranslationResults ?? false)) {
            await updateConfig(shareTranslationResults: $0)
        }
        .disabled(aiDisabled)
        configToggle("lanShareTranslationCompute", aiDisabled ? false : (status.shareTranslationCompute ?? (status.computeWorkerEnabled ?? false))) {
            await updateConfig(shareTranslationCompute: $0)
        }
        .disabled(aiDisabled)
        configToggle("lanShareOcrCompute", aiDisabled ? false : (status.shareOcrCompute ?? (status.computeWorkerEnabled ?? false))) {
            await updateConfig(shareOcrCompute: $0)
        }
        .disabled(aiDisabled)
        configToggle("lanShareSuperResolutionCompute", aiDisabled ? false : (status.shareSuperResolutionCompute ?? false)) {
            await updateConfig(shareSuperResolutionCompute: $0)
        }
        .disabled(aiDisabled)
        configToggle("lanShareModelManagement", aiDisabled ? false : (status.shareModelManagement ?? false)) {
            await updateConfig(shareModelManagement: $0)
        }
        .disabled(aiDisabled)
        if aiDisabled {
            Text(l10n.t("lanAiDisabledLiteHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        configToggle("lanShareAccountPool", status.shareAccountPool ?? true) { await updateConfig(shareAccountPool: $0) }
        configToggle("lanShareLoginState", status.shareLoginState ?? false) { await updateConfig(shareLoginState: $0) }
        configToggle("lanShareApplicationHistory", status.shareApplicationHistory ?? (status.shareReadProgress ?? true)) {
            await updateConfig(shareApplicationHistory: $0)
        }
        configToggle("lanShareApplicationSettings", status.shareApplicationSettings ?? false) {
            await updateConfig(shareApplicationSettings: $0)
        }

        LabeledContent(l10n.t("deviceName"), value: status.deviceName)
        LabeledContent(
            l10n.t("server"),
            value: status.serverRunning ? "\(l10n.t("running")) (:\(status.serverPort ?? 0))" : l10n.t("stopped")
        )
        LabeledContent(l10n.t("lanUiSent"), value: byteText(status.sentBytes ?? 0))
        LabeledContent(l10n.t("lanUiReceived"), value: byteText(status.receivedBytes ?? 0))

        syncHandoffButton
            .frame(minHeight: 44)

        if status.hostRoleEnabled == false {
            migrationButton("lanMoveCacheToHost", busy: isMovingCache, confirm: .moveCache)
            migrationButton("lanMigrateModelsToHost", busy: isMigratingModels, confirm: .migrateModels)
            migrationButton("lanMigrateDownloadsToHost", busy: isMigratingDownloads, confirm: .migrateDownloads)
        }

        ForEach(status.trustedDevices) { device in
            let peer = status.peers.first(where: { $0.peerId == device.deviceId })
            VStack(alignment: .leading, spacing: 4) {
                Text(device.name)
                    .font(.subheadline.weight(.semibold))
                if let permissions = device.permissions, !permissions.isEmpty {
                    Text(lanPermissionNames(permissions, l10n: l10n))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Button(l10n.t("lanSyncOptionsTitle")) {
                peerToTrust = peer
            }
            .frame(minHeight: 44)
            .disabled(peer == nil)
            Button(l10n.t("lanUiForget"), role: .destructive) {
                confirmation = .forget(device)
            }
            .frame(minHeight: 44)
        }
    }

    private func configToggle(_ key: String, _ value: Bool, save: @escaping @MainActor (Bool) async -> Void) -> some View {
        Toggle(
            client.l10n.t(key),
            isOn: Binding(
                get: { value },
                set: { next in Task { await save(next) } }
            )
        )
    }

    private func migrationButton(_ key: String, busy: Bool, confirm: LanPhoneConfirmation) -> some View {
        Button {
            confirmation = confirm
        } label: {
            HStack {
                Text(client.l10n.t(key))
                if busy {
                    Spacer()
                    ProgressView()
                }
            }
            .frame(minHeight: 44)
        }
        .disabled(busy)
    }

    private func byteText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
    }
    #endif

    private var confirmationTitle: String {
        switch confirmation {
        case .rePair(let device), .forget(let device), .revoke(let device): return device.name
        case .moveCache: return client.t("lanMoveCacheToHost")
        case .migrateModels: return client.t("lanMigrateModelsToHost")
        case .migrateDownloads: return client.t("lanMigrateDownloadsToHost")
        case nil: return ""
        }
    }

    private func confirmationMessage(_ confirmation: LanPhoneConfirmation) -> String {
        switch confirmation {
        case .rePair: return client.t("lanUiRePairConfirm")
        case .forget: return client.t("lanUiForgetConfirm")
        case .revoke: return client.t("lanRevokeConfirm")
        case .moveCache, .migrateModels, .migrateDownloads: return client.t("lanUiMigrateConfirm")
        }
    }

    @ViewBuilder
    private func confirmationButtons(_ confirmation: LanPhoneConfirmation) -> some View {
        switch confirmation {
        case .rePair(let device):
            #if os(iOS)
            Button(client.t("lanUiRePair"), role: .destructive) {
                Task { await forget(device, thenPairAgain: true) }
            }
            #else
            EmptyView()
            #endif
        case .forget(let device):
            #if os(iOS)
            Button(client.t("lanUiForget"), role: .destructive) {
                Task { await forget(device, thenPairAgain: false) }
            }
            #else
            EmptyView()
            #endif
        case .revoke(let device):
            Button(client.t("revoke"), role: .destructive) {
                Task { await revoke(device) }
            }
        case .moveCache:
            Button(client.t("lanUiContinue")) { Task { await moveCache() } }
        case .migrateModels:
            Button(client.t("lanUiContinue")) { Task { await migrateModels() } }
        case .migrateDownloads:
            Button(client.t("lanUiContinue")) { Task { await migrateDownloads() } }
        }
        Button(client.t("cancel"), role: .cancel) {}
    }

    private func revoke(_ device: LanTrustedDeviceDTO) async {
        do {
            _ = try await client.revokeLanPeer(deviceId: device.deviceId)
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
        await load()
    }

    private func moveCache() async {
        guard !isMovingCache else { return }
        isMovingCache = true
        defer { isMovingCache = false }
        do {
            let result = try await client.moveCacheToHost()
            if result.ok {
                await imageLoader?.clearCache()
                client.showLocalToast(client.l10n.lanCacheMoved(result.movedCount ?? 0))
            } else {
                client.showLocalToast(client.t(result.message ?? "lanCacheMoveFailed"))
            }
        } catch {
            client.showLocalToast(client.t("lanCacheMoveFailed"))
        }
    }

    private func migrateModels() async {
        guard !isMigratingModels else { return }
        isMigratingModels = true
        defer { isMigratingModels = false }
        do {
            let result = try await client.migrateModelsToHost()
            if result.ok {
                if let pending = result.pendingCount, pending > 0 {
                    client.showLocalToast(
                        client.l10n.migrationPending(moved: result.migratedCount ?? 0, pending: pending),
                        isShort: false
                    )
                } else {
                    client.showLocalToast(
                        client.l10n.lanModelsMigrated(
                            result.migratedCount ?? 0,
                            skipped: result.skippedCount ?? 0
                        )
                    )
                }
            } else {
                client.showLocalToast(client.t(result.message ?? "lanMigrateModelsFailed"))
            }
        } catch {
            client.showLocalToast(client.t("lanMigrateModelsFailed"))
        }
    }

    private func migrateDownloads() async {
        guard !isMigratingDownloads else { return }
        isMigratingDownloads = true
        defer { isMigratingDownloads = false }
        do {
            let result = try await client.migrateDownloadsToHost()
            if result.ok {
                if let pending = result.pendingCount, pending > 0 {
                    var message = client.l10n.migrationPending(moved: result.migratedCount ?? 0, pending: pending)
                    if let failed = result.failedCount, failed > 0 {
                        message += "\n" + client.l10n.lanDownloadsMigrated(result.migratedCount ?? 0, failed: failed)
                    }
                    client.showLocalToast(message, isShort: false)
                } else {
                    client.showLocalToast(
                        client.l10n.lanDownloadsMigrated(
                            result.migratedCount ?? 0,
                            failed: result.failedCount ?? 0
                        )
                    )
                }
            } else {
                client.showLocalToast(client.t(result.message ?? "lanMigrateDownloadsFailed"))
            }
        } catch {
            client.showLocalToast(client.t("lanMigrateDownloadsFailed"))
        }
    }

    private func updateConfig(
        hostRoleEnabled: Bool? = nil,
        zeroStorage: Bool? = nil,
        shareDownloads: Bool? = nil,
        shareImageCache: Bool? = nil,
        shareTranslationResults: Bool? = nil,
        shareTranslationCompute: Bool? = nil,
        shareOcrCompute: Bool? = nil,
        shareLoginState: Bool? = nil,
        shareApplicationHistory: Bool? = nil,
        shareApplicationSettings: Bool? = nil,
        shareSuperResolutionCompute: Bool? = nil,
        shareModelManagement: Bool? = nil,
        shareAccountPool: Bool? = nil
    ) async {
        do {
            let res = try await client.updateLanConfig(
                hostRoleEnabled: hostRoleEnabled,
                zeroStorage: zeroStorage,
                shareDownloads: shareDownloads,
                shareImageCache: shareImageCache,
                shareTranslationResults: shareTranslationResults,
                shareTranslationCompute: shareTranslationCompute,
                shareOcrCompute: shareOcrCompute,
                shareLoginState: shareLoginState,
                shareApplicationHistory: shareApplicationHistory,
                shareApplicationSettings: shareApplicationSettings,
                shareSuperResolutionCompute: shareSuperResolutionCompute,
                shareModelManagement: shareModelManagement,
                shareAccountPool: shareAccountPool
            )
            if let updated = res.status {
                status = updated
            } else {
                await load()
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
            await load()
        }
    }

    private func syncHandoff() async {
        isSyncingHandoff = true
        defer { isSyncingHandoff = false }
        do {
            let res = try await client.triggerLanHandoffSync()
            await load()
            client.showLocalToast("\(client.t("lanSyncNow")): \(res.syncedCount)")
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}

/// Permission selection sheet when trusting a discovered LAN peer.
@available(iOS 26.0, macOS 26.0, *)
public struct LanTrustPermissionSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let peer: LanPeerDTO
    public let onTrusted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var permDownloads = true
    @State private var permImageCache = true
    @State private var permTranslationResults = false
    @State private var permTranslationCompute = false
    @State private var permOcrCompute = false
    @State private var permSuperResolutionCompute = true
    @State private var permModelManagement = false
    @State private var permLoginState = false
    @State private var permApplicationHistory = true
    @State private var permApplicationSettings = false
    @State private var permSyncAccountPool = true
    @State private var isSubmitting = false

    private var aiDisabled: Bool {
        client.isLiteEdition || peer.isLiteEdition == true
    }

    public init(client: JHenTaiBridgeClient, peer: LanPeerDTO, onTrusted: @escaping () -> Void) {
        self.client = client
        self.peer = peer
        self.onTrusted = onTrusted
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            JHSettingsForm {
                Section(peer.name) {
                    Toggle(l10n.t("lanPermDownloads"), isOn: $permDownloads)
                    Toggle(l10n.t("lanPermImageCache"), isOn: $permImageCache)
                    Toggle(l10n.t("lanPermTranslationResults"), isOn: aiDisabled ? .constant(false) : $permTranslationResults)
                        .disabled(aiDisabled)
                    Toggle(l10n.t("lanPermTranslationCompute"), isOn: aiDisabled ? .constant(false) : $permTranslationCompute)
                        .disabled(aiDisabled)
                    Toggle(l10n.t("lanPermOcrCompute"), isOn: aiDisabled ? .constant(false) : $permOcrCompute)
                        .disabled(aiDisabled)
                    Toggle(l10n.t("lanPermSuperResolutionCompute"), isOn: aiDisabled ? .constant(false) : $permSuperResolutionCompute)
                        .disabled(aiDisabled)
                    Toggle(l10n.t("lanPermModelManagement"), isOn: aiDisabled ? .constant(false) : $permModelManagement)
                        .disabled(aiDisabled)
                    if aiDisabled {
                        Text(l10n.t("lanAiDisabledLiteHint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Toggle(l10n.t("lanPermLoginState"), isOn: $permLoginState)
                    Toggle(l10n.t("lanPermApplicationHistory"), isOn: $permApplicationHistory)
                    Toggle(l10n.t("lanPermApplicationSettings"), isOn: $permApplicationSettings)
                    Toggle(l10n.t("lanPermSyncAccountPool"), isOn: $permSyncAccountPool)
                }
            }
            .navigationTitle(l10n.t("lanTrustPermissionsTitle"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("lanConfirmTrust")) {
                        Task { await confirm() }
                    }
                    .disabled(isSubmitting)
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
        .modifier(LanOutgoingPairingAlert(client: client))
    }

    private func confirm() async {
        isSubmitting = true
        defer { isSubmitting = false }
        var perms: [String] = []
        if permDownloads { perms.append("downloads") }
        if permImageCache { perms.append("imageCache") }
        if !aiDisabled {
            if permTranslationResults { perms.append("translationResults") }
            if permTranslationCompute { perms.append("translationCompute") }
            if permOcrCompute { perms.append("ocrCompute") }
            if permSuperResolutionCompute { perms.append("superResolutionCompute") }
            if permModelManagement { perms.append("modelManagement") }
        }
        if permLoginState { perms.append("loginState") }
        if permApplicationHistory { perms.append("applicationHistory") }
        if permApplicationSettings { perms.append("applicationSettings") }
        if permSyncAccountPool { perms.append("syncAccountPool") }

        do {
            _ = try await client.trustLanPeer(
                peerId: peer.peerId,
                deviceName: peer.name,
                permissions: perms
            )
            onTrusted()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}

/// Browse galleries shared by a LAN peer and open them directly in `GalleryDetailView` / `ReaderView`.
@available(iOS 26.0, macOS 26.0, *)
public struct LanGalleryListView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let peer: LanPeerDTO
    @ObservedObject var navModel: JHenTaiNavigationModel
    let onOpenGallery: ((GalleryDTO) -> Void)?

    @Environment(\.duoLayoutMetrics) private var duo
    @State private var galleries: [GalleryDTO] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    public init(
        client: JHenTaiBridgeClient,
        peer: LanPeerDTO,
        navModel: JHenTaiNavigationModel,
        onOpenGallery: ((GalleryDTO) -> Void)? = nil
    ) {
        self.client = client
        self.peer = peer
        self.navModel = navModel
        self.onOpenGallery = onOpenGallery
    }

    public var body: some View {
        let l10n = client.l10n
        Group {
            if isLoading && galleries.isEmpty {
                ProgressView(l10n.t("loading"))
            } else if let errorMessage, galleries.isEmpty {
                ContentUnavailableView {
                    Label(l10n.t("unableToReachPeer"), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button(l10n.t("retry")) { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            } else if galleries.isEmpty {
                ContentUnavailableView(
                    l10n.t("noSharedGalleries"),
                    systemImage: "books.vertical",
                    description: Text(peer.name)
                )
            } else {
                ScrollView {
                    let columns = Array(
                        repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                        count: max(2, duo.recommendedGridColumns)
                    )
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(galleries) { gallery in
                            GalleryGridCard(gallery: gallery)
                                .galleryZoomSource(id: gallery.id, cornerRadius: 18)
                                .onTapGesture {
                                    if let onOpenGallery {
                                        onOpenGallery(gallery)
                                    } else {
                                        navModel.openGallery(gallery)
                                    }
                                }
                        }
                    }
                    .padding(16)
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle(peer.name)
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let response = try await client.fetchLanPeerGalleries(peerId: peer.peerId)
            galleries = response.galleries.uniqueGalleries()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
