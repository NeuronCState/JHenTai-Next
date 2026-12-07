import SwiftUI

/// Network Settings hub + Proxy & LAN Sharing subpages.
@available(iOS 26.0, macOS 26.0, *)
public struct NetworkSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel

    @State private var config = NetworkProxyConfigDTO()
    @State private var isLoading = true

    public init(client: JHenTaiBridgeClient, navModel: JHenTaiNavigationModel) {
        self.client = client
        self.navModel = navModel
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("connectivity")) {
                NavigationLink {
                    ProxySettingsView(client: client, config: $config)
                } label: {
                    HStack {
                        Label(l10n.t("proxy"), systemImage: "network.badge.shield.half.filled")
                        Spacer()
                        Text(config.proxyType)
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
                            config.enableDomainFronting = next
                            Task { _ = try? await client.saveProxyConfig(enableDomainFronting: next) }
                        }
                    )
                )

                Toggle(
                    l10n.t("enableSmartCache"),
                    isOn: Binding(
                        get: { config.enableSmartCache },
                        set: { next in
                            config.enableSmartCache = next
                            Task { _ = try? await client.saveProxyConfig(enableSmartCache: next) }
                        }
                    )
                )

                Stepper(
                    "\(l10n.t("smartCacheMax")): \(config.smartCacheMaxSizeMB) MB",
                    value: Binding(
                        get: { config.smartCacheMaxSizeMB },
                        set: { next in
                            config.smartCacheMaxSizeMB = next
                            Task { _ = try? await client.saveProxyConfig(smartCacheMaxSizeMB: next) }
                        }
                    ),
                    in: 64...8192,
                    step: 64
                )
            }

            Section(l10n.t("timeouts")) {
                Stepper(
                    "\(l10n.t("connectTimeout")): \(config.connectTimeout) ms",
                    value: Binding(
                        get: { config.connectTimeout },
                        set: { next in
                            config.connectTimeout = next
                            Task {
                                _ = try? await client.updateDetailedSettingsSection(
                                    "network",
                                    values: ["connectTimeout": .int(next)]
                                )
                            }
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
                            config.receiveTimeout = next
                            Task {
                                _ = try? await client.updateDetailedSettingsSection(
                                    "network",
                                    values: ["receiveTimeout": .int(next)]
                                )
                            }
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
        .task {
            defer { isLoading = false }
            if let loaded = try? await client.getProxyConfig() {
                config = loaded
            }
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
            }

            Section(l10n.t("server")) {
                TextField(l10n.t("proxyAddressHint"), text: $config.proxyAddress)
                TextField(l10n.t("usernameOptional"), text: $username)
                SecureField(
                    config.hasProxyPassword ? l10n.t("passwordSavedHint") : l10n.t("passwordOptional"),
                    text: $password
                )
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
            }
        }
        .navigationTitle(l10n.t("proxy"))
        .onAppear {
            username = config.proxyUsername ?? ""
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            _ = try await client.saveProxyConfig(
                proxyType: config.proxyType,
                proxyAddress: config.proxyAddress,
                proxyUsername: username.isEmpty ? nil : username,
                proxyPassword: password.isEmpty ? nil : password
            )
            client.showLocalToast(client.t("save"))
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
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
    @State private var isSyncingHandoff = false
    @State private var peerToTrust: LanPeerDTO?
    #if os(iOS)
    @State private var connectedPeer: LanPeerDTO?
    #endif

    public init(client: JHenTaiBridgeClient, navModel: JHenTaiNavigationModel) {
        self.client = client
        self.navModel = navModel
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            if let status {
                Section(l10n.t("lanHostSettings")) {
                    Toggle(
                        l10n.t("enableLanSharing"),
                        isOn: Binding(
                            get: { status.enabled },
                            set: { next in
                                Task {
                                    _ = try? await client.setLanEnabled(next)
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

                    #if os(macOS)
                    if status.enabled, (status.hostRoleEnabled ?? true) {
                        Button {
                            Task {
                                _ = try? await client.setLanSilentMode(true)
                                navModel.isLanSilentModePresented = true
                            }
                        } label: {
                            Label(l10n.t("lanEnterSilentMode"), systemImage: "moon.stars")
                        }
                    }
                    #endif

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
                            get: { status.shareTranslationResults ?? false },
                            set: { next in Task { await updateConfig(shareTranslationResults: next) } }
                        )
                    )

                    Toggle(
                        l10n.t("lanShareTranslationCompute"),
                        isOn: Binding(
                            get: { status.shareTranslationCompute ?? (status.computeWorkerEnabled ?? false) },
                            set: { next in Task { await updateConfig(shareTranslationCompute: next) } }
                        )
                    )

                    Toggle(
                        l10n.t("lanShareOcrCompute"),
                        isOn: Binding(
                            get: { status.shareOcrCompute ?? (status.computeWorkerEnabled ?? false) },
                            set: { next in Task { await updateConfig(shareOcrCompute: next) } }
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

                    if status.enabled, status.hostRoleEnabled == false {
                        Button {
                            Task { await moveCache() }
                        } label: {
                            HStack {
                                Text(l10n.t("lanMoveCacheToHost"))
                                if isMovingCache {
                                    Spacer()
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(isMovingCache)
                    }

                    LabeledContent(l10n.t("deviceName"), value: status.deviceName)
                    LabeledContent(
                        l10n.t("server"),
                        value: status.serverRunning ? "\(l10n.t("running")) (:\(status.serverPort ?? 0))" : l10n.t("stopped")
                    )
                }

                // LAN Handoff section
                Section(l10n.t("lanHandoffSection")) {
                    let items = status.handoffItems ?? []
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
                                .controlSize(.small)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Button {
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

                // Pending pairing requests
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
                                }
                                Spacer()
                                Button(l10n.t("lanAllow")) {
                                    #if os(iOS)
                                    client.incomingPairingRequest = req
                                    #else
                                    Task {
                                        _ = try? await client.respondLanPairingRequest(
                                            requestId: req.requestId,
                                            approve: true,
                                            permissions: req.permissions
                                        )
                                        await load()
                                    }
                                    #endif
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button(l10n.t("lanDecline"), role: .destructive) {
                                    Task {
                                        _ = try? await client.respondLanPairingRequest(
                                            requestId: req.requestId,
                                            approve: false
                                        )
                                        await load()
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }

                Section("\(l10n.t("discoveredPeers")) (\(status.peers.count))") {
                    if status.peers.isEmpty {
                        Text(l10n.t("noPeers"))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(status.peers) { peer in
                            #if os(iOS)
                            Button {
                                peerToTrust = peer
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(peer.name).font(.subheadline.weight(.semibold))
                                        Text("\(peer.host):\(peer.port)")
                                            .font(.caption2.monospaced()).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: peer.trusted ? "checkmark.seal.fill" : "link")
                                        .foregroundStyle(peer.trusted ? .green : .secondary)
                                }
                            }
                            #else
                            NavigationLink {
                                LanGalleryListView(client: client, peer: peer, navModel: navModel)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(peer.name)
                                            .font(.subheadline.weight(.semibold))
                                        Text("\(peer.host):\(peer.port)")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if peer.trusted {
                                        Image(systemName: "checkmark.seal.fill")
                                            .foregroundStyle(.green)
                                    } else {
                                        Button(l10n.t("trust")) {
                                            peerToTrust = peer
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                            #endif
                        }
                    }
                }

                if !status.trustedDevices.isEmpty {
                    Section(l10n.t("trustedDevices")) {
                        ForEach(status.trustedDevices) { device in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name)
                                        .font(.subheadline)
                                    if let perms = device.permissions, !perms.isEmpty {
                                        Text(perms.joined(separator: " · "))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    } else if let trustedAt = device.trustedAt {
                                        Text(trustedAt)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button(l10n.t("revoke"), role: .destructive) {
                                    Task {
                                        _ = try? await client.revokeLanPeer(deviceId: device.deviceId)
                                        await load()
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            } else if isLoading {
                ProgressView(l10n.t("loading"))
            }
        }
        .navigationTitle(l10n.t("lanHandoffAndSharing"))
        .sheet(item: $peerToTrust) { peer in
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
            LanGalleryListView(client: client, peer: peer, navModel: navModel)
        }
        .onChange(of: client.incomingPairingRequest?.id) { _, requestId in
            if requestId == nil { Task { await load() } }
        }
        #endif
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        status = try? await client.getLanStatus()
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

    private func updateConfig(
        hostRoleEnabled: Bool? = nil,
        shareDownloads: Bool? = nil,
        shareImageCache: Bool? = nil,
        shareTranslationResults: Bool? = nil,
        shareTranslationCompute: Bool? = nil,
        shareOcrCompute: Bool? = nil,
        shareLoginState: Bool? = nil,
        shareApplicationHistory: Bool? = nil,
        shareApplicationSettings: Bool? = nil
    ) async {
        if let res = try? await client.updateLanConfig(
            hostRoleEnabled: hostRoleEnabled,
            shareDownloads: shareDownloads,
            shareImageCache: shareImageCache,
            shareTranslationResults: shareTranslationResults,
            shareTranslationCompute: shareTranslationCompute,
            shareOcrCompute: shareOcrCompute,
            shareLoginState: shareLoginState,
            shareApplicationHistory: shareApplicationHistory,
            shareApplicationSettings: shareApplicationSettings
        ), let updated = res.status {
            status = updated
        } else {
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
    @State private var permLoginState = false
    @State private var permApplicationHistory = true
    @State private var permApplicationSettings = false
    @State private var isSubmitting = false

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
                    Toggle(l10n.t("lanPermTranslationResults"), isOn: $permTranslationResults)
                    Toggle(l10n.t("lanPermTranslationCompute"), isOn: $permTranslationCompute)
                    Toggle(l10n.t("lanPermOcrCompute"), isOn: $permOcrCompute)
                    Toggle(l10n.t("lanPermLoginState"), isOn: $permLoginState)
                    Toggle(l10n.t("lanPermApplicationHistory"), isOn: $permApplicationHistory)
                    Toggle(l10n.t("lanPermApplicationSettings"), isOn: $permApplicationSettings)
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
    }

    private func confirm() async {
        isSubmitting = true
        defer { isSubmitting = false }
        var perms: [String] = []
        if permDownloads { perms.append("downloads") }
        if permImageCache { perms.append("imageCache") }
        if permTranslationResults { perms.append("translationResults") }
        if permTranslationCompute { perms.append("translationCompute") }
        if permOcrCompute { perms.append("ocrCompute") }
        if permLoginState { perms.append("loginState") }
        if permApplicationHistory { perms.append("applicationHistory") }
        if permApplicationSettings { perms.append("applicationSettings") }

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

    @Environment(\.duoLayoutMetrics) private var duo
    @State private var galleries: [GalleryDTO] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    public init(client: JHenTaiBridgeClient, peer: LanPeerDTO, navModel: JHenTaiNavigationModel) {
        self.client = client
        self.peer = peer
        self.navModel = navModel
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
                                    navModel.openGallery(gallery)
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
