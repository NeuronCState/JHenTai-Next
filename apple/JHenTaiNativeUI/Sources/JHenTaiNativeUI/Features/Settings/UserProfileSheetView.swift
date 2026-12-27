import SwiftUI

/// Dedicated slide-up Login & User Profile sheet presented from the side drawer footer
/// (separate from the Settings tab), styled after native Apple Account sheets.
@available(iOS 26.0, macOS 26.0, *)
public struct UserProfileSheetView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel

    @Environment(\.dismiss) private var dismiss
    @State private var status: AccountStatusDTO?
    @State private var lanStatus: LanStatusDTO?
    @State private var isLoading = true
    @State private var isWorking = false
    @State private var isConfirmingSignOut = false
    @State private var isSyncingHandoff = false
    @State private var trustingPeerIds: Set<String> = []
    @State private var isWebLoginPresented = false
    @State private var isCookieImportPresented = false
    @State private var rawCookieInput = ""
    @State private var sheetError: String?
    @State private var poolRefreshToken = UUID()

    public init(client: JHenTaiBridgeClient, navModel: JHenTaiNavigationModel) {
        self.client = client
        self.navModel = navModel
    }

    private var isLoggedIn: Bool {
        status?.hasLoggedIn ?? client.bootstrapState.hasLoggedIn
    }

    private var displayName: String {
        status?.nickName ?? status?.userName ?? client.bootstrapState.userName ?? client.t("memberFallback")
    }

    private var activeSite: String {
        status?.site ?? client.bootstrapState.site
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            Group {
                if isLoading && status == nil {
                    ProgressView(l10n.t("loading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isLoggedIn {
                    loggedInBody
                } else {
                    loggedOutBody
                }
            }
            .navigationTitle(isLoggedIn ? l10n.t("account") : l10n.t("signIn"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("done")) { dismiss() }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #if os(iOS)
        .sheet(item: $client.incomingPairingRequest.gated(by: client.isLocked)) { request in
            LanSyncOptionsSheet(client: client, request: request) { _ in
                client.incomingPairingRequest = nil
                Task { await reload() }
            }
        }
        #endif
        .sheet(isPresented: $isWebLoginPresented.gated(by: client.isLocked)) {
            NativeWebLoginSheet(client: client) {
                isWebLoginPresented = false
                Task { await reload() }
            }
        }
        .sheet(isPresented: $isCookieImportPresented.gated(by: client.isLocked)) {
            cookieImportSheet
        }
        .task {
            await reload()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { break }
                await client.refreshLanStatus()
                lanStatus = client.cachedLanStatus
            }
        }
    }

    // MARK: - Logged Out

    private var loggedOutBody: some View {
        ScrollView {
            VStack(spacing: 20) {
                Circle()
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 72, height: 72)
                    .overlay {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(.top, 12)

                VStack(spacing: 6) {
                    Text(client.t("signInTitle"))
                        .font(.title3.weight(.semibold))
                    Text(client.t("signInHint"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }

                if let sheetError {
                    Text(sheetError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Button(client.t("retry")) { Task { await reload() } }
                        .buttonStyle(.bordered)
                }

                VStack(spacing: 12) {
                    Button {
                        isWebLoginPresented = true
                    } label: {
                        Label(client.t("webLogin"), systemImage: "safari")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        isCookieImportPresented = true
                    } label: {
                        Label(client.t("cookieLogin"), systemImage: "key.horizontal")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .jhGlassCapsule(interactive: true)

                    NavigationLink {
                        CookieSettingsView(client: client)
                    } label: {
                        Label(client.t("manageCookies"), systemImage: "list.bullet.rectangle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    }

                    NavigationLink {
                        AccountSettingsView(client: client)
                    } label: {
                        Label(client.t("accountPool"), systemImage: "person.2.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 20)

                lanStatusCard
                    .padding(.horizontal, 20)

                if !untrustedPeers.isEmpty {
                    untrustedPeersCard
                        .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }

    private var lanStatusCard: some View {
        let l10n = client.l10n
        let lan = lanStatus ?? client.cachedLanStatus
        let state = lan?.indicatorState ?? .disabled
        let connectedNames = (lan?.trustedDevices ?? [])
            .filter { $0.connected == true }
            .map(\.name)
        let dotColor: Color = switch state {
        case .connected: .green
        case .enabledIdle: .blue
        case .disabled: .red
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(l10n.t("lanHandoffAndSharing"), systemImage: "wifi")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
            }

            Text(
                state == .disabled
                    ? l10n.t("lanOff")
                    : (connectedNames.isEmpty
                        ? l10n.t("lanWaitingConnection")
                        : "\(l10n.t("lanConnectedDevices")): \(connectedNames.joined(separator: "、"))")
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    Task { await syncHandoff() }
                } label: {
                    if isSyncingHandoff {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(l10n.t("lanSyncNow"), systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isSyncingHandoff)

                NavigationLink {
                    LanSharingSettingsView(client: client, navModel: navModel)
                } label: {
                    Text(l10n.t("lanSettingsEntry"))
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                #if os(macOS)
                Button {
                    Task {
                        do {
                            if !(lan?.enabled ?? false) {
                                _ = try await client.setLanEnabled(true)
                            }
                            _ = try await client.setLanSilentMode(true)
                            navModel.isUserProfileSheetPresented = false
                            dismiss()
                            navModel.isLanSilentModePresented = true
                        } catch {
                            client.showLocalToast(error.localizedDescription)
                        }
                    }
                } label: {
                    Label(l10n.t("lanEnterSilentMode"), systemImage: "moon.stars.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                #endif
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jhGlassCard(cornerRadius: 16)
    }

    // MARK: - Logged In

    private var loggedInBody: some View {
        JHSettingsForm {
            if let sheetError {
                Section {
                    Text(sheetError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Button(client.t("retry")) { Task { await reload() } }
                        .buttonStyle(.bordered)
                }
            }
            Section {
                HStack(spacing: 14) {
                    Circle()
                        .fill(Color.accentColor.opacity(0.16))
                        .frame(width: 52, height: 52)
                        .overlay {
                            Text(String(displayName.prefix(1)).uppercased())
                                .font(.title2.weight(.bold))
                                .foregroundStyle(Color.accentColor)
                        }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(displayName)
                            .font(.headline)
                        if let memberId = status?.ipbMemberId {
                            Text("\(client.t("memberId")) #\(memberId)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Text(activeSite == "EX" ? "ExHentai" : "E-Hentai")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section(client.t("site")) {
                Picker(
                    client.t("site"),
                    selection: Binding(
                        get: { activeSite },
                        set: { newSite in
                            Task {
                                do {
                                    _ = try await client.updateSetting(section: "eh", key: "site", value: newSite)
                                    sheetError = nil
                                } catch {
                                    sheetError = error.localizedDescription
                                    client.showLocalToast(error.localizedDescription)
                                }
                                await reload()
                            }
                        }
                    )
                ) {
                    Text("E-Hentai").tag("EH")
                    Text("ExHentai").tag("EX")
                }
                .pickerStyle(.segmented)
            }

            Section(client.t("account")) {
                NavigationLink {
                    TagSetsView(client: client)
                } label: {
                    Label(client.t("myTagSets"), systemImage: "tag.fill")
                }

                NavigationLink {
                    CookieSettingsView(client: client)
                } label: {
                    HStack {
                        Label(client.t("manageCookies"), systemImage: "key.horizontal")
                        Spacer()
                        if let count = status?.cookieCount {
                            Text("\(count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            AccountPoolSectionView(client: client, refreshToken: poolRefreshToken)

            Section(client.t("lanHandoffAndSharing")) {
                let l10n = client.l10n
                let lan = lanStatus ?? client.cachedLanStatus
                let state = lan?.indicatorState ?? .disabled
                let connectedNames = (lan?.trustedDevices ?? [])
                    .filter { $0.connected == true }
                    .map(\.name)
                let activeScopes = activeLanScopes(lan, l10n: l10n)
                let dotColor: Color = switch state {
                case .connected: .green
                case .enabledIdle: .blue
                case .disabled: .red
                }
                let statusLabel: String = switch state {
                case .connected: "\(l10n.t("lanConnectedPeers")) \(lan?.effectiveConnectedPeerCount ?? connectedNames.count) \(l10n.t("devicesUnit"))"
                case .enabledIdle: l10n.t("lanWaitingConnection")
                case .disabled: l10n.t("lanOff")
                }

                LabeledContent(l10n.t("status")) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 8, height: 8)
                        Text(statusLabel)
                    }
                }

                profileDetail(
                    l10n.t("lanConnectedDevices"),
                    value: connectedNames.isEmpty ? l10n.t("lanNoConnectedDevices") : connectedNames.joined(separator: "、")
                )

                #if os(macOS)
                Button {
                    Task {
                        do {
                            if !(lan?.enabled ?? false) {
                                _ = try await client.setLanEnabled(true)
                            }
                            _ = try await client.setLanSilentMode(true)
                            navModel.isUserProfileSheetPresented = false
                            dismiss()
                            navModel.isLanSilentModePresented = true
                        } catch {
                            client.showLocalToast(error.localizedDescription)
                        }
                    }
                } label: {
                    Label(l10n.t("lanEnterSilentMode"), systemImage: "moon.stars.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
                #endif

                if !activeScopes.isEmpty {
                    profileDetail(
                        l10n.t("lanActiveSyncScope"),
                        value: activeScopes.joined(separator: " · ")
                    )
                }

                Button {
                    Task { await syncHandoff() }
                } label: {
                    HStack {
                        Label(l10n.t("lanSyncNow"), systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if isSyncingHandoff {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(isSyncingHandoff)

                NavigationLink {
                    LanSharingSettingsView(client: client, navModel: navModel)
                } label: {
                    Label(l10n.t("lanSettingsEntry"), systemImage: "wifi.circle")
                }
            }

            Section {
                Button(role: .destructive) {
                    isConfirmingSignOut = true
                } label: {
                    HStack {
                        Spacer()
                        if isWorking {
                            ProgressView()
                        } else {
                            Text(client.t("signOut"))
                                .font(.body.weight(.semibold))
                        }
                        Spacer()
                    }
                }
                .disabled(isWorking)
                .confirmationDialog(
                    client.t("signOut"),
                    isPresented: $isConfirmingSignOut.gated(by: client.isLocked),
                    titleVisibility: .visible
                ) {
                    Button(client.t("signOut"), role: .destructive) {
                        Task { await performLogout() }
                    }
                    Button(client.t("cancel"), role: .cancel) {}
                } message: {
                    Text(client.t("signOutConfirm"))
                }
            }

            if !untrustedPeers.isEmpty {
                untrustedPeersFormSection
            }
        }
    }

    private var untrustedPeers: [LanPeerDTO] {
        let lan = lanStatus ?? client.cachedLanStatus
        let trustedIds = Set((lan?.trustedDevices ?? []).map(\.deviceId))
        return (lan?.peers ?? []).filter { !$0.trusted && !trustedIds.contains($0.peerId) }
    }

    private var untrustedPeersCard: some View {
        let l10n = client.l10n
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(l10n.t("lanUntrustedDevices"), systemImage: "desktopcomputer.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(untrustedPeers.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ForEach(untrustedPeers) { peer in
                untrustedPeerRow(peer, l10n: l10n)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jhGlassCard(cornerRadius: 16)
    }

    private var untrustedPeersFormSection: some View {
        let l10n = client.l10n
        return Section(l10n.t("lanUntrustedDevices")) {
            ForEach(untrustedPeers) { peer in
                untrustedPeerRow(peer, l10n: l10n)
            }
        }
    }

    private func untrustedPeerRow(_ peer: LanPeerDTO, l10n: JHL10n) -> some View {
        let isTrusting = trustingPeerIds.contains(peer.peerId)
        return HStack(spacing: 12) {
            Image(systemName: "laptopcomputer.and.iphone")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.name)
                    .font(.subheadline.weight(.medium))
                Text("\(peer.host):\(peer.port)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await trustPeer(peer) }
            } label: {
                if isTrusting {
                    ProgressView().controlSize(.small)
                } else {
                    Text(l10n.t("lanTrustAction"))
                        .font(.caption.weight(.semibold))
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(isTrusting)
        }
        .padding(.vertical, 2)
    }

    private func trustPeer(_ peer: LanPeerDTO) async {
        trustingPeerIds.insert(peer.peerId)
        defer { trustingPeerIds.remove(peer.peerId) }
        do {
            _ = try await client.trustLanPeer(
                peerId: peer.peerId,
                deviceName: peer.name,
                permissions: [
                    "downloads",
                    "imageCache",
                    "translationResults",
                    "translationCompute",
                    "ocrCompute",
                    "loginState",
                    "applicationHistory",
                    "applicationSettings",
                ]
            )
            await client.refreshLanStatus()
            lanStatus = client.cachedLanStatus
            client.showLocalToast("\(client.t("lanTrustAction")): \(peer.name)")
        } catch {
            sheetError = error.localizedDescription
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func profileDetail(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Cookie Import Sheet

    private var cookieImportSheet: some View {
        let l10n = client.l10n
        return NavigationStack {
            JHSettingsForm {
                if let sheetError {
                    Section {
                        Text(sheetError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                Section(l10n.t("pasteCookieHeader")) {
                    TextEditor(text: $rawCookieInput)
                        .frame(minHeight: 120)
                        .font(.caption.monospaced())
                }
                Section {
                    Button(l10n.t("importAndSignIn")) {
                        Task { await importManualCookies() }
                    }
                    .disabled(rawCookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
                }
            }
            .navigationTitle(l10n.t("cookieLogin"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { isCookieImportPresented = false }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium])
    }

    // MARK: - Actions

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            status = try await client.getAccountStatus()
            sheetError = nil
        } catch {
            sheetError = error.localizedDescription
        }
        await client.refreshLanStatus()
        lanStatus = client.cachedLanStatus
        poolRefreshToken = UUID()
    }

    private func activeLanScopes(_ lan: LanStatusDTO?, l10n: JHL10n) -> [String] {
        guard let lan else { return [] }
        var scopes: [String] = []
        if lan.shareDownloads ?? false { scopes.append(l10n.t("lanPermDownloads")) }
        if lan.shareImageCache ?? false { scopes.append(l10n.t("lanPermImageCache")) }
        if lan.shareTranslationResults ?? false { scopes.append(l10n.t("lanPermTranslationResults")) }
        if lan.shareTranslationCompute ?? false { scopes.append(l10n.t("lanPermTranslationCompute")) }
        if lan.shareOcrCompute ?? false { scopes.append(l10n.t("lanPermOcrCompute")) }
        if lan.shareLoginState ?? false { scopes.append(l10n.t("lanPermLoginState")) }
        if (lan.shareApplicationHistory ?? lan.shareReadProgress) ?? false {
            scopes.append(l10n.t("lanPermApplicationHistory"))
        }
        if lan.shareApplicationSettings ?? false { scopes.append(l10n.t("lanPermApplicationSettings")) }
        return scopes
    }

    private func syncHandoff() async {
        isSyncingHandoff = true
        defer { isSyncingHandoff = false }
        do {
            let res = try await client.triggerLanHandoffSync()
            await client.refreshLanStatus()
            lanStatus = client.cachedLanStatus
            client.showLocalToast("\(client.t("lanSyncNow")): \(res.syncedCount)")
        } catch {
            sheetError = error.localizedDescription
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func performLogout() async {
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await client.logoutAccount()
            client.showLocalToast(client.t("signedOut"))
            await reload()
        } catch {
            let message = "\(client.t("logoutFailed")): \(error.localizedDescription)"
            sheetError = message
            client.showLocalToast(message)
        }
    }

    private func importManualCookies() async {
        isWorking = true
        defer { isWorking = false }
        let parsed = AccountSettingsView.parseCookieHeader(rawCookieInput)
        guard !parsed.isEmpty else {
            sheetError = client.t("invalidCookiePairs")
            client.showLocalToast(sheetError ?? "")
            return
        }
        do {
            let res = try await client.loginWithCookies(parsed)
            if res.ok {
                isCookieImportPresented = false
                rawCookieInput = ""
                sheetError = nil
                client.showLocalToast("\(client.t("signedInAs")) \(res.userName ?? client.t("memberFallback"))")
                await reload()
            } else {
                sheetError = client.t("cookieLoginRejected")
                client.showLocalToast(sheetError ?? "")
            }
        } catch {
            let message = "\(client.t("importFailed")): \(error.localizedDescription)"
            sheetError = message
            client.showLocalToast(message)
        }
    }
}
