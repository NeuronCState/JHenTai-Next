import Foundation
import SwiftUI

/// Main-actor observable client for `jhentai/native_bridge` RPCs and
/// `jhentai/native_events` push notifications.
@MainActor
public final class JHenTaiBridgeClient: ObservableObject {
    public let transport: any NativeBridgeTransport

    @Published public private(set) var bootstrapState: NativeBootstrapState {
        didSet { JHL10n.setAppLocale(bootstrapState.locale) }
    }
    @Published public private(set) var isEngineReady: Bool
    @Published public private(set) var isLocked: Bool
    @Published public private(set) var activeToast: ToastEvent?
    @Published public private(set) var activeSnack: SnackEvent?
    @Published public private(set) var downloadProgress: [String: DownloadProgressEvent] = [:]
    @Published public private(set) var lastSettingsChange: SettingsChangedEvent?
    @Published public private(set) var localizedStrings: [String: String] = [:]
    @Published public var pendingDeepLinkURL: String?
    @Published public private(set) var aiModelProgress: [String: AIModelProgressEvent] = [:]
    @Published public var incomingPairingRequest: LanPairingRequestDTO?
    /// A pairing this device started that waits for the user to compare codes.
    @Published public var outgoingPairing: LanPairingRequestDTO?
    @Published public internal(set) var cachedLanStatus: LanStatusDTO?
    @Published public var isLanSilentModeActive: Bool = false
    @Published public private(set) var isGalleryTextAutoTranslateEnabled: Bool
    /// Non-@Published cache so per-card translations never broadcast
    /// `objectWillChange` to the entire root view hierarchy.
    public private(set) var galleryTextTranslations: [String: String] = [:]
    @Published public private(set) var favoriteRevision: Int = 0
    @Published public private(set) var historyRevision: Int = 0

    /// Lite ships no third-party AI runtime; only Apple system AI is usable.
    public var isLiteEdition: Bool { bootstrapState.isLiteEdition ?? false }

    private let onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)?
    private var eventTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var snackDismissTask: Task<Void, Never>?
    private var inFlightGalleryTextTasks: [String: Task<String, Never>] = [:]
    private static let maxConcurrentGalleryTextTranslations = 3
    private var activeGalleryTextTranslations = 0
    private var galleryTextTranslationWaiters: [CheckedContinuation<Void, Never>] = []
    private let decoder = JSONDecoder()
    /// Bumped whenever bootstrapState can have been updated from newer info.
    /// The initial bootstrap RPC response is dropped if this changed in flight.
    private var bootstrapRevision: UInt64 = 0

    public init(
        transport: any NativeBridgeTransport,
        initialBootstrap: NativeBootstrapState? = nil,
        onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.transport = transport
        let initial = initialBootstrap ?? NativeBootstrapState()
        self.bootstrapState = initial
        JHL10n.setAppLocale(initial.locale)
        self.isEngineReady = initial.ready
        self.isLocked = initial.lockEnabled
        self.isGalleryTextAutoTranslateEnabled = initial.autoTranslateGalleryText ?? false
        self.onRequestSwitchToFlutter = onRequestSwitchToFlutter
    }

    deinit {
        eventTask?.cancel()
        toastDismissTask?.cancel()
        snackDismissTask?.cancel()
    }

    /// Starts listening to `jhentai/native_events` and fetches the current bootstrap state.
    public func start() {
        guard eventTask == nil else { return }
        let stream = transport.events
        eventTask = Task { [weak self] in
            for await box in stream {
                guard let self, !Task.isCancelled else { break }
                if let event = NativeBridgeEvent.parse(from: box) {
                    self.handle(event: event)
                }
            }
        }

        let revisionAtStart = bootstrapRevision
        Task { [weak self] in
            guard let self else { return }
            guard let state = try? await self.getBootstrapState() else { return }
            // An engine.ready/settings event that landed while this RPC was in
            // flight is newer than this snapshot; applying it would roll
            // bootstrapState (theme/locale/lock state) back to stale values.
            guard self.bootstrapRevision == revisionAtStart else { return }
            self.applyBootstrapState(state)
        }
    }

    public func stop() {
        eventTask?.cancel()
        eventTask = nil
    }

    public func unlock() {
        isLocked = false
    }

    public func lockNow() {
        if bootstrapState.lockEnabled {
            isLocked = true
        }
    }

    public func lockIfEnabled() {
        guard !isLanSilentModeActive else { return }
        if bootstrapState.lockEnabled && (bootstrapState.enableAuthOnResume ?? false) {
            isLocked = true
        }
    }

    internal func applyLocalSecuritySettings(
        lockEnabled: Bool? = nil,
        enableAuthOnResume: Bool? = nil,
        enablePasswordAuth: Bool? = nil,
        enableBiometricAuth: Bool? = nil,
        supportBiometricAuth: Bool? = nil,
        encryptedPassword: String? = nil
    ) {
        bootstrapRevision &+= 1
        if let lockEnabled {
            bootstrapState.lockEnabled = lockEnabled
        }
        if let enableAuthOnResume {
            bootstrapState.enableAuthOnResume = enableAuthOnResume
        }
        if let enablePasswordAuth {
            bootstrapState.enablePasswordAuth = enablePasswordAuth
        }
        if let enableBiometricAuth {
            bootstrapState.enableBiometricAuth = enableBiometricAuth
        }
        if let supportBiometricAuth {
            bootstrapState.supportBiometricAuth = supportBiometricAuth
        }
        if let encryptedPassword {
            bootstrapState.encryptedPassword = encryptedPassword
        }
    }

    /// Loads the security section when bootstrap does not yet include the PIN hash.
    public func refreshAppLockPolicy() async -> AppLockPolicy {
        if let section = try? await getDetailedSettingsSection("security") {
            let policy = AppLockPolicy(
                enablePasswordAuth: section.values["enablePasswordAuth"]?.boolValue ?? false,
                enableBiometricAuth: section.values["enableBiometricAuth"]?.boolValue ?? false,
                supportBiometricAuth: section.values["supportBiometricAuth"]?.boolValue ?? false,
                encryptedPassword: section.values["encryptedPassword"]?.stringValue ?? ""
            )
            applyLocalSecuritySettings(
                lockEnabled: policy.lockEnabled,
                enablePasswordAuth: policy.enablePasswordAuth,
                enableBiometricAuth: policy.enableBiometricAuth,
                supportBiometricAuth: policy.supportBiometricAuth,
                encryptedPassword: policy.encryptedPassword
            )
            return policy
        }
        return bootstrapState.appLockPolicy
    }

    internal func applyLocalListMode(_ listMode: String) {
        guard !listMode.isEmpty else { return }
        bootstrapRevision &+= 1
        bootstrapState.listMode = listMode
    }

    internal func applyLocalPageListModes(_ updates: [String: JSONValue]) {
        bootstrapRevision &+= 1
        var modes = bootstrapState.pageListMode ?? [:]
        for (route, value) in updates {
            if let raw = value.stringValue, NativeGalleryListMode(rawValue: raw) != nil {
                modes[route] = raw
            } else if value == .null || value.stringValue == "global" {
                modes.removeValue(forKey: route)
            }
        }
        bootstrapState.pageListMode = modes
    }

    public func dismissToast() {
        toastDismissTask?.cancel()
        activeToast = nil
    }

    public func dismissSnack() {
        snackDismissTask?.cancel()
        activeSnack = nil
    }

    /// Helper for displaying a local toast from SwiftUI actions.
    public func showLocalToast(_ message: String, isShort: Bool = true) {
        presentToast(ToastEvent(message: message, isCenter: false, isShort: isShort))
    }

    public func refreshLanStatus() async {
        let status = try? await getLanStatus()
        cachedLanStatus = status
    }

    /// Localized string helper driven by `bootstrapState.locale` + Dart `app.getLocalizedStrings`.
    public var l10n: JHL10n {
        JHL10n(locale: bootstrapState.locale, overrides: localizedStrings)
    }

    public func t(_ key: String) -> String {
        l10n.t(key)
    }

    /// Preferred SwiftUI color scheme derived from `bootstrapState.themeMode`.
    public var preferredColorScheme: ColorScheme? {
        switch bootstrapState.themeMode.lowercased() {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    // MARK: - Event Handling

    internal func handle(event: NativeBridgeEvent) {
        switch event {
        case .engineReady(let state):
            bootstrapRevision &+= 1
            applyBootstrapState(state)
        case .uiToast(let toast):
            presentToast(toast)
        case .uiSnack(let snack):
            presentSnack(snack)
        case .settingsChanged(let changed):
            if changed.bootstrapState != nil
                || (changed.section == "preference" && changed.key == "locale")
                || changed.section == "security" {
                bootstrapRevision &+= 1
            }
            lastSettingsChange = changed
            if let state = changed.bootstrapState {
                applyBootstrapState(state)
            }
            if changed.section == "preference", changed.key == "locale" {
                if let nextLocale = changed.value?.stringValue, !nextLocale.isEmpty {
                    bootstrapState.locale = nextLocale
                }
                Task { [weak self] in
                    _ = try? await self?.getLocalizedStrings()
                }
            }
            if changed.section == "lan" {
                Task { [weak self] in await self?.refreshLanStatus() }
            }
            if changed.section == "history" {
                historyRevision &+= 1
            }
            if changed.section == "security", changed.bootstrapState == nil {
                if changed.key == "enableBiometricAuth" || changed.key == "enablePasswordAuth",
                   let enabled = changed.value?.boolValue {
                    bootstrapState.lockEnabled = enabled
                } else if changed.key == "enableAuthOnResume",
                          let enabled = changed.value?.boolValue {
                    bootstrapState.enableAuthOnResume = enabled
                }
            }
            if changed.section == "style",
               changed.key == "appleVisualStyle" || changed.key == "preferNativeAppleUI" {
                let shouldUseNative = changed.bootstrapState?.effectiveUseNativeAppleUI
                    ?? (changed.key == "appleVisualStyle" ? (changed.value?.boolValue ?? true) : bootstrapState.effectiveUseNativeAppleUI)
                if !shouldUseNative {
                    onRequestSwitchToFlutter?()
                }
            }
        case .downloadProgress(let progress):
            downloadProgress["\(progress.kind):\(progress.gid)"] = progress
        case .appOpenUrl(let url):
            pendingDeepLinkURL = url
        case .aiModelProgress(let progress):
            aiModelProgress["\(progress.area):\(progress.id)"] = progress
        case .lanPairingRequest(let req):
            if req.isOutgoing {
                outgoingPairing = req
            } else {
                incomingPairingRequest = req
            }
        case .lanSilentModeChanged(let enabled):
            bootstrapRevision &+= 1
            isLanSilentModeActive = enabled
        case .unknown:
            break
        }
    }

    public func updateAutoTranslateGalleryTextEnabled(_ enabled: Bool, clearCache: Bool = false) {
        isGalleryTextAutoTranslateEnabled = enabled
        if clearCache || !enabled {
            galleryTextTranslations.removeAll()
            for task in inFlightGalleryTextTasks.values {
                task.cancel()
            }
            inFlightGalleryTextTasks.removeAll()
        }
    }

    internal func inFlightGalleryTextTask(_ text: String) -> Task<String, Never>? {
        inFlightGalleryTextTasks[text]
    }

    internal func setInFlightGalleryTextTask(_ text: String, task: Task<String, Never>?) {
        inFlightGalleryTextTasks[text] = task
    }

    internal func acquireGalleryTextTranslationSlot() async {
        if activeGalleryTextTranslations < Self.maxConcurrentGalleryTextTranslations {
            activeGalleryTextTranslations += 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            galleryTextTranslationWaiters.append(continuation)
        }
    }

    internal func releaseGalleryTextTranslationSlot() {
        if let next = galleryTextTranslationWaiters.first {
            galleryTextTranslationWaiters.removeFirst()
            next.resume()
        } else if activeGalleryTextTranslations > 0 {
            activeGalleryTextTranslations -= 1
        }
    }

    internal func storeGalleryTextTranslation(_ text: String, translated: String) {
        galleryTextTranslations[text] = translated
    }

    private func applyBootstrapState(_ state: NativeBootstrapState) {
        let wasReady = isEngineReady
        let previousLocale = bootstrapState.locale
        bootstrapState = state
        // A bootstrap RPC that finishes after engine.ready must not flip readiness back off.
        if state.ready || !wasReady {
            isEngineReady = state.ready
        }
        if let silent = state.silentModeActive {
            isLanSilentModeActive = silent
        }
        let nextAutoTranslate = state.autoTranslateGalleryText ?? false
        if isGalleryTextAutoTranslateEnabled != nextAutoTranslate {
            updateAutoTranslateGalleryTextEnabled(nextAutoTranslate, clearCache: !nextAutoTranslate)
        }
        if !wasReady && state.ready && state.lockEnabled {
            isLocked = true
        }
        if state.ready && (!wasReady || state.locale != previousLocale || localizedStrings.isEmpty) {
            Task { [weak self] in
                _ = try? await self?.getLocalizedStrings()
                await self?.refreshLanStatus()
            }
        }
    }

    private func presentToast(_ toast: ToastEvent) {
        toastDismissTask?.cancel()
        activeToast = toast
        let durationNs: UInt64 = toast.isShort ? 2_200_000_000 : 3_800_000_000
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            self?.activeToast = nil
        }
    }

    private func presentSnack(_ snack: SnackEvent) {
        snackDismissTask?.cancel()
        activeSnack = snack
        let durationNs: UInt64 = snack.isShort ? 3_500_000_000 : 5_500_000_000
        snackDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            self?.activeSnack = nil
        }
    }

    // MARK: - App & Bootstrap RPCs

    public func getBootstrapState() async throws -> NativeBootstrapState {
        let box = try await transport.invoke(method: "app.getBootstrapState", arguments: [:])
        return try box.decode(NativeBootstrapState.self, decoder: decoder)
    }

    @discardableResult
    public func setNativeMode(_ enabled: Bool) async throws -> SetNativeModeResponse {
        let box = try await transport.invoke(
            method: "app.setNativeMode",
            arguments: ["enabled": enabled]
        )
        return try box.decode(SetNativeModeResponse.self, decoder: decoder)
    }

    @discardableResult
    public func setAppleVisualStyle(
        _ enabled: Bool,
        preferNativeUI: Bool? = nil
    ) async throws -> SetAppleVisualStyleResponse {
        var args: [String: any Sendable] = ["enabled": enabled]
        if let preferNativeUI {
            args["preferNativeUI"] = preferNativeUI
        }
        let box = try await transport.invoke(
            method: "app.setAppleVisualStyle",
            arguments: args
        )
        let response = try box.decode(SetAppleVisualStyleResponse.self, decoder: decoder)
        bootstrapRevision &+= 1
        bootstrapState.appleVisualStyle = response.appleVisualStyle
        if let prefer = response.preferNativeAppleUI {
            bootstrapState.preferNativeAppleUI = prefer
        }
        if let useNative = response.useNativeAppleUI {
            bootstrapState.useNativeAppleUI = useNative
        }
        if !response.effectiveUseNativeAppleUI {
            onRequestSwitchToFlutter?()
        }
        return response
    }

    @discardableResult
    public func setThemeMode(_ themeMode: String) async throws -> SetThemeModeResponse {
        let box = try await transport.invoke(
            method: "app.setThemeMode",
            arguments: ["themeMode": themeMode]
        )
        let response = try box.decode(SetThemeModeResponse.self, decoder: decoder)
        bootstrapRevision &+= 1
        bootstrapState.themeMode = response.themeMode
        return response
    }

    public func getLocalizedStrings(keys: [String]? = nil) async throws -> LocalizedStringsResponse {
        var args: [String: any Sendable] = [:]
        if let keys {
            args["keys"] = keys
        }
        let box = try await transport.invoke(method: "app.getLocalizedStrings", arguments: args)
        let response = try box.decode(LocalizedStringsResponse.self, decoder: decoder)
        localizedStrings.merge(response.strings) { _, new in new }
        return response
    }

    public func invokeSnackAction(actionId: String) async throws -> Bool {
        let box = try await transport.invoke(
            method: "ui.invokeSnackAction",
            arguments: ["actionId": actionId]
        )
        return (box.dictionary?["invoked"] as? Bool) ?? false
    }

    // MARK: - Image Resolution RPC

    public func resolveImagePath(
        url: String,
        headers: [String: String]? = nil,
        galleryId: Int? = nil,
        pageIndex: Int? = nil,
        forceRefresh: Bool = false
    ) async throws -> ResolvedImageResult {
        var args: [String: any Sendable] = [
            "url": url,
            "forceRefresh": forceRefresh,
        ]
        if let headers { args["headers"] = headers }
        if let galleryId { args["galleryId"] = galleryId }
        if let pageIndex { args["pageIndex"] = pageIndex }

        let box = try await transport.invoke(method: "image.resolveImagePath", arguments: args)
        let result = try box.decode(ResolvedImageResult.self, decoder: decoder)
        guard !result.filePath.isEmpty else {
            throw NativeBridgeError.missingFilePath
        }
        return result
    }

    // MARK: - Gallery & Search RPCs

    public func fetchGalleryList(
        source: GallerySource,
        prevGid: String? = nil,
        nextGid: String? = nil,
        pageIndex: Int? = nil,
        ranklistType: RanklistType? = nil,
        category: String? = nil,
        favcat: Int? = nil,
        searchConfig: [String: JSONValue]? = nil,
        useCacheIfAvailable: Bool = true,
        timeline: Bool? = nil,
        redirectUrl: String? = nil
    ) async throws -> GalleryListResponse {
        var args: [String: any Sendable] = [
            "source": source.rawValue,
            "useCacheIfAvailable": useCacheIfAvailable,
        ]
        if let prevGid { args["prevGid"] = prevGid }
        if let nextGid { args["nextGid"] = nextGid }
        if let pageIndex { args["pageIndex"] = pageIndex }
        if let ranklistType { args["ranklistType"] = ranklistType.rawValue }
        if let category { args["category"] = category }
        if let favcat { args["favcat"] = favcat }
        if let timeline { args["timeline"] = timeline }
        if let redirectUrl, !redirectUrl.isEmpty { args["redirectUrl"] = redirectUrl }
        if let searchConfig {
            args["searchConfig"] = searchConfig.compactMapValues(\.sendableFoundationValue)
        }

        let box = try await transport.invoke(method: "gallery.fetchList", arguments: args)
        return try box.decode(GalleryListResponse.self, decoder: decoder)
    }

    public func fileSearch(imagePath: String, imageName: String? = nil) async throws -> FileSearchResponse {
        var args: [String: any Sendable] = ["imagePath": imagePath]
        if let imageName, !imageName.isEmpty {
            args["imageName"] = imageName
        }
        let box = try await transport.invoke(method: "gallery.fileSearch", arguments: args)
        return try box.decode(FileSearchResponse.self, decoder: decoder)
    }

    public func getListFilter(source: GallerySource) async throws -> ListFilterResponse {
        let box = try await transport.invoke(
            method: "gallery.getListFilter",
            arguments: ["source": source.rawValue]
        )
        return try box.decode(ListFilterResponse.self, decoder: decoder)
    }

    @discardableResult
    public func saveListFilter(
        source: GallerySource,
        searchConfig: [String: JSONValue]
    ) async throws -> ListFilterResponse {
        let sanitized = searchConfig.compactMapValues(\.sendableFoundationValue)
        let box = try await transport.invoke(
            method: "gallery.saveListFilter",
            arguments: [
                "source": source.rawValue,
                "searchConfig": sanitized,
            ]
        )
        return try box.decode(ListFilterResponse.self, decoder: decoder)
    }

    public func getQuickSearches() async throws -> [QuickSearchItem] {
        let box = try await transport.invoke(method: "gallery.getQuickSearches", arguments: [:])
        return try box.decode(QuickSearchListResponse.self, decoder: decoder).items
    }

    @discardableResult
    public func deleteQuickSearch(name: String) async throws -> Bool {
        let box = try await transport.invoke(
            method: "gallery.deleteQuickSearch",
            arguments: ["name": name]
        )
        return (box.dictionary?["ok"] as? Bool) ?? true
    }

    public func getSearchHistory() async throws -> [SearchHistoryItem] {
        let box = try await transport.invoke(method: "gallery.getSearchHistory", arguments: [:])
        return try box.decode(SearchHistoryResponse.self, decoder: decoder).items
    }

    public func getTagSuggestions(query: String, limit: Int = 20) async throws -> [TagSuggestionItem] {
        let box = try await transport.invoke(
            method: "gallery.getTagSuggestions",
            arguments: ["query": query, "limit": limit]
        )
        return try box.decode(TagSuggestionsResponse.self, decoder: decoder).items
    }

    // MARK: - Gallery Details RPCs

    public func fetchGalleryDetail(
        gid: Int,
        token: String,
        galleryUrl: String? = nil,
        useCacheIfAvailable: Bool = true
    ) async throws -> GalleryDetailDTO {
        var args: [String: any Sendable] = [
            "gid": gid,
            "token": token,
            "useCacheIfAvailable": useCacheIfAvailable,
        ]
        if let galleryUrl { args["galleryUrl"] = galleryUrl }
        let box = try await transport.invoke(method: "details.fetch", arguments: args)
        return try box.decode(GalleryDetailDTO.self, decoder: decoder)
    }

    public func fetchThumbnails(
        gid: Int,
        token: String,
        pageIndex: Int,
        galleryUrl: String? = nil,
        useCacheIfAvailable: Bool = true
    ) async throws -> FetchThumbnailsResponse {
        var args: [String: any Sendable] = [
            "gid": gid,
            "token": token,
            "pageIndex": pageIndex,
            "useCacheIfAvailable": useCacheIfAvailable,
        ]
        if let galleryUrl { args["galleryUrl"] = galleryUrl }
        let box = try await transport.invoke(method: "details.fetchThumbnails", arguments: args)
        return try box.decode(FetchThumbnailsResponse.self, decoder: decoder)
    }

    public func fetchComments(
        gid: Int,
        token: String,
        galleryUrl: String? = nil,
        useCacheIfAvailable: Bool = true
    ) async throws -> [CommentDTO] {
        var args: [String: any Sendable] = [
            "gid": gid,
            "token": token,
            "useCacheIfAvailable": useCacheIfAvailable,
        ]
        if let galleryUrl { args["galleryUrl"] = galleryUrl }
        let box = try await transport.invoke(method: "details.fetchComments", arguments: args)
        return try box.decode(FetchCommentsResponse.self, decoder: decoder).comments
    }

    public func toggleFavorite(
        gid: Int,
        token: String,
        favIndex: Int? = nil,
        note: String? = nil,
        galleryUrl: String? = nil
    ) async throws -> FavoriteToggleResponse {
        var args: [String: any Sendable] = [
            "gid": gid,
            "token": token,
        ]
        if let favIndex { args["favIndex"] = favIndex }
        if let note { args["note"] = note }
        if let galleryUrl { args["galleryUrl"] = galleryUrl }
        let box = try await transport.invoke(method: "details.toggleFavorite", arguments: args)
        let response = try box.decode(FavoriteToggleResponse.self, decoder: decoder)
        favoriteRevision &+= 1
        return response
    }

    // MARK: - Downloads RPCs

    func reconcileDownloadProgress(with summary: DownloadSummaryDTO) {
        let activeGalleryKeys = summary.galleries
            .filter { $0.status == "downloading" }.map { "gallery:\($0.gid)" }
        let activeArchiveKeys = summary.archives
            .filter { !["completed", "paused", "needReUnlock"].contains($0.status) }
            .map { "archive:\($0.gid)" }
        let activeKeys = Set(activeGalleryKeys + activeArchiveKeys)
        let reconciled = downloadProgress.filter { activeKeys.contains($0.key) }
        if reconciled != downloadProgress {
            downloadProgress = reconciled
        }
    }

    func liveDownloadProgress(kind: String, gid: Int, summaryStatus: String) -> DownloadProgressEvent? {
        // The last active event can still arrive after a terminal summary.
        guard (kind != "gallery" || summaryStatus != "downloaded"),
              (kind != "archive" || summaryStatus != "completed") else { return nil }
        return downloadProgress["\(kind):\(gid)"]
    }

    public func getDownloadSummary() async throws -> DownloadSummaryDTO {
        let box = try await transport.invoke(method: "download.getSummary", arguments: [:])
        return try box.decode(DownloadSummaryDTO.self, decoder: decoder)
    }

    // MARK: - Settings RPCs

    public func getSettingsSnapshot() async throws -> SettingsSnapshot {
        let box = try await transport.invoke(method: "settings.getSnapshot", arguments: [:])
        return try box.decode(SettingsSnapshot.self, decoder: decoder)
    }

    @discardableResult
    public func updateSetting(
        section: String,
        key: String,
        value: any Sendable
    ) async throws -> SettingsUpdateResponse {
        let box = try await transport.invoke(
            method: "settings.update",
            arguments: [
                "section": section,
                "key": key,
                "value": value,
            ]
        )
        return try box.decode(SettingsUpdateResponse.self, decoder: decoder)
    }
}

private struct NativeBridgeClientKey: EnvironmentKey {
    static let defaultValue: JHenTaiBridgeClient? = nil
}

public extension EnvironmentValues {
    var nativeBridgeClient: JHenTaiBridgeClient? {
        get { self[NativeBridgeClientKey.self] }
        set { self[NativeBridgeClientKey.self] = newValue }
    }
}
