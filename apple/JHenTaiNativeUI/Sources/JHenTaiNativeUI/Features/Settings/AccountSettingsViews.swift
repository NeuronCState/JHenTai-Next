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
                    if isCapturing {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08))

                NativeEHLoginWebView(
                    url: URL(string: "https://forums.e-hentai.org/index.php?act=Login")!,
                    onCookiesCaptured: { cookies in
                        Task { await handleCapturedCookies(cookies) }
                    }
                )
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle(l10n.t("webLoginTitle"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 560)
        #endif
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

#if canImport(UIKit)
private struct NativeEHLoginWebView: UIViewRepresentable {
    let url: URL
    let onCookiesCaptured: @MainActor ([BridgeCookieDTO]) -> Void

    func makeCoordinator() -> WebLoginCoordinator {
        WebLoginCoordinator(onCookiesCaptured: onCookiesCaptured)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#elseif canImport(AppKit)
private struct NativeEHLoginWebView: NSViewRepresentable {
    let url: URL
    let onCookiesCaptured: @MainActor ([BridgeCookieDTO]) -> Void

    func makeCoordinator() -> WebLoginCoordinator {
        WebLoginCoordinator(onCookiesCaptured: onCookiesCaptured)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif

@MainActor
private final class WebLoginCoordinator: NSObject, WKNavigationDelegate {
    let onCookiesCaptured: @MainActor ([BridgeCookieDTO]) -> Void

    init(onCookiesCaptured: @escaping @MainActor ([BridgeCookieDTO]) -> Void) {
        self.onCookiesCaptured = onCookiesCaptured
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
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
}
