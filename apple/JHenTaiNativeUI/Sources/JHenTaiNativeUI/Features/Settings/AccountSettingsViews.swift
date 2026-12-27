import Network
import SwiftUI
import WebKit

/// Native Account hub backed by `account.getStatus`, `account.loginWithCookies`,
/// `account.getCookies`, and `account.logout`.
@available(iOS 26.0, macOS 26.0, *)
public struct AccountSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient

    @State private var status: AccountStatusDTO?
    @State private var isLoading = true
    @State private var isWebLoginPresented = false
    @State private var isCookieImportPresented = false
    @State private var rawCookieInput = ""
    @State private var isWorking = false
    @State private var isConfirmingSignOut = false
    @State private var loadError: String?
    @State private var poolRefreshToken = UUID()

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("account")) {
                if let status {
                    LabeledContent(l10n.t("status"), value: status.hasLoggedIn ? l10n.t("signedIn") : l10n.t("guest"))
                    if let userName = status.userName, !userName.isEmpty {
                        LabeledContent(l10n.t("username"), value: userName)
                    }
                    if let nickName = status.nickName, !nickName.isEmpty, nickName != status.userName {
                        LabeledContent(l10n.t("nickname"), value: nickName)
                    }
                    if let memberId = status.ipbMemberId {
                        LabeledContent(l10n.t("memberId"), value: "\(memberId)")
                    }
                    LabeledContent(l10n.t("storedCookies"), value: "\(status.cookieCount)")
                } else if isLoading {
                    ProgressView(l10n.t("loading"))
                } else if let loadError {
                    Text(loadError).foregroundStyle(.red)
                    Button(l10n.t("retry")) { Task { await reload() } }
                }
            }

            Section(l10n.t("activeSite")) {
                Picker(
                    l10n.t("site"),
                    selection: Binding(
                        get: { status?.site ?? client.bootstrapState.site },
                        set: { newSite in
                            Task {
                                do {
                                    _ = try await client.updateSetting(section: "eh", key: "site", value: newSite)
                                } catch {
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

            if let status, status.hasLoggedIn {
                Section {
                    Toggle(
                        isOn: Binding(
                            get: { status.dailyClaim ?? false },
                            set: { next in
                                Task {
                                    do {
                                        _ = try await client.updateDetailedSettingsSection(
                                            "preference",
                                            values: ["showDawnInfo": .bool(next)]
                                        )
                                    } catch {
                                        client.showLocalToast(error.localizedDescription)
                                    }
                                    await reload()
                                }
                            }
                        )
                    ) {
                        Text(l10n.t("showDawnInfo"))
                        Text(status.lastDailyReward ?? l10n.t("dailyClaimHint"))
                    }
                }
            }

            Section(l10n.t("authentication")) {
                Button {
                    isWebLoginPresented = true
                } label: {
                    Label(l10n.t("webLogin"), systemImage: "safari")
                }

                Button {
                    isCookieImportPresented = true
                } label: {
                    Label(l10n.t("importCookies"), systemImage: "key.horizontal")
                }

                NavigationLink {
                    CookieSettingsView(client: client)
                } label: {
                    Label(l10n.t("manageCookies"), systemImage: "list.bullet.rectangle")
                }

                if status?.hasLoggedIn == true {
                    Button(role: .destructive) {
                        isConfirmingSignOut = true
                    } label: {
                        Label(l10n.t("signOut"), systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .disabled(isWorking)
                    .confirmationDialog(
                        l10n.t("signOut"),
                        isPresented: $isConfirmingSignOut.gated(by: client.isLocked),
                        titleVisibility: .visible
                    ) {
                        Button(l10n.t("signOut"), role: .destructive) {
                            Task { await performLogout() }
                        }
                        Button(l10n.t("cancel"), role: .cancel) {}
                    } message: {
                        Text(l10n.t("signOutConfirm"))
                    }
                }
            }

            AccountPoolSectionView(client: client, refreshToken: poolRefreshToken)
        }
        .navigationTitle(l10n.t("account"))
        .sheet(isPresented: $isWebLoginPresented.gated(by: client.isLocked)) {
            NativeWebLoginSheet(client: client) {
                isWebLoginPresented = false
                Task { await reload() }
            }
        }
        .sheet(isPresented: $isCookieImportPresented.gated(by: client.isLocked)) {
            manualCookieImportSheet
        }
        .task {
            await reload()
        }
    }

    private var manualCookieImportSheet: some View {
        let l10n = client.l10n
        return NavigationStack {
            JHSettingsForm {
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
            .navigationTitle(l10n.t("importCookies"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { isCookieImportPresented = false }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium])
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            status = try await client.getAccountStatus()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
        poolRefreshToken = UUID()
    }

    private func performLogout() async {
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await client.logoutAccount()
            client.showLocalToast(client.t("signOut"))
            await reload()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func importManualCookies() async {
        isWorking = true
        defer { isWorking = false }
        let parsed = Self.parseCookieHeader(rawCookieInput)
        guard !parsed.isEmpty else { return }
        do {
            let res = try await client.loginWithCookies(parsed)
            if res.ok {
                isCookieImportPresented = false
                rawCookieInput = ""
                client.showLocalToast(client.t("signedIn"))
                await reload()
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    /// Parses a semicolon-separated HTTP Cookie header into `BridgeCookieDTO`s.
    internal static func parseCookieHeader(_ header: String) -> [BridgeCookieDTO] {
        header
            .split(separator: ";")
            .compactMap { part in
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let eq = trimmed.firstIndex(of: "=") else { return nil }
                let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, !value.isEmpty else { return nil }
                return BridgeCookieDTO(name: name, value: value, domain: ".e-hentai.org", path: "/")
            }
    }
}

/// Reusable Multi-Account Pool `Section` embedded in both `AccountSettingsView`
/// and `UserProfileSheetView`.
@available(iOS 26.0, macOS 26.0, *)
public struct AccountPoolSectionView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public var refreshToken: UUID = UUID()

    @State private var pool: AccountPoolSnapshotDTO?
    @State private var isPoolWorking = false
    @State private var isPoolWebLoginPresented = false
    @State private var isPoolCookieImportPresented = false
    @State private var poolCookieInput = ""
    @State private var pendingRemoveSlot: AccountPoolSlotDTO?

    public init(client: JHenTaiBridgeClient, refreshToken: UUID = UUID()) {
        self.client = client
        self.refreshToken = refreshToken
    }

    public var body: some View {
        let l10n = client.l10n
        let snapshot = pool ?? .empty
        let isAtLimit = snapshot.totalCount >= snapshot.maxAccounts

        Section {
            if snapshot.accounts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(l10n.t("accountPoolEmpty"))
                        .font(.subheadline.weight(.medium))
                    Text(l10n.t("accountPoolEmptyHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(snapshot.accounts) { slot in
                    accountPoolRow(slot)
                }
            }

            Button {
                isPoolWebLoginPresented = true
            } label: {
                Label(l10n.t("accountPoolAddByWebView"), systemImage: "person.badge.plus")
            }
            .disabled(isAtLimit || isPoolWorking)

            Button {
                isPoolCookieImportPresented = true
            } label: {
                Label(l10n.t("accountPoolAddByCookie"), systemImage: "key.horizontal")
            }
            .disabled(isAtLimit || isPoolWorking)

            if isAtLimit {
                Text(l10n.t("accountPoolLimitReached"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !snapshot.accounts.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        Task { await performPoolAction("claimDaily", force: true, toastKey: "accountPoolClaimed") }
                    } label: {
                        Label(l10n.t("accountPoolClaimAll"), systemImage: "gift")
                    }
                    .disabled(isPoolWorking)

                    Spacer()

                    Button {
                        Task { await performPoolAction("refresh") }
                    } label: {
                        Label(l10n.t("accountPoolRefreshAll"), systemImage: "arrow.clockwise")
                    }
                    .disabled(isPoolWorking)
                }
                .buttonStyle(.borderless)
            }
        } header: {
            HStack {
                Text(l10n.t("accountPool"))
                Spacer()
                Text("\(snapshot.totalCount)/\(snapshot.maxAccounts)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $isPoolWebLoginPresented.gated(by: client.isLocked)) {
            AccountPoolWebLoginSheet(client: client) { updatedPool in
                pool = updatedPool
                isPoolWebLoginPresented = false
                Task { await reloadPool() }
            }
        }
        .sheet(isPresented: $isPoolCookieImportPresented.gated(by: client.isLocked)) {
            poolCookieImportSheet
        }
        .confirmationDialog(
            l10n.t("delete"),
            isPresented: Binding(
                get: { pendingRemoveSlot != nil && !client.isLocked },
                set: { if !$0 { pendingRemoveSlot = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let slot = pendingRemoveSlot {
                Button(l10n.t("delete"), role: .destructive) {
                    pendingRemoveSlot = nil
                    Task { await performPoolAction("remove", id: slot.id, toastKey: "accountPoolRemoved") }
                }
            }
            Button(l10n.t("cancel"), role: .cancel) {
                pendingRemoveSlot = nil
            }
        } message: {
            Text(l10n.t("accountPoolRemoveConfirm"))
        }
        .task(id: refreshToken) {
            await reloadPool()
        }
    }

    private func accountPoolRow(_ slot: AccountPoolSlotDTO) -> some View {
        let l10n = client.l10n
        let displayName: String = {
            if let name = slot.userName, !name.isEmpty { return name }
            if let uid = slot.ipbMemberId { return "ID \(uid)" }
            return "#\(slot.slotNumber)"
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text("#\(slot.slotNumber)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(slot.isPrimary ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.14))
                    .foregroundStyle(slot.isPrimary ? Color.accentColor : Color.primary)
                    .clipShape(Capsule())

                Text(displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                if slot.isPrimary {
                    Text(l10n.t("accountPoolPrimaryBadge"))
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                }

                Text(slot.hasIgneous ? "EX" : "EH")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background((slot.hasIgneous ? Color.purple : Color.blue).opacity(0.14))
                    .foregroundStyle(slot.hasIgneous ? Color.purple : Color.blue)
                    .clipShape(Capsule())

                Spacer()

                Text(poolStatusLabel(slot.status))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(poolStatusColor(slot.status))
            }

            HStack(spacing: 10) {
                if let uid = slot.ipbMemberId {
                    Text("UID \(uid)")
                }
                Text("\(l10n.t("accountPoolCredits")): \(slot.credits.map { $0.formatted() } ?? "—")")
                Text("\(l10n.t("accountPoolGP")): \(slot.gp.map { $0.formatted() } ?? "—")")
                if let used = slot.imageLimitUsed, let maxLimit = slot.imageLimitMax, maxLimit > 0 {
                    Text("\(l10n.t("accountPoolImageLimit")): \(used)/\(maxLimit)")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Image(systemName: "network")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let routeLabel = boundRouteLabel(slot) {
                    Text(routeLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(l10n.t("accountPoolNoRoute"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let day = slot.lastClaimUtcDay, !day.isEmpty {
                    Spacer()
                    Text(day)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            HStack(spacing: 12) {
                if !slot.isPrimary {
                    Toggle(
                        l10n.t("enabled"),
                        isOn: Binding(
                            get: { slot.enabled },
                            set: { next in
                                Task { await performPoolAction("setEnabled", id: slot.id, enabled: next) }
                            }
                        )
                    )
                    .labelsHidden()
                    .controlSize(.small)
                    .disabled(isPoolWorking)
                }

                Spacer()

                Button {
                    Task { await performPoolAction("claimDaily", id: slot.id, force: true, toastKey: "accountPoolClaimed") }
                } label: {
                    Label(l10n.t("accountPoolClaimDaily"), systemImage: "gift")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(isPoolWorking)

                Button {
                    Task { await exchangeSlotCreditsToGp(slot) }
                } label: {
                    Label(l10n.t("accountPoolExchangeNow"), systemImage: "arrow.left.arrow.right.circle")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(isPoolWorking)

                Button {
                    Task { await performPoolAction("refresh", id: slot.id) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(l10n.t("refresh"))
                .disabled(isPoolWorking)

                if !slot.isPrimary {
                    Button(role: .destructive) {
                        pendingRemoveSlot = slot
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(l10n.t("delete"))
                    .disabled(isPoolWorking)
                }
            }

            Toggle(
                isOn: Binding(
                    get: { slot.autoExchangeCreditsToGp },
                    set: { next in
                        Task { await performPoolAction("setAutoExchange", id: slot.id, enabled: next) }
                    }
                )
            ) {
                Text(l10n.t("accountPoolAutoExchange"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .controlSize(.small)
            .disabled(isPoolWorking)
        }
        .padding(.vertical, 4)
    }

    private func boundRouteLabel(_ slot: AccountPoolSlotDTO) -> String? {
        let primary = slot.boundNodeName ?? slot.boundRouteId
        switch (primary, slot.boundExitIp) {
        case let (name?, ip?) where !name.isEmpty && !ip.isEmpty:
            return "\(name) (\(ip))"
        case let (name?, _) where !name.isEmpty:
            return name
        case let (_, ip?) where !ip.isEmpty:
            return ip
        default:
            return nil
        }
    }

    private func poolStatusLabel(_ raw: String) -> String {
        let l10n = client.l10n
        switch raw {
        case "active": return l10n.t("accountPoolStatusActive")
        case "disabled": return l10n.t("accountPoolStatusDisabled")
        case "cooldown": return l10n.t("accountPoolStatusCooldown")
        case "banned": return l10n.t("accountPoolStatusBanned")
        case "authExpired": return l10n.t("accountPoolStatusAuthExpired")
        case "noRoute": return l10n.t("accountPoolStatusNoRoute")
        default: return raw
        }
    }

    private func poolStatusColor(_ raw: String) -> Color {
        switch raw {
        case "active": return .green
        case "cooldown", "noRoute": return .orange
        case "banned", "authExpired": return .red
        default: return .secondary
        }
    }

    private var poolCookieImportSheet: some View {
        let l10n = client.l10n
        return NavigationStack {
            JHSettingsForm {
                Section(l10n.t("accountPoolCookieHint")) {
                    TextEditor(text: $poolCookieInput)
                        .frame(minHeight: 120)
                        .font(.caption.monospaced())
                }
                Section {
                    Button(l10n.t("accountPoolAddAction")) {
                        Task { await importPoolManualCookies() }
                    }
                    .disabled(poolCookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPoolWorking)
                }
            }
            .navigationTitle(l10n.t("accountPoolAddByCookie"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { isPoolCookieImportPresented = false }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium])
    }

    private func reloadPool() async {
        if let loaded = try? await client.getAccountPool() {
            pool = loaded
        }
    }

    private func performPoolAction(
        _ action: String,
        id: String? = nil,
        enabled: Bool? = nil,
        force: Bool? = nil,
        toastKey: String? = nil
    ) async {
        isPoolWorking = true
        defer { isPoolWorking = false }
        do {
            pool = try await client.accountPoolAction(
                action,
                id: id,
                enabled: enabled,
                force: force
            )
            if let toastKey {
                client.showLocalToast(client.t(toastKey))
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func exchangeSlotCreditsToGp(_ slot: AccountPoolSlotDTO) async {
        isPoolWorking = true
        defer { isPoolWorking = false }
        do {
            let updated = try await client.accountPoolAction(
                "exchangeCreditsToGp",
                id: slot.id,
                force: true
            )
            pool = updated
            if let message = updated.message, !message.isEmpty {
                client.showLocalToast(message)
            } else {
                client.showLocalToast(client.t("accountPoolExchanged"))
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func importPoolManualCookies() async {
        isPoolWorking = true
        defer { isPoolWorking = false }
        let parsed = AccountSettingsView.parseCookieHeader(poolCookieInput)
        guard !parsed.isEmpty else { return }
        do {
            let updated = try await client.accountPoolAction("addByCookies", cookies: parsed)
            pool = updated
            poolCookieInput = ""
            isPoolCookieImportPresented = false
            client.showLocalToast(client.t("accountPoolAdded"))
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}

/// Inspects stored EH/EX cookies via `account.getCookies`.
@available(iOS 26.0, macOS 26.0, *)
public struct CookieSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var cookies: [BridgeCookieDTO] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        Group {
            if isLoading {
                ProgressView(l10n.t("loading"))
            } else if let errorMessage, cookies.isEmpty {
                ContentUnavailableView {
                    Label(l10n.t("unableToLoad"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button(l10n.t("retry")) { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            } else if cookies.isEmpty {
                ContentUnavailableView(
                    l10n.t("noCookies"),
                    systemImage: "key.horizontal",
                    description: Text(l10n.t("noCookiesHint"))
                )
            } else {
                List(cookies) { cookie in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(cookie.name)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if let domain = cookie.domain {
                                Text(domain)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(cookie.value)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Cookie")
        .task {
            await load()
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            cookies = try await client.getAccountCookies()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Native `WKWebView` sheet for signing into E-Hentai forums and capturing cookies
/// directly from `WKHTTPCookieStore` into `account.loginWithCookies`.
@available(iOS 26.0, macOS 26.0, *)
public struct NativeWebLoginSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let onLoggedIn: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var statusMessage: String = ""
    @State private var isCapturing = false
    @State private var isPageLoading = true
    @State private var loadError: String?
    @State private var reloadToken = UUID()
    @State private var isPreparingSession = true
    @State private var loginUrl = URL(string: "https://forums.e-hentai.org/index.php?act=Login&CODE=00")!
    @State private var configuredProxyConfig: WebLoginProxyConfig?
    @State private var builtinProxyConfig: WebLoginProxyConfig?
    @State private var useBuiltinProxy = false

    public init(client: JHenTaiBridgeClient, onLoggedIn: @escaping () -> Void) {
        self.client = client
        self.onLoggedIn = onLoggedIn
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(statusMessage.isEmpty ? l10n.t("webLoginBanner") : statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    if isCapturing || isPageLoading {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08))

                if let loadError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !useBuiltinProxy, builtinProxyConfig != nil {
                            Button(l10n.t("accountPoolRetryWithBuiltinProxy")) {
                                self.loadError = nil
                                isPageLoading = true
                                useBuiltinProxy = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Button(l10n.t("retry")) {
                            self.loadError = nil
                            reloadToken = UUID()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.08))
                }

                if isPreparingSession {
                    ProgressView(l10n.t("loading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let activeProxy = useBuiltinProxy ? builtinProxyConfig : configuredProxyConfig
                    NativeEHLoginWebView(
                        url: loginUrl,
                        proxy: activeProxy,
                        reloadToken: reloadToken,
                        onLoadingChanged: { loading in
                            isPageLoading = loading
                        },
                        onLoadError: { err in
                            loadError = err
                        },
                        onCookiesCaptured: { cookies in
                            Task { await handleCapturedCookies(cookies) }
                        }
                    )
                    .id(activeProxy)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(l10n.t("webLoginTitle"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .automatic) {
                    Button {
                        loadError = nil
                        reloadToken = UUID()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(l10n.t("reload"))
                    .disabled(isPreparingSession)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 620, idealHeight: 680)
        #endif
        .task {
            if let prep = try? await client.accountPoolAction("openWebViewLogin") {
                if let rawUrl = prep.loginUrl, let parsed = URL(string: rawUrl) {
                    loginUrl = parsed
                }
                configuredProxyConfig = WebLoginProxyConfig.configured(from: prep)
                builtinProxyConfig = WebLoginProxyConfig.builtin(from: prep)
            }
            isPreparingSession = false
        }
    }

    private func handleCapturedCookies(_ cookies: [BridgeCookieDTO]) async {
        guard !isCapturing else { return }
        let names = Set(cookies.map(\.name))
        guard names.contains("ipb_member_id") && names.contains("ipb_pass_hash") else {
            return
        }
        isCapturing = true
        statusMessage = client.t("loading")
        defer { isCapturing = false }

        do {
            let res = try await client.loginWithCookies(cookies)
            if res.ok && res.hasLoggedIn {
                client.showLocalToast(client.t("signedIn"))
                onLoggedIn()
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}

/// Isolated `WKWebView` sheet (`WKWebsiteDataStore.nonPersistent()`) for adding
/// a secondary account to the Multi-Account Pool without touching primary cookies.
@available(iOS 26.0, macOS 26.0, *)
public struct AccountPoolWebLoginSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let onAdded: (AccountPoolSnapshotDTO) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var statusMessage: String = ""
    @State private var isCapturing = false
    @State private var isPageLoading = true
    @State private var loadError: String?
    @State private var reloadToken = UUID()
    @State private var isPreparingSession = true
    @State private var loginUrl = URL(string: "https://forums.e-hentai.org/index.php?act=Login&CODE=00")!
    @State private var configuredProxyConfig: WebLoginProxyConfig?
    @State private var builtinProxyConfig: WebLoginProxyConfig?
    @State private var useBuiltinProxy = false

    public init(client: JHenTaiBridgeClient, onAdded: @escaping (AccountPoolSnapshotDTO) -> Void) {
        self.client = client
        self.onAdded = onAdded
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(statusMessage.isEmpty ? l10n.t("accountPoolWebLoginBanner") : statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    if isCapturing || isPageLoading {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08))

                if let loadError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !useBuiltinProxy, builtinProxyConfig != nil {
                            Button(l10n.t("accountPoolRetryWithBuiltinProxy")) {
                                self.loadError = nil
                                isPageLoading = true
                                useBuiltinProxy = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Button(l10n.t("retry")) {
                            self.loadError = nil
                            reloadToken = UUID()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.08))
                }

                if isPreparingSession {
                    ProgressView(l10n.t("loading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let activeProxy = useBuiltinProxy ? builtinProxyConfig : configuredProxyConfig
                    NativeEHLoginWebView(
                        url: loginUrl,
                        proxy: activeProxy,
                        reloadToken: reloadToken,
                        onLoadingChanged: { loading in
                            isPageLoading = loading
                        },
                        onLoadError: { err in
                            loadError = err
                        },
                        onCookiesCaptured: { cookies in
                            Task { await handleCapturedCookies(cookies) }
                        }
                    )
                    .id(activeProxy)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(l10n.t("accountPoolWebLoginTitle"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .automatic) {
                    Button {
                        loadError = nil
                        reloadToken = UUID()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(l10n.t("reload"))
                    .disabled(isPreparingSession)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 620, idealHeight: 680)
        #endif
        .task {
            if let prep = try? await client.accountPoolAction("openWebViewLogin") {
                if let rawUrl = prep.loginUrl, let parsed = URL(string: rawUrl) {
                    loginUrl = parsed
                }
                configuredProxyConfig = WebLoginProxyConfig.configured(from: prep)
                builtinProxyConfig = WebLoginProxyConfig.builtin(from: prep)
            }
            isPreparingSession = false
        }
    }

    private func handleCapturedCookies(_ cookies: [BridgeCookieDTO]) async {
        guard !isCapturing else { return }
        let relevantNames: Set<String> = ["ipb_member_id", "ipb_pass_hash", "igneous", "sk"]
        let filtered = cookies.filter { relevantNames.contains($0.name) && !$0.value.isEmpty }
        let names = Set(filtered.map(\.name))
        guard names.contains("ipb_member_id") && names.contains("ipb_pass_hash") else {
            return
        }
        isCapturing = true
        statusMessage = client.t("loading")
        defer { isCapturing = false }

        do {
            let updated = try await client.accountPoolAction("addByCookies", cookies: filtered)
            client.showLocalToast(client.t("accountPoolAdded"))
            onAdded(updated)
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}

private struct WebLoginProxyConfig: Sendable, Equatable, Hashable {
    enum Kind: Sendable, Equatable, Hashable {
        case http
        case socks5
    }

    let kind: Kind
    let host: String
    let port: UInt16
    let username: String?
    let password: String?

    private init?(kind: Kind, host: String?, port: Int?, username: String?, password: String?) {
        guard let trimmed = host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let rawPort = port,
              rawPort > 0,
              rawPort <= Int(UInt16.max)
        else {
            return nil
        }
        self.kind = kind
        self.host = trimmed
        self.port = UInt16(rawPort)
        self.username = username
        self.password = password
    }

    static func configured(from snapshot: AccountPoolSnapshotDTO) -> WebLoginProxyConfig? {
        switch snapshot.configuredProxyType?.lowercased() {
        case "http":
            return WebLoginProxyConfig(
                kind: .http,
                host: snapshot.configuredProxyHost,
                port: snapshot.configuredProxyPort,
                username: snapshot.configuredProxyUsername,
                password: snapshot.configuredProxyPassword
            )
        case "socks5":
            return WebLoginProxyConfig(
                kind: .socks5,
                host: snapshot.configuredProxyHost,
                port: snapshot.configuredProxyPort,
                username: snapshot.configuredProxyUsername,
                password: snapshot.configuredProxyPassword
            )
        default:
            return nil
        }
    }

    static func builtin(from snapshot: AccountPoolSnapshotDTO) -> WebLoginProxyConfig? {
        WebLoginProxyConfig(
            kind: .http,
            host: snapshot.proxyHost,
            port: snapshot.proxyPort,
            username: snapshot.proxyUsername,
            password: snapshot.proxyPassword
        )
    }
}

@MainActor
private func makeIsolatedLoginWebViewConfiguration(proxy: WebLoginProxyConfig?) -> WKWebViewConfiguration {
    let config = WKWebViewConfiguration()
    let dataStore = WKWebsiteDataStore.nonPersistent()
    if #available(iOS 17.0, macOS 14.0, *),
       let proxy,
       let nwPort = NWEndpoint.Port(rawValue: proxy.port) {
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(proxy.host), port: nwPort)
        let proxyConfig: ProxyConfiguration = switch proxy.kind {
        case .http:
            ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .socks5:
            ProxyConfiguration(socksv5Proxy: endpoint)
        }
        if let username = proxy.username, let password = proxy.password, !username.isEmpty {
            proxyConfig.applyCredential(username: username, password: password)
        }
        dataStore.proxyConfigurations = [proxyConfig]
    }
    config.websiteDataStore = dataStore
    config.defaultWebpagePreferences.allowsContentJavaScript = true
    config.preferences.javaScriptCanOpenWindowsAutomatically = true
    return config
}

private let desktopSafariUserAgent =
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

#if canImport(UIKit)
private struct NativeEHLoginWebView: UIViewRepresentable {
    let url: URL
    let proxy: WebLoginProxyConfig?
    let reloadToken: UUID
    let onLoadingChanged: @MainActor (Bool) -> Void
    let onLoadError: @MainActor (String?) -> Void
    let onCookiesCaptured: @MainActor ([BridgeCookieDTO]) -> Void

    func makeCoordinator() -> WebLoginCoordinator {
        WebLoginCoordinator(
            initialReloadToken: reloadToken,
            onLoadingChanged: onLoadingChanged,
            onLoadError: onLoadError,
            onCookiesCaptured: onCookiesCaptured
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: makeIsolatedLoginWebViewConfiguration(proxy: proxy))
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            if uiView.url != nil {
                uiView.reload()
            } else {
                uiView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
            }
        }
    }
}
#elseif canImport(AppKit)
private struct NativeEHLoginWebView: NSViewRepresentable {
    let url: URL
    let proxy: WebLoginProxyConfig?
    let reloadToken: UUID
    let onLoadingChanged: @MainActor (Bool) -> Void
    let onLoadError: @MainActor (String?) -> Void
    let onCookiesCaptured: @MainActor ([BridgeCookieDTO]) -> Void

    func makeCoordinator() -> WebLoginCoordinator {
        WebLoginCoordinator(
            initialReloadToken: reloadToken,
            onLoadingChanged: onLoadingChanged,
            onLoadError: onLoadError,
            onCookiesCaptured: onCookiesCaptured
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 540, height: 560),
            configuration: makeIsolatedLoginWebViewConfiguration(proxy: proxy)
        )
        webView.autoresizingMask = [.width, .height]
        webView.customUserAgent = desktopSafariUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            if nsView.url != nil {
                nsView.reload()
            } else {
                nsView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
            }
        }
    }
}
#endif

@MainActor
private final class WebLoginCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    var lastReloadToken: UUID
    let onLoadingChanged: @MainActor (Bool) -> Void
    let onLoadError: @MainActor (String?) -> Void
    let onCookiesCaptured: @MainActor ([BridgeCookieDTO]) -> Void

    init(
        initialReloadToken: UUID,
        onLoadingChanged: @escaping @MainActor (Bool) -> Void,
        onLoadError: @escaping @MainActor (String?) -> Void,
        onCookiesCaptured: @escaping @MainActor ([BridgeCookieDTO]) -> Void
    ) {
        self.lastReloadToken = initialReloadToken
        self.onLoadingChanged = onLoadingChanged
        self.onLoadError = onLoadError
        self.onCookiesCaptured = onCookiesCaptured
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        onLoadingChanged(true)
        onLoadError(nil)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        onLoadError(nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onLoadingChanged(false)
        onLoadError(nil)
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            let dtos = cookies.map {
                BridgeCookieDTO(
                    name: $0.name,
                    value: $0.value,
                    domain: $0.domain,
                    path: $0.path
                )
            }
            Task { @MainActor in
                self?.onCookiesCaptured(dtos)
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleLoadFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }

    private func handleLoadFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        onLoadingChanged(false)
        onLoadError(error.localizedDescription)
    }
}
