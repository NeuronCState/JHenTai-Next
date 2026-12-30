import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Public entry view hosted by `UIHostingController` (iOS) or `NSHostingController` (macOS).
///
/// Works on the package's base deployment targets (`.iOS(.v16)`, `.macOS(.v14)`),
/// automatically rendering the full iOS/macOS 26+ Liquid Glass UI when running on OS 26+
/// and providing a graceful fallback notice on older OS versions.
public struct JHenTaiNativeEntryView: View {
    @StateObject private var bridgeClient: JHenTaiBridgeClient
    @StateObject private var navModel = JHenTaiNavigationModel()
    @AppStorage(JHAccentColorPreset.storageKey) private var accentColorKey: String = JHAccentColorPreset.system.rawValue
    private let imageLoader: NativeImageLoader
    private let readerHooks: NativeReaderHostHooks?
    private let onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)?
    private let onClientReady: (@MainActor @Sendable (JHenTaiBridgeClient) -> Void)?

    public init(
        transport: any NativeBridgeTransport,
        initialBootstrap: NativeBootstrapState? = nil,
        readerHooks: NativeReaderHostHooks? = nil,
        onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)? = nil,
        onClientReady: (@MainActor @Sendable (JHenTaiBridgeClient) -> Void)? = nil
    ) {
        _bridgeClient = StateObject(
            wrappedValue: JHenTaiBridgeClient(
                transport: transport,
                initialBootstrap: initialBootstrap,
                onRequestSwitchToFlutter: onRequestSwitchToFlutter
            )
        )
        self.imageLoader = NativeImageLoader(transport: transport)
        self.readerHooks = readerHooks
        self.onRequestSwitchToFlutter = onRequestSwitchToFlutter
        self.onClientReady = onClientReady
    }

    public var body: some View {
        Group {
            if #available(iOS 26.0, macOS 26.0, *) {
                DuoEnvironmentProvider {
                    JHenTaiRootView(
                        client: bridgeClient,
                        navModel: navModel,
                        onRequestSwitchToFlutter: onRequestSwitchToFlutter
                    )
                }
                .environment(\.nativeImageLoader, imageLoader)
                .environment(\.nativeBridgeClient, bridgeClient)
                .environment(\.nativeReaderHostHooks, readerHooks)
                .tint(JHAccentColorPreset.resolve(accentColorKey))
                .accentColor(JHAccentColorPreset.resolve(accentColorKey))
                .environment(\.jhAccentColor, JHAccentColorPreset.effectiveColor(accentColorKey))
                .preferredColorScheme(bridgeClient.preferredColorScheme)
                .onReceive(bridgeClient.$lastSettingsChange) { change in
                    guard change?.section == "cache", change?.key == "imagesCleared" else { return }
                    Task { await imageLoader.clearCache() }
                }
                .onDisappear {
                    NativePerfMonitor.shared.stop()
                    Task { await imageLoader.invalidatePendingLoads() }
                }
                .onAppear {
                    NativePerfMonitor.shared.configure(logDirectoryPath: bridgeClient.bootstrapState.logDirPath)
                    NativePerfMonitor.shared.start()
                    bridgeClient.start()
                    onClientReady?(bridgeClient)
                }
                .onReceive(bridgeClient.$bootstrapState) { state in
                    NativePerfMonitor.shared.configure(logDirectoryPath: state.logDirPath)
                }
            } else {
                let l10n = bridgeClient.l10n
                VStack(spacing: 16) {
                    Image(systemName: "sparkles")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(l10n.t("requiresOS26"))
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    if let onRequestSwitchToFlutter {
                        Button(l10n.t("switchToFlutterUI")) {
                            onRequestSwitchToFlutter()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(32)
            }
        }
    }
}

private enum RootSheet: Identifiable, Equatable {
    case quickSearch
    case userProfile
    case quickLan
    case pairing(LanPairingRequestDTO)
    case deepLink(String)

    var id: String {
        switch self {
        case .quickSearch: return "quickSearch"
        case .userProfile: return "userProfile"
        case .quickLan: return "quickLan"
        case .pairing(let request): return "pairing:\(request.requestId)"
        case .deepLink(let url): return "deepLink:\(url)"
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct PairingAlertModifier: ViewModifier {
    @ObservedObject var client: JHenTaiBridgeClient
    let presentedSheet: RootSheet?

    func body(content: Content) -> some View {
        #if os(macOS)
        content.alert(
            client.t("lanPairingRequestTitle"),
            isPresented: Binding(
                get: {
                    AppLockPresentation.shouldPresentSheet(
                        isLocked: client.isLocked,
                        sourcePresented: presentedSheet == nil && client.incomingPairingRequest != nil
                    )
                },
                set: { presented in
                    if !presented, !client.isLocked, presentedSheet == nil {
                        client.incomingPairingRequest = nil
                    }
                }
            ),
            presenting: client.incomingPairingRequest
        ) { req in
            Button(client.t(req.isLegacy ? "lanLegacyPairingContinue" : "lanAllow")) {
                Task {
                    _ = try? await client.respondLanPairingRequest(
                        requestId: req.requestId,
                        approve: true,
                        permissions: req.permissions,
                        acceptInsecureLegacy: req.isLegacy
                    )
                    client.incomingPairingRequest = nil
                }
            }
            Button(client.t("lanDecline"), role: .destructive) {
                Task {
                    _ = try? await client.respondLanPairingRequest(
                        requestId: req.requestId,
                        approve: false
                    )
                    client.incomingPairingRequest = nil
                }
            }
        } message: { req in
            let detail = req.formattedCode.map { "\($0)\n\(client.t("lanPairingCodeHint"))" }
                ?? (req.isLegacy ? client.t("lanLegacyPairingWarning") : "")
            Text("\(req.deviceName) (\(req.host)) \(client.t("lanPairingRequestMessage"))\n\n\(detail)")
        }
        #else
        content
        #endif
    }
}

/// Adaptive root shell for iOS 26+, iPhone Duo, iPadOS 26+, and macOS 26+.
///
/// - Compact iPhone portrait / folded Duo: native Liquid Glass `TabView`.
/// - Unfolded iPhone Duo: the same TabView and NavigationStacks, with adaptive content.
/// - iPadOS / macOS regular width: native Liquid Glass `NavigationSplitView`.
/// - Preserves `JHenTaiNavigationModel` across fold/unfold/rotation transitions.
@available(iOS 26.0, macOS 26.0, *)
public struct JHenTaiRootView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel
    let onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)?

    @Environment(\.duoLayoutMetrics) private var duo
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.dynamicTypeSize) private var userTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(JHAccentColorPreset.storageKey) private var accentColorKey: String = JHAccentColorPreset.system.rawValue
    @AppStorage("jhentai.lanFirstRunUnauthPromptShown") private var hasShownUnauthLanPrompt = false
    #if os(iOS)
    @State private var inactiveSince: Date?
    #endif
    #if os(macOS)
    @State private var macResignedAt: Date?
    #endif
    @State private var isUnauthLanAlertPresented = false
    @State private var isQuickLanSheetPresented = false
    @State private var presentedSheet: RootSheet?

    public init(
        client: JHenTaiBridgeClient,
        navModel: JHenTaiNavigationModel,
        onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.client = client
        self.navModel = navModel
        self.onRequestSwitchToFlutter = onRequestSwitchToFlutter
    }

    public var body: some View {
        shell
        .onChange(of: sheetSignature) { _, _ in
            reconcileSheets()
        }
        .onChange(of: client.isLocked) { _, locked in
            if locked {
                navModel.isQuickSearchPresented = false
                navModel.isUserProfileSheetPresented = false
                isQuickLanSheetPresented = false
                isUnauthLanAlertPresented = false
                presentedSheet = nil
            } else {
                reconcileSheets()
            }
        }
        .onChange(of: navModel.isLanSilentModePresented) { _, presented in
            if presented {
                navModel.isQuickSearchPresented = false
                navModel.isUserProfileSheetPresented = false
                isQuickLanSheetPresented = false
                isUnauthLanAlertPresented = false
                presentedSheet = nil
            } else {
                reconcileSheets()
            }
        }
        .sheet(item: presentedSheetBinding, content: rootSheet)
        #if os(iOS)
        .fullScreenCover(isPresented: lockCoverPresented) {
            AppLockOverlayView(
                l10n: client.l10n,
                policy: client.bootstrapState.appLockPolicy,
                refreshPolicy: { await client.refreshAppLockPolicy() },
                onUnlocked: { client.unlock() }
            )
            .interactiveDismissDisabled(true)
        }
        #endif
        .onChange(of: client.isEngineReady) { _, ready in
            if ready && !client.bootstrapState.hasLoggedIn && !hasShownUnauthLanPrompt {
                hasShownUnauthLanPrompt = true
                isUnauthLanAlertPresented = true
            }
        }
        .onAppear {
            if client.isEngineReady && !client.bootstrapState.hasLoggedIn && !hasShownUnauthLanPrompt {
                hasShownUnauthLanPrompt = true
                isUnauthLanAlertPresented = true
            }
        }
        .alert(
            client.t("lanUnauthPromptTitle"),
            isPresented: $isUnauthLanAlertPresented.gated(by: client.isLocked)
        ) {
            Button(client.t("lanQuickEntry")) {
                isQuickLanSheetPresented = true
            }
            Button(client.t("signIn")) {
                navModel.openUserProfileSheet()
            }
            Button(client.t("later"), role: .cancel) {}
        } message: {
            Text(client.t("lanUnauthPromptMessage"))
        }
        .onReceive(client.$lastSettingsChange) { change in
            // Site, account and filter changes make kept list pages wrong.
            if let change, !["lan", "read", "style", "history"].contains(change.section) {
                navModel.clearListSnapshots()
            }
        }
        .onChange(of: navModel.isCompactDrawerOpen) { _, isOpen in
            if isOpen {
                Task { await client.refreshLanStatus() }
            }
        }
        .modifier(PairingAlertModifier(client: client, presentedSheet: presentedSheet))
        .modifier(LanOutgoingPairingAlert(client: client, isActive: presentedSheet == nil))
        .dynamicTypeSize(JHAdaptiveChrome.typeSize(for: duo.viewportSize.width, user: userTypeSize))
        #if !os(macOS)
        .controlSize(JHAdaptiveChrome.controlSize(for: duo.viewportSize.width))
        #endif
    }

    private var shell: some View {
        ZStack {
            #if os(macOS)
            Group {
                if navModel.isLanSilentModePresented {
                    LanSilentModeView(
                        client: client,
                        onExit: {
                            navModel.isLanSilentModePresented = false
                        }
                    )
                    .transition(.opacity)
                } else if !client.isEngineReady {
                    engineBootPlaceholder
                } else if duo.layoutMode.usesSplitView {
                    splitViewShell
                } else {
                    compactTabShell
                }
            }
            // The lock overlay does not cover the window toolbar or keyboard focus.
            .disabled(client.isLocked)
            #else
            if !client.isEngineReady {
                engineBootPlaceholder
            } else if duo.layoutMode.usesSplitView {
                splitViewShell
            } else {
                compactTabShell
            }
            #endif

            if !duo.layoutMode.usesSplitView {
                readerOverlay
            }

            #if !os(iOS)
            ToastSnackOverlayView(client: client)
                .zIndex(60)
            #endif

            #if os(macOS)
            if client.isLocked {
                AppLockOverlayView(
                    l10n: client.l10n,
                    policy: client.bootstrapState.appLockPolicy,
                    refreshPolicy: { await client.refreshAppLockPolicy() },
                    onUnlocked: { client.unlock() }
                )
                .zIndex(70)
                .transition(.opacity)
            }
            #endif
        }
        .animation(.easeInOut(duration: 0.22), value: client.isEngineReady)
        .animation(.easeInOut(duration: 0.20), value: client.isLocked)
        .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.06), value: navModel.activeReaderRequest?.id)
        .onChange(of: scenePhase) { _, newPhase in
            NativePerfMonitor.shared.setActive(newPhase == .active)
            #if os(iOS)
            noteScenePhase(newPhase)
            #endif
            if newPhase == .active {
                Task { await client.refreshLanStatus() }
            }
        }
        .onChange(of: navModel.selectedDestination) { _, newDest in
            if let req = navModel.activeReaderRequest {
                NativePerfMonitor.shared.updateContext("reader:gid=\(req.gid.map(String.init) ?? "local")")
            } else {
                NativePerfMonitor.shared.updateContext("dest=\(newDest.rawValue)")
            }
        }
        .onChange(of: navModel.activeReaderRequest?.id) { _, _ in
            if let req = navModel.activeReaderRequest {
                NativePerfMonitor.shared.updateContext("reader:gid=\(req.gid.map(String.init) ?? "local")")
            } else {
                NativePerfMonitor.shared.updateContext("dest=\(navModel.selectedDestination.rawValue)")
            }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            if inactiveSince == nil, !client.isLocked {
                inactiveSince = Date()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            if inactiveSince == nil, !client.isLocked {
                inactiveSince = Date()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            lockIfInactiveLongEnough()
        }
        #elseif os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            if !client.isLocked && macResignedAt == nil {
                macResignedAt = Date()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let resignedAt = macResignedAt
            macResignedAt = nil
            if !client.isLocked,
               let resignedAt,
               Date().timeIntervalSince(resignedAt) >= 3.0 {
                client.lockIfEnabled()
            }
        }
        #endif
    }

    private var presentedSheetBinding: Binding<RootSheet?> {
        Binding(
            get: {
                guard AppLockPresentation.shouldPresentSheet(
                    isLocked: client.isLocked,
                    sourcePresented: presentedSheet != nil
                ) else { return nil }
                return presentedSheet
            },
            set: { newValue in
                if newValue == nil, let current = presentedSheet, !client.isLocked {
                    clearSheetSource(current)
                }
                presentedSheet = client.isLocked ? nil : newValue
            }
        )
    }

    private var lockCoverPresented: Binding<Bool> {
        Binding(get: { client.isLocked }, set: { _ in })
    }

    #if os(iOS)
    private func noteScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .inactive, .background:
            if inactiveSince == nil, !client.isLocked {
                inactiveSince = Date()
            }
        case .active:
            lockIfInactiveLongEnough()
        @unknown default:
            break
        }
    }

    private func lockIfInactiveLongEnough() {
        let started = inactiveSince
        inactiveSince = nil
        if let started, Date().timeIntervalSince(started) >= 3.0, !client.isLocked {
            client.lockIfEnabled()
        }
    }
    #endif

    private var sheetSources: [RootSheet] {
        var items: [RootSheet] = []
        if navModel.isQuickSearchPresented { items.append(.quickSearch) }
        if navModel.isUserProfileSheetPresented { items.append(.userProfile) }
        if isQuickLanSheetPresented { items.append(.quickLan) }
        #if os(iOS)
        if let request = client.incomingPairingRequest {
            items.append(.pairing(request))
        }
        #endif
        if let url = client.pendingDeepLinkURL {
            items.append(.deepLink(url))
        }
        return items
    }

    private var sheetSignature: String {
        let ids = sheetSources.map(\.id).joined(separator: "|")
        return client.isLocked ? "\(ids)#locked" : ids
    }

    private func reconcileSheets() {
        #if os(macOS)
        guard !navModel.isLanSilentModePresented else {
            presentedSheet = nil
            return
        }
        #endif
        guard AppLockPresentation.shouldPresentSheet(isLocked: client.isLocked, sourcePresented: true) else {
            presentedSheet = nil
            return
        }
        if let current = presentedSheet, sheetSources.contains(where: { $0.id == current.id }) {
            return
        }
        presentedSheet = sheetSources.first
    }

    private func clearSheetSource(_ sheet: RootSheet) {
        switch sheet {
        case .quickSearch:
            navModel.isQuickSearchPresented = false
        case .userProfile:
            navModel.isUserProfileSheetPresented = false
        case .quickLan:
            isQuickLanSheetPresented = false
            Task { await client.refreshLanStatus() }
        case .pairing:
            client.incomingPairingRequest = nil
        case .deepLink:
            client.pendingDeepLinkURL = nil
        }
    }

    @ViewBuilder
    private func rootSheet(_ sheet: RootSheet) -> some View {
        let resolvedTint = JHAccentColorPreset.resolve(accentColorKey)
        let effectiveAccent = JHAccentColorPreset.effectiveColor(accentColorKey)
        rootSheetContent(sheet)
            .tint(resolvedTint)
            .accentColor(resolvedTint)
            .environment(\.jhAccentColor, effectiveAccent)
    }

    @ViewBuilder
    private func rootSheetContent(_ sheet: RootSheet) -> some View {
        switch sheet {
        case .quickSearch:
            QuickSearchSheet(client: client) { item in
                navModel.isQuickSearchPresented = false
                let keyword = item.searchConfig["keyword"]?.stringValue ?? ""
                navModel.navigateToSearch(keyword: keyword, searchConfig: item.searchConfig)
            }
        case .userProfile:
            UserProfileSheetView(client: client, navModel: navModel)
        case .quickLan:
            NavigationStack {
                LanSharingSettingsView(
                    client: client,
                    navModel: navModel,
                    onEnterSilentMode: {
                        isQuickLanSheetPresented = false
                        navModel.isLanSilentModePresented = true
                    },
                    onOpenGallery: { gallery in
                        isQuickLanSheetPresented = false
                        navModel.openGallery(gallery)
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(client.t("done")) {
                            isQuickLanSheetPresented = false
                        }
                    }
                }
            }
            .jhSettingsSheet()
        case .pairing(let request):
            LanSyncOptionsSheet(client: client, request: request) { _ in
                client.incomingPairingRequest = nil
                Task { await client.refreshLanStatus() }
            }
        case .deepLink(let url):
            GalleryImageDeepLinkView(
                client: client,
                url: url,
                onOpenGallery: { gallery in
                    navModel.openGallery(gallery)
                },
                onOpenReader: { request in
                    navModel.openReader(request)
                },
                onDismiss: {
                    client.pendingDeepLinkURL = nil
                }
            )
        }
    }

    // MARK: - iPhone & iPhone Duo Tab Shell (3 Core Tabs + Search + DeepSeek Slide-Out Drawer)

    // Geometry changes must never replace the TabView / NavigationStack owners.
    private var compactTabShell: some View {
        coreTabView(wrapMainSiteInDrawer: true)
    }

    private func coreTabView(wrapMainSiteInDrawer: Bool) -> some View {
        let l10n = client.l10n
        return TabView(selection: compactTabSelection) {
            Tab(
                navModel.activeBrowseChannel == .home
                    ? l10n.t("mainSite")
                    : l10n.destinationTitle(navModel.activeBrowseChannel),
                systemImage: navModel.activeBrowseChannel.systemImage,
                value: CompactRootTab.mainSite
            ) {
                // On iPhone Duo, BOTH TabView and NavigationStack stay 100% stationary at (0,0)
                // so UINavigationController's right vertical Duo toolbar buttons never jump.
                // ContentShiftDrawerView wraps only the root content inside NavigationStack.
                destinationStack(
                    for: navModel.activeBrowseChannel,
                    wrapRootInDrawer: wrapMainSiteInDrawer
                )
            }

            Tab(l10n.t("download"), systemImage: JHenTaiDestination.downloads.systemImage, value: CompactRootTab.downloads) {
                destinationStack(for: .downloads)
            }

            Tab(l10n.t("setting"), systemImage: JHenTaiDestination.settings.systemImage, value: CompactRootTab.settings) {
                destinationStack(for: .settings)
            }

            Tab(l10n.t("search"), systemImage: JHenTaiDestination.search.systemImage, value: CompactRootTab.search, role: .search) {
                if navModel.compactRootTab == .search {
                    destinationStack(for: .search)
                } else {
                    Color.clear
                }
            }
        }
    }

    private var compactDrawerPanel: some View {
        let l10n = client.l10n
        let browsePrimary: [JHenTaiDestination] = [.home, .popular, .ranklist, .watched]
        let browsePersonal: [JHenTaiDestination] = [.favorite, .history]

        return VStack(alignment: .leading, spacing: 0) {
            // Top: clean capsule search bar (DeepSeek-style header)
            Button {
                navModel.selectCompactTab(.search)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(l10n.t("searchPlaceholder"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            // Middle: airy, borderless grouped list of browse channels
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    drawerSection(title: l10n.t("browse"), destinations: browsePrimary)
                    drawerSection(title: l10n.t("library"), destinations: browsePersonal)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(l10n.t("shortcuts"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 2)

                        Button {
                            navModel.isCompactDrawerOpen = false
                            navModel.isQuickSearchPresented = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "sparkle.magnifyingglass")
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                Text(l10n.t("quickSearch"))
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)

                        appearanceToggle.padding(.horizontal, 14).padding(.vertical, 10)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }

            // Bottom pinned account footer (DeepSeek-style user row)
            Divider()
                .opacity(0.35)
                .padding(.horizontal, 16)

            HStack(spacing: 12) {
                Button {
                    navModel.openUserProfileSheet()
                } label: {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(Color.accentColor.opacity(0.16))
                            .frame(width: 34, height: 34)
                            .overlay {
                                if let user = client.bootstrapState.userName, let first = user.first {
                                    Text(String(first).uppercased())
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                } else {
                                    Image(systemName: "person.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }

                        VStack(alignment: .leading, spacing: 1) {
                            Text(
                                client.bootstrapState.hasLoggedIn
                                    ? (client.bootstrapState.userName ?? l10n.t("signedIn"))
                                    : l10n.t("signIn")
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                            Text(client.bootstrapState.site == "EX" ? "ExHentai" : "E-Hentai")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    isQuickLanSheetPresented = true
                } label: {
                    drawerLanStatusBadge(l10n: l10n)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("lanSharing"))

                Button {
                    navModel.openUserProfileSheet()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("account"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func drawerLanStatusBadge(l10n: JHL10n) -> some View {
        let lan = client.cachedLanStatus
        let state = lan?.indicatorState ?? .disabled
        let connectedCount = lan?.effectiveConnectedPeerCount ?? 0
        let dotColor: Color = switch state {
        case .connected: .green
        case .enabledIdle: .blue
        case .disabled: .red
        }
        let label: String = switch state {
        case .connected:
            "\(l10n.t("lanConnectedPeers")) \(connectedCount) \(l10n.t("devicesUnit"))"
        case .enabledIdle:
            l10n.t("lanWaitingConnection")
        case .disabled:
            l10n.t("lanOff")
        }

        HStack(spacing: 4) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(state == .disabled ? .tertiary : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }

    private func drawerSection(title: String, destinations: [JHenTaiDestination]) -> some View {
        let l10n = client.l10n
        return VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.bottom, 2)

            ForEach(destinations) { channel in
                let isSelected = navModel.activeBrowseChannel == channel && navModel.compactRootTab == .mainSite
                Button {
                    navModel.selectBrowseChannel(channel)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: channel.systemImage)
                            .font(.body)
                            .frame(width: 22)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        Text(l10n.destinationTitle(channel))
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        isSelected ? Color.primary.opacity(0.06) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var compactTabSelection: Binding<CompactRootTab> {
        Binding(
            get: { navModel.compactRootTab },
            set: { navModel.selectCompactTab($0) }
        )
    }

    // MARK: - iPhone Duo Unfolded / iPadOS / macOS 26+ Shell (Liquid Glass NavigationSplitView)

    private var appearanceToggle: some View {
        let dark = (client.preferredColorScheme ?? systemColorScheme) == .dark
        let effectiveAccent = JHAccentColorPreset.effectiveColor(accentColorKey)
        return Button {
            Task {
                do {
                    _ = try await client.setThemeMode(dark ? "light" : "dark")
                } catch {
                    client.showLocalToast(error.localizedDescription)
                }
            }
        } label: {
            Label {
                Text(client.t(dark ? "switchToLightTheme" : "switchToDarkTheme"))
            } icon: {
                Image(systemName: dark ? "sun.max" : "moon")
                    .foregroundStyle(effectiveAccent.opacity(0.85))
            }
        }
        .buttonStyle(.plain)
    }

    private var splitViewShell: some View {
        let l10n = client.l10n
        return NavigationSplitView(columnVisibility: $navModel.columnVisibility) {
            Group {
                if let activeReader = navModel.activeReaderRequest {
                    let galleries = navModel.readerParentGalleries()
                    if !galleries.isEmpty {
                        readerParentSidebar(
                            activeReader: activeReader,
                            source: navModel.readerParentSourceDestination,
                            galleries: galleries,
                            l10n: l10n
                        )
                    } else {
                        defaultChannelSidebar(l10n: l10n)
                    }
                } else {
                    defaultChannelSidebar(l10n: l10n)
                }
            }
            .navigationTitle("JHenTai-Next")
            .navigationSplitViewColumnWidth(
                min: 220,
                ideal: 250,
                max: 360
            )
        } detail: {
            #if os(macOS)
            macDetailHost(for: navModel.selectedDestination)
                .toolbar(hidesHostWindowToolbar ? .hidden : .automatic)
                .overlay {
                    readerOverlay
                }
            #else
            ZStack {
                destinationStack(for: navModel.selectedDestination)
                    .id(navModel.splitDetailStackID)
                    .navigationBarBackButtonHidden(hidesHostToolbar)
                    .toolbar(hidesHostToolbar ? .hidden : .automatic)

                readerOverlay
            }
            #endif
        }
        .navigationSplitViewStyle(.balanced)
        // Only collapse the sidebar when first entering the reader (nil -> non-nil).
        // Switching galleries from the reader's parent-directory sidebar keeps it open.
        // Do not call returnToReaderSourceList() synchronously inside columnVisibility's
        // onChange: mutating NavigationStack's bound path during a split-view layout pass
        // triggers SwiftUI's fatal NavigationColumnState.boundPathChange assertion on macOS.
        .onAppear {
            if navModel.activeReaderRequest == nil &&
                duo.viewportSize.width >= duo.viewportSize.height &&
                navModel.columnVisibility != .all {
                Task { @MainActor in
                    navModel.columnVisibility = .all
                }
            }
        }
        .onChange(of: navModel.activeReaderRequest != nil) { wasReading, isReading in
            let isLandscape = duo.viewportSize.width >= duo.viewportSize.height
            if !wasReading && isReading && navModel.columnVisibility != .detailOnly {
                Task { @MainActor in
                    navModel.columnVisibility = .detailOnly
                }
            } else if wasReading && !isReading && isLandscape && navModel.columnVisibility != .all {
                Task { @MainActor in
                    navModel.columnVisibility = .all
                }
            }
        }
    }

    private func readerParentSidebar(
        activeReader: ReaderLaunchRequest,
        source: JHenTaiDestination,
        galleries: [GalleryDTO],
        l10n: JHL10n
    ) -> some View {
        let effectiveAccent = JHAccentColorPreset.effectiveColor(accentColorKey)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(l10n.destinationTitle(source), systemImage: source.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    Task { @MainActor in
                        navModel.returnToReaderSourceList()
                    }
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.destinationTitle(source))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()
                .opacity(0.35)

            ScrollViewReader { proxy in
                List(galleries) { gallery in
                    let isCurrent = activeReader.gid == gallery.gid
                    Button {
                        if !isCurrent {
                            navModel.switchReader(to: gallery)
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            EHNativeImage(
                                url: gallery.coverUrl,
                                localPath: gallery.coverPath,
                                galleryId: gallery.gid,
                                maxPixelSize: 220
                            )
                            .frame(width: 44, height: 62)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                            VStack(alignment: .leading, spacing: 4) {
                                Text(gallery.title)
                                    .font(.caption.weight(isCurrent ? .semibold : .regular))
                                    .foregroundStyle(isCurrent ? effectiveAccent : Color.primary)
                                    .lineLimit(3)
                                    .multilineTextAlignment(.leading)

                                HStack(spacing: 6) {
                                    if let count = gallery.pageCount, count > 0 {
                                        Text("\(count)P")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    if gallery.rating > 0 {
                                        Label(
                                            String(format: "%.1f", gallery.rating),
                                            systemImage: "star.fill"
                                        )
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.orange)
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isCurrent ? effectiveAccent.opacity(0.14) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
                    .listRowSeparator(.hidden)
                    .id(gallery.gid)
                }
                .listStyle(.sidebar)
                .onAppear {
                    if let gid = activeReader.gid {
                        proxy.scrollTo(gid, anchor: .center)
                    }
                }
                .onChange(of: activeReader.gid) { _, newGid in
                    if let newGid {
                        withAnimation(.snappy) {
                            proxy.scrollTo(newGid, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func defaultChannelSidebar(l10n: JHL10n) -> some View {
        let effectiveAccent = JHAccentColorPreset.effectiveColor(accentColorKey)
        return VStack(spacing: 0) {
            List(selection: sidebarSelection) {
                Section(l10n.t("browse")) {
                    ForEach(JHenTaiDestination.browseDestinations) { destination in
                        let isSelected = navModel.selectedDestination == destination
                        Label {
                            Text(l10n.destinationTitle(destination))
                                .fontWeight(isSelected ? .semibold : .regular)
                        } icon: {
                            Image(systemName: destination.systemImage)
                                .foregroundStyle(isSelected ? effectiveAccent : effectiveAccent.opacity(0.75))
                        }
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded {
                            if navModel.selectedDestination == destination {
                                Task { @MainActor in
                                    navModel.selectSidebarDestination(destination)
                                }
                            }
                        })
                        .tag(destination)
                    }
                }

                Section(l10n.t("library")) {
                    ForEach(JHenTaiDestination.libraryDestinations) { destination in
                        let isSelected = navModel.selectedDestination == destination
                        Label {
                            Text(l10n.destinationTitle(destination))
                                .fontWeight(isSelected ? .semibold : .regular)
                        } icon: {
                            Image(systemName: destination.systemImage)
                                .foregroundStyle(isSelected ? effectiveAccent : effectiveAccent.opacity(0.75))
                        }
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded {
                            if navModel.selectedDestination == destination {
                                Task { @MainActor in
                                    navModel.selectSidebarDestination(destination)
                                }
                            }
                        })
                        .tag(destination)
                    }
                }

                Section(l10n.t("shortcuts")) {
                    Button {
                        navModel.isQuickSearchPresented = true
                    } label: {
                        Label {
                            Text(l10n.t("quickSearch"))
                        } icon: {
                            Image(systemName: "sparkle.magnifyingglass")
                                .foregroundStyle(effectiveAccent.opacity(0.85))
                        }
                    }
                    .buttonStyle(.plain)
                    appearanceToggle
                }
            }

            Divider()
                .opacity(0.35)

            Button {
                navModel.openUserProfileSheet()
            } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(effectiveAccent.opacity(0.16))
                        .frame(
                            width: 32 * JHAdaptiveChrome.scale(for: duo.viewportSize.width),
                            height: 32 * JHAdaptiveChrome.scale(for: duo.viewportSize.width)
                        )
                        .overlay {
                            if let user = client.bootstrapState.userName, let first = user.first {
                                Text(String(first).uppercased())
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(effectiveAccent)
                            } else {
                                Image(systemName: "person.fill")
                                    .font(.caption)
                                    .foregroundStyle(effectiveAccent)
                            }
                        }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(
                            client.bootstrapState.hasLoggedIn
                                ? (client.bootstrapState.userName ?? l10n.t("signedIn"))
                                : l10n.t("signIn")
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                        drawerLanStatusBadge(l10n: l10n)
                    }
                    Spacer(minLength: 0)
                    Button {
                        isQuickLanSheetPresented = true
                    } label: {
                        Image(systemName: (client.cachedLanStatus?.indicatorState == .disabled) ? "wifi.slash" : "wifi")
                            .font(.caption)
                            .foregroundStyle(
                                client.cachedLanStatus?.indicatorState == .connected
                                    ? Color.green
                                    : (client.cachedLanStatus?.indicatorState == .enabledIdle ? Color.blue : Color.red)
                            )
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(l10n.t("lanSharing"))

                    Image(systemName: "ellipsis")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var hidesHostToolbar: Bool {
        navModel.activeReaderRequest != nil
            || navModel.isLanSilentModePresented
            || client.isLocked
    }

    #if os(macOS)
    /// On macOS, `destinationStack` and `readerOverlay` share the single
    /// `NSWindow` toolbar. Passing `.toolbar(.hidden)` from `destinationStack`
    /// while `ReaderView` is visible hides the reader's back/action buttons and
    /// the sidebar toggle button too.
    private var hidesHostWindowToolbar: Bool {
        navModel.isLanSilentModePresented || client.isLocked
    }
    #endif

    @ViewBuilder
    private var readerOverlay: some View {
        if let readerRequest = navModel.activeReaderRequest {
            ReaderView(
                client: client,
                request: readerRequest,
                onDismiss: {
                    navModel.closeReader()
                }
            )
            .id(readerRequest.id)
            .zIndex(50)
            .transition(
                reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.93)),
                        removal: .opacity.combined(with: .scale(scale: 0.96))
                    )
            )
        }
    }

    private var sidebarSelection: Binding<JHenTaiDestination?> {
        Binding(
            get: { navModel.selectedDestination },
            set: { newValue in
                if let newValue {
                    // Defer out of NavigationSplitView's selection/layout pass
                    // to avoid SwiftUI's macOS NavigationColumnState.boundPathChange crash.
                    Task { @MainActor in
                        navModel.selectSidebarDestination(newValue)
                    }
                }
            }
        )
    }

    // MARK: - Shared Destination Navigation Stack

    private func pathBinding(for destination: JHenTaiDestination) -> Binding<[GalleryDTO]> {
        switch destination {
        case .downloads:
            return $navModel.downloadsPath
        case .settings:
            return $navModel.settingsPath
        case .search:
            return $navModel.searchPath
        case .home, .popular, .ranklist, .watched, .favorite, .history:
            return $navModel.mainSitePath
        }
    }

    #if os(macOS)
    /// macOS NavigationSplitView detail host that avoids nesting a
    /// `NavigationStack(path:)` bound to `[GalleryDTO]`, which triggers
    /// SwiftUI's fatal `NavigationColumnState.boundPathChange` assertion on
    /// macOS 27.4 and stalls sidebar animations.
    @ViewBuilder
    private func macDetailHost(for destination: JHenTaiDestination) -> some View {
        let activeGallery = navModel.detailPath.last
        let hidesBaseStack = activeGallery != nil || navModel.activeReaderRequest != nil
        NavigationStack {
            destinationRootContent(for: destination)
                .id(destination)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
        }
        .id(navModel.splitDetailStackID)
        .opacity(hidesBaseStack ? 0 : 1)
        .scaleEffect(hidesBaseStack && !reduceMotion ? 0.985 : 1.0)
        .allowsHitTesting(!hidesBaseStack)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: navModel.selectedDestination)
        .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.08), value: activeGallery?.id)
        .overlay {
            if let gallery = activeGallery, navModel.activeReaderRequest == nil {
                GalleryDetailView(
                    client: client,
                    gallery: gallery,
                    onOpenReader: { request in
                        navModel.openReader(request)
                    },
                    onTagSelected: { tagQuery in
                        navModel.navigateToSearch(keyword: tagQuery)
                    },
                    onBack: {
                        navModel.popGallery()
                    }
                )
                .id(gallery.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.94)),
                            removal: .opacity.combined(with: .scale(scale: 0.96))
                        )
                )
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            navModel.popGallery()
                        } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .help(client.l10n.t("back"))
                    }
                }
            }
        }
    }
    #endif

    @ViewBuilder
    private func destinationStack(
        for destination: JHenTaiDestination,
        wrapRootInDrawer: Bool = false
    ) -> some View {
        GalleryZoomNavigationStack(path: pathBinding(for: destination)) { galleryZoomNamespace in
            Group {
                if wrapRootInDrawer {
                    ContentShiftDrawerView(
                        isOpen: $navModel.isCompactDrawerOpen,
                        isGestureEnabled: navModel.canSwipeCompactDrawer
                    ) {
                        compactDrawerPanel
                    } content: {
                        destinationRootContent(for: destination)
                    }
                } else {
                    destinationRootContent(for: destination)
                        .id(destination)
                }
            }
            .navigationDestination(for: GalleryDTO.self) { gallery in
                let detail = GalleryDetailView(
                    client: client,
                    gallery: gallery,
                    onOpenReader: { request in
                        navModel.openReader(request)
                    },
                    onTagSelected: { tagQuery in
                        navModel.navigateToSearch(keyword: tagQuery)
                    },
                    onBack: {
                        navModel.popGallery()
                    }
                )
                #if os(iOS)
                detail.navigationTransition(.zoom(sourceID: gallery.id, in: galleryZoomNamespace))
                #else
                detail.navigationTransition(.automatic)
                #endif
            }
        }
    }

    @ViewBuilder
    private func destinationRootContent(for destination: JHenTaiDestination) -> some View {
        switch destination {
        case .home:
            GalleryListView(client: client, source: .gallery, navModel: navModel)
        case .popular:
            GalleryListView(client: client, source: .popular, navModel: navModel)
        case .ranklist:
            GalleryListView(client: client, source: .ranklist, navModel: navModel)
        case .watched:
            GalleryListView(client: client, source: .watched, navModel: navModel)
        case .favorite:
            GalleryListView(client: client, source: .favorite, navModel: navModel)
        case .history:
            GalleryListView(client: client, source: .history, navModel: navModel)
        case .search:
            SearchView(client: client, navModel: navModel)
        case .downloads:
            DownloadsView(client: client, navModel: navModel)
        case .settings:
            SettingsRootView(
                client: client,
                navModel: navModel,
                onRequestSwitchToFlutter: onRequestSwitchToFlutter
            )
        }
    }

    // MARK: - Static Launch Splash

    private var engineBootPlaceholder: some View {
        ZStack {
            #if canImport(UIKit)
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()
            #elseif canImport(AppKit)
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
            #else
            Color.clear
                .ignoresSafeArea()
            #endif

            Text("JHenTai-Next")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct GalleryZoomNavigationStack<Content: View>: View {
    @Namespace private var galleryZoomNamespace
    @Binding var path: [GalleryDTO]
    @ViewBuilder let content: (Namespace.ID) -> Content

    var body: some View {
        NavigationStack(path: $path) {
            content(galleryZoomNamespace)
        }
        .environment(\.galleryZoomNamespace, galleryZoomNamespace)
    }
}
