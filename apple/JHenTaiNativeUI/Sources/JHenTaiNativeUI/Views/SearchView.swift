import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
#endif

/// Pure URL detector for direct E-Hentai / ExHentai gallery (`/g/<gid>/<token>`)
/// and image page (`/s/<hash>/<gid>-<page>`) links typed into Search.
public enum SearchURLDetector {
    public struct DirectGalleryMatch: Sendable, Equatable {
        public let gid: Int
        public let token: String
        public let url: String
    }

    public static func detectDirectGallery(in text: String) -> DirectGalleryMatch? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("e-hentai.org/g/") || trimmed.contains("exhentai.org/g/") else {
            return nil
        }
        guard let url = URL(string: trimmed) else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3, parts[0] == "g", let gid = Int(parts[1]), !parts[2].isEmpty else {
            return nil
        }
        return DirectGalleryMatch(gid: gid, token: parts[2], url: trimmed)
    }

    public static func isImagePageURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("e-hentai.org/s/") || trimmed.contains("exhentai.org/s/")
    }
}

/// User-saved or currently selected multi-search tag persisted in `@AppStorage`.
public struct SavedSearchTag: Sendable, Equatable, Hashable, Codable, Identifiable {
    public static let storageKey = "jhentai.native.savedSearchTags"

    public let namespace: String
    public let key: String
    public let translatedNamespace: String?
    public let tagName: String?

    public var id: String { "\(namespace):\(key)" }

    public var displayText: String {
        if let tagName, !tagName.isEmpty {
            return tagName
        }
        return key
    }

    public var queryToken: String {
        if key.contains(" ") {
            return "\(namespace):\"\(key)$\""
        }
        return "\(namespace):\(key)$"
    }

    public init(
        namespace: String,
        key: String,
        translatedNamespace: String? = nil,
        tagName: String? = nil
    ) {
        self.namespace = namespace
        self.key = key
        self.translatedNamespace = translatedNamespace
        self.tagName = tagName
    }

    public static func decodeList(from json: String) -> [SavedSearchTag] {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([SavedSearchTag].self, from: data) else {
            return []
        }
        return decoded
    }

    public static func encodeList(_ tags: [SavedSearchTag]) -> String {
        guard let data = try? JSONEncoder().encode(tags),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    public static func encodeJSON(_ tags: [SavedSearchTag]) -> JSONValue {
        .array(tags.map { tag in
            var object: [String: JSONValue] = [
                "namespace": .string(tag.namespace),
                "key": .string(tag.key),
            ]
            if let translatedNamespace = tag.translatedNamespace, !translatedNamespace.isEmpty {
                object["translatedNamespace"] = .string(translatedNamespace)
            }
            if let tagName = tag.tagName, !tagName.isEmpty {
                object["tagName"] = .string(tagName)
            }
            return .object(object)
        })
    }

    public static func decodeJSON(_ value: JSONValue?) -> [SavedSearchTag] {
        guard let items = value?.arrayValue else { return [] }
        return items.compactMap { item in
            guard let object = item.objectValue else { return nil }
            let namespace = object["namespace"]?.stringValue ?? ""
            let key = object["key"]?.stringValue ?? object["_key"]?.stringValue ?? ""
            guard !key.isEmpty else { return nil }
            return SavedSearchTag(
                namespace: namespace,
                key: key,
                translatedNamespace: object["translatedNamespace"]?.stringValue,
                tagName: object["tagName"]?.stringValue
            )
        }
    }
}

/// Dart `SearchType.values` order: gallery, popular, favorite, watched, history.
public enum SearchTypeWire {
    public static let names = ["gallery", "popular", "favorite", "watched", "history"]
    /// Scopes that can be routed through `gallery.fetchList(source: .search, searchConfig:)`.
    /// `history` is a local page-indexed source and has no URL path in Dart's `SearchConfig.toPath()`.
    public static let searchableNames = ["gallery", "popular", "favorite", "watched"]

    public static func parse(_ value: JSONValue?) -> String? {
        if let raw = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if let match = names.first(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) {
                return match
            }
            return raw
        }
        if let index = value?.intValue, names.indices.contains(index) {
            return names[index]
        }
        return nil
    }

    /// Parses a value that is safe to use as the keyword-search scope. Unknown values and
    /// the unsupported `history` source return nil so the caller keeps the default scope.
    public static func parseSearchScope(_ value: JSONValue?) -> String? {
        guard let parsed = parse(value), searchableNames.contains(parsed) else { return nil }
        return parsed
    }
}

/// One option in the Search scope picker.
public struct SearchScopeOption: Identifiable, Equatable, Sendable {
    public let value: String
    public let titleKey: String
    public var id: String { value }

    public init(value: String, titleKey: String) {
        self.value = value
        self.titleKey = titleKey
    }
}

/// Native Search filter state mapped to Dart `SearchConfig` keys.
public struct SearchFilterState: Sendable, Equatable {
    public static let searchScopeOptions: [SearchScopeOption] = [
        SearchScopeOption(value: "gallery", titleKey: "mainSite"),
        SearchScopeOption(value: "popular", titleKey: "popular"),
        SearchScopeOption(value: "favorite", titleKey: "favorite"),
        SearchScopeOption(value: "watched", titleKey: "watched"),
    ]

    public static let allCategories: [(key: String, label: String)] = [
        ("includeDoujinshi", "Doujinshi"),
        ("includeManga", "Manga"),
        ("includeArtistCG", "Artist CG"),
        ("includeGameCg", "Game CG"),
        ("includeWestern", "Western"),
        ("includeNonH", "Non-H"),
        ("includeImageSet", "Image Set"),
        ("includeCosplay", "Cosplay"),
        ("includeAsianPorn", "Asian Porn"),
        ("includeMisc", "Misc"),
    ]

    public var searchType: String = "gallery" // gallery | popular | favorite | watched
    public var includedCategories: Set<String> = Set(allCategories.map(\.key))
    public var minimumRating: Int = 1 // 1 = Any, 2..5 = stars
    public var pageAtLeast: String = ""
    public var pageAtMost: String = ""
    public var onlySearchExpunged = false
    public var language: String = ""
    public var searchFavoriteCategoryIndex: Int?
    public var tags: [SavedSearchTag] = []

    public init() {}

    public static let legacyGameCgKey = "includeGameCG"

    public var hasActiveFilters: Bool {
        searchType != "gallery" || hasActiveFilters(forScope: searchType)
    }

    public func hasActiveFilters(forScope fixedScope: String) -> Bool {
        includedCategories.count != Self.allCategories.count
            || onlySearchExpunged
            || minimumRating > 1
            || !pageAtLeast.trimmingCharacters(in: .whitespaces).isEmpty
            || !pageAtMost.trimmingCharacters(in: .whitespaces).isEmpty
            || !language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (fixedScope == "favorite" && searchFavoriteCategoryIndex != nil)
            || !tags.isEmpty
    }

    public mutating func reset() {
        self = SearchFilterState()
    }

    public mutating func apply(searchConfig: [String: JSONValue]) {
        reset()
        onlySearchExpunged = searchConfig["searchExpungedGalleries"]?.boolValue
            ?? searchConfig["onlySearchExpungedGalleries"]?.boolValue ?? false
        if let parsed = SearchTypeWire.parseSearchScope(searchConfig["searchType"]) {
            searchType = parsed
        }
        var hasExplicitCategoryKey = false
        var nextCategories = Set<String>()
        for cat in Self.allCategories {
            if let flag = Self.categoryFlag(in: searchConfig, key: cat.key) {
                hasExplicitCategoryKey = true
                if flag { nextCategories.insert(cat.key) }
            }
        }
        if hasExplicitCategoryKey {
            includedCategories = nextCategories
        }
        if let minR = searchConfig["minimumRating"]?.intValue {
            minimumRating = max(1, min(5, minR))
        }
        if let minP = searchConfig["pageAtLeast"]?.intValue, minP > 0 {
            pageAtLeast = String(minP)
        }
        if let maxP = searchConfig["pageAtMost"]?.intValue, maxP > 0 {
            pageAtMost = String(maxP)
        }
        if let language = searchConfig["language"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty {
            self.language = language
        }
        if let index = searchConfig["searchFavoriteCategoryIndex"]?.intValue {
            searchFavoriteCategoryIndex = index
        }
        tags = SavedSearchTag.decodeJSON(searchConfig["tags"])
    }

    public static func categoryFlag(in searchConfig: [String: JSONValue], key: String) -> Bool? {
        if let flag = searchConfig[key]?.boolValue { return flag }
        if key == "includeGameCg" { return searchConfig[legacyGameCgKey]?.boolValue }
        return nil
    }

    public func toSearchConfig(
        keyword: String,
        tags overrideTags: [SavedSearchTag]? = nil,
        includeHiddenFilters: Bool = true
    ) -> [String: JSONValue] {
        let resolvedTags = overrideTags ?? tags
        var config: [String: JSONValue] = [
            "keyword": .string(keyword),
            "searchType": .string(searchType),
            "onlySearchExpungedGalleries": .bool(onlySearchExpunged),
        ]
        if !resolvedTags.isEmpty {
            config["tags"] = SavedSearchTag.encodeJSON(resolvedTags)
        }
        guard includeHiddenFilters else {
            config["disableFilterForLanguage"] = .bool(true)
            config["disableFilterForUploader"] = .bool(true)
            config["disableFilterForTags"] = .bool(true)
            return config
        }
        config["minimumRating"] = .int(minimumRating)
        for cat in Self.allCategories {
            config[cat.key] = .bool(includedCategories.contains(cat.key))
        }
        if let minP = Int(pageAtLeast.trimmingCharacters(in: .whitespaces)), minP > 0 {
            config["pageAtLeast"] = .int(minP)
        }
        if let maxP = Int(pageAtMost.trimmingCharacters(in: .whitespaces)), maxP > 0 {
            config["pageAtMost"] = .int(maxP)
        }
        let trimmedLanguage = language.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLanguage.isEmpty {
            config["language"] = .string(trimmedLanguage)
        }
        if let searchFavoriteCategoryIndex {
            config["searchFavoriteCategoryIndex"] = .int(searchFavoriteCategoryIndex)
        }
        return config
    }
}

/// Native Search view with multi-tab sessions, strict 2-mode state (Discovery/Editing vs Results),
/// direct EH/EX URL detection, reverse image search, compact wrapping history chips,
/// tag autocomplete, native Filter sheet, and Save Quick Search.
@available(iOS 26.0, macOS 26.0, *)
public struct SearchView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel

    public init(client: JHenTaiBridgeClient, navModel: JHenTaiNavigationModel) {
        self.client = client
        self.navModel = navModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            if navModel.searchSessions.count > 1 {
                searchTabBar
                Divider()
            }
            SearchTabContentView(
                client: client,
                navModel: navModel,
                session: navModel.searchSession
            )
            .id(navModel.activeSearchSessionID)
        }
        .onChange(of: navModel.pendingSearchKeyword) { _, pending in
            guard !pending.isEmpty || navModel.pendingQuickSearchConfig != nil else { return }
            routePendingSearchToTabIfNeeded()
        }
        .onChange(of: navModel.pendingQuickSearchConfig) { _, cfg in
            guard cfg != nil else { return }
            routePendingSearchToTabIfNeeded()
        }
    }

    private func routePendingSearchToTabIfNeeded() {
        let pendingKeyword = navModel.pendingSearchKeyword
        let pendingConfig = navModel.pendingQuickSearchConfig
        guard !pendingKeyword.isEmpty || pendingConfig != nil else { return }
        let current = navModel.searchSession
        if current.isShowingResults {
            let trimmedCurrent = current.queryText.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedPending = pendingKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedCurrent != trimmedPending || pendingConfig != nil {
                navModel.addSearchTab(activate: true)
            }
        }
    }

    private var searchTabBar: some View {
        let l10n = client.l10n
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(navModel.searchSessions.enumerated()), id: \.element.id) { idx, tab in
                    SearchTabChip(
                        tab: tab,
                        index: idx,
                        isActive: tab.id == navModel.activeSearchSessionID,
                        defaultTitle: l10n.t("searchTabDefaultTitle"),
                        closeLabel: l10n.t("closeSearchTab"),
                        closeOthersLabel: l10n.t("closeOtherSearchTabs"),
                        onSelect: { navModel.selectSearchTab(tab.id) },
                        onClose: { navModel.closeSearchTab(tab.id) },
                        onCloseOthers: { navModel.closeOtherSearchTabs(keeping: tab.id) }
                    )
                }

                Button {
                    navModel.addSearchTab(activate: true)
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color.secondary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("newSearchTab"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct SearchTabChip: View {
    @ObservedObject var tab: SearchSession
    let index: Int
    let isActive: Bool
    let defaultTitle: String
    let closeLabel: String
    let closeOthersLabel: String
    let onSelect: () -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 4) {
                    if tab.fileSearchRedirectURL != nil {
                        Image(systemName: "photo")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    Text(tab.tabTitle ?? "\(defaultTitle) \(index + 1)")
                        .font(.caption.weight(isActive ? .semibold : .medium))
                        .lineLimit(1)
                }
                .frame(maxWidth: 150)
            }
            .buttonStyle(.plain)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(isActive ? .white.opacity(0.85) : .secondary)
                    .padding(3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(closeLabel)
        }
        .foregroundStyle(isActive ? .white : .primary)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(
            isActive ? Color.accentColor : Color.secondary.opacity(0.12),
            in: Capsule()
        )
        .contextMenu {
            Button(role: .destructive, action: onClose) {
                Label(closeLabel, systemImage: "xmark")
            }
            Button(action: onCloseOthers) {
                Label(closeOthersLabel, systemImage: "xmark.circle")
            }
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct SearchTabContentView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel

    @Environment(\.duoLayoutMetrics) private var duo
    @ObservedObject var session: SearchSession

    @State private var suppressQueryChangeReset: Bool = false
    @State private var isFileImporterPresented: Bool = false
    @State private var isUploadingFileSearch: Bool = false
    #if os(iOS)
    @State private var isPhotosPickerPresented: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    #endif
    private var listMode: NativeGalleryListMode {
        client.bootstrapState.galleryListMode(for: .search)
    }

    private var queryText: String {
        get { session.queryText }
        nonmutating set { session.queryText = newValue }
    }
    private var isShowingResults: Bool {
        get { session.isShowingResults }
        nonmutating set { session.isShowingResults = newValue }
    }
    private var results: [GalleryDTO] {
        get { session.results }
        nonmutating set { session.results = newValue }
    }
    private var totalCount: Int? {
        get { session.totalCount }
        nonmutating set { session.totalCount = newValue }
    }
    private var nextGid: String? {
        get { session.nextGid }
        nonmutating set { session.nextGid = newValue }
    }
    private var hasMore: Bool {
        get { session.hasMore }
        nonmutating set { session.hasMore = newValue }
    }
    private var isSearching: Bool {
        get { session.isSearching }
        nonmutating set { session.isSearching = newValue }
    }
    private var isLoadingMore: Bool {
        get { session.isLoadingMore }
        nonmutating set { session.isLoadingMore = newValue }
    }
    private var errorMessage: String? {
        get { session.errorMessage }
        nonmutating set { session.errorMessage = newValue }
    }
    private var loadMoreError: String? {
        get { session.loadMoreError }
        nonmutating set { session.loadMoreError = newValue }
    }
    private var activeResultsQuery: [String: JSONValue] {
        get { session.activeResultsQuery }
        nonmutating set { session.activeResultsQuery = newValue }
    }
    private var filter: SearchFilterState {
        get { session.filter }
        nonmutating set { session.filter = newValue }
    }
    private var useSearchFilters: Bool {
        get { session.useSearchFilters }
        nonmutating set { session.useSearchFilters = newValue }
    }
    private var tagSuggestions: [TagSuggestionItem] {
        get { session.tagSuggestions }
        nonmutating set { session.tagSuggestions = newValue }
    }
    private var selectedTags: [SavedSearchTag] {
        session.selectedTags
    }
    private var searchGeneration: SearchRequestGeneration {
        get { session.requestGeneration }
        nonmutating set { session.requestGeneration = newValue }
    }
    private var loadMoreGeneration: SearchRequestGeneration {
        get { session.loadMoreGeneration }
        nonmutating set { session.loadMoreGeneration = newValue }
    }

    @State private var isFilterSheetPresented: Bool = false
    @State private var isSaveQuickSearchAlertPresented: Bool = false
    @State private var quickSearchName: String = ""

    @State private var searchHistory: [SearchHistoryItem] = []
    @State private var isConfirmingClearHistory = false
    @AppStorage(SavedSearchTag.storageKey) private var savedTagsJSON: String = "[]"

    private var savedTags: [SavedSearchTag] {
        SavedSearchTag.decodeList(from: savedTagsJSON)
    }

    private func isTagSaved(_ tag: SavedSearchTag) -> Bool {
        savedTags.contains(where: { $0.id == tag.id })
    }

    private func toggleSaveTag(_ tag: SavedSearchTag) {
        var list = savedTags
        if let idx = list.firstIndex(where: { $0.id == tag.id }) {
            list.remove(at: idx)
        } else {
            list.insert(tag, at: 0)
        }
        savedTagsJSON = SavedSearchTag.encodeList(list)
    }

    private func toggleSelectTag(_ tag: SavedSearchTag) {
        session.toggleSelectedTag(tag)
    }

    private var combinedSearchKeyword: String {
        let tagTokens = selectedTags.map(\.queryToken)
        let raw = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = tagTokens
        if !raw.isEmpty {
            parts.append(raw)
        }
        return parts.joined(separator: " ")
    }

    init(client: JHenTaiBridgeClient, navModel: JHenTaiNavigationModel, session: SearchSession) {
        self.client = client
        self.navModel = navModel
        self.session = session
    }

    public var body: some View {
        let l10n = client.l10n
        Group {
            if isShowingResults {
                if isSearching && results.isEmpty {
                    ProgressView(l10n.t("searching"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: queryText)
                } else {
                    resultsGrid
                }
            } else {
                discoveryLanding
            }
        }
        .navigationTitle(l10n.t("search"))
        .searchable(text: $session.queryText, prompt: l10n.t("searchPrompt"))
        #if os(iOS)
        .searchToolbarBehavior(.minimize)
        #endif
        .scrollEdgeEffectStyle(.soft, for: .top)
        .onSubmit(of: .search) {
            Task { await executeSearch() }
        }
        .onChange(of: session.queryText) { _, newValue in
            if suppressQueryChangeReset {
                suppressQueryChangeReset = false
                return
            }
            // Strict 2-mode rule: manual editing reveals suggestions/history immediately.
            _ = searchGeneration.begin()
            _ = loadMoreGeneration.begin()
            session.fileSearchRedirectURL = nil
            session.fileSearchLabel = nil
            isShowingResults = false
            isSearching = false
            isLoadingMore = false
            loadMoreError = nil
            scheduleSuggestions(for: newValue)
        }
        .onAppear { GalleryStatusBroadcast.register(navModel) }
        .toolbar {
            #if os(macOS)
            let showsSearchToolbar = navModel.activeReaderRequest == nil && navModel.detailPath.isEmpty
            #else
            let showsSearchToolbar = true
            #endif
            if showsSearchToolbar {
                ToolbarItemGroup(placement: .automatic) {
                    Menu {
                        Button(l10n.t("editSearchFilters")) { isFilterSheetPresented = true }
                        Toggle(l10n.t("useSearchFilters"), isOn: Binding(
                            get: { useSearchFilters },
                            set: { enabled in
                                useSearchFilters = enabled
                                restartVisibleSearch()
                            }
                        ))
                        Toggle(l10n.t("onlySearchExpungedGalleries"), isOn: Binding(
                            get: { filter.onlySearchExpunged },
                            set: { expunged in
                                filter.onlySearchExpunged = expunged
                                restartVisibleSearch()
                            }
                        ))
                    } label: {
                        Label(l10n.t("filter"), systemImage: useSearchFilters && filter.hasActiveFilters
                              ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }

                    if isShowingResults {
                        Picker(selection: Binding(
                            get: { listMode },
                            set: { mode in
                                Task {
                                    do {
                                        try await client.updateDetailedSettingsSection(
                                            "style", values: ["pageListMode": .object([GallerySource.search.styleRoute: .string(mode.rawValue)])]
                                        )
                                    } catch { client.showLocalToast(error.localizedDescription) }
                                }
                            }
                        )) {
                            ForEach(NativeGalleryListMode.allCases) { mode in
                                Text(l10n.t(mode.titleKey)).tag(mode)
                            }
                        } label: {
                            Label(l10n.t("pageListStyle"), systemImage: listMode.isList ? "list.bullet" : "square.grid.2x2")
                        }
                        .pickerStyle(.menu)
                    }

                    if !combinedSearchKeyword.isEmpty || filter.hasActiveFilters {
                        Button {
                            quickSearchName = combinedSearchKeyword
                            isSaveQuickSearchAlertPresented = true
                        } label: {
                            Label(l10n.t("saveQuickSearch"), systemImage: "star")
                        }
                    }

                    Button {
                        navModel.addSearchTab(activate: true)
                    } label: {
                        Label(l10n.t("newSearchTab"), systemImage: "plus.square.on.square")
                    }

                    #if os(iOS)
                    Menu {
                        Button {
                            isPhotosPickerPresented = true
                        } label: {
                            Label(l10n.t("pickFromPhotos"), systemImage: "photo.on.rectangle")
                        }
                        Button {
                            isFileImporterPresented = true
                        } label: {
                            Label(l10n.t("pickFromFiles"), systemImage: "doc")
                        }
                    } label: {
                        Label(l10n.t("fileSearch"), systemImage: "photo.badge.magnifyingglass")
                    }
                    #else
                    Button {
                        isFileImporterPresented = true
                    } label: {
                        Label(l10n.t("fileSearch"), systemImage: "photo.badge.magnifyingglass")
                    }
                    #endif

                    Button {
                        navModel.isQuickSearchPresented = true
                    } label: {
                        Label(l10n.t("quickSearch"), systemImage: "sparkle.magnifyingglass")
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $isFileImporterPresented.gated(by: client.isLocked),
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await performFileSearch(fileURL: url) }
            case .failure(let error):
                client.showLocalToast("\(client.t("fileSearchFailed")): \(error.localizedDescription)")
            }
        }
        #if os(iOS)
        .photosPicker(
            isPresented: $isPhotosPickerPresented.gated(by: client.isLocked),
            selection: $selectedPhotoItem,
            matching: .images
        )
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            selectedPhotoItem = nil
            Task { await performFileSearch(photoItem: item) }
        }
        #endif
        .sheet(isPresented: $isFilterSheetPresented.gated(by: client.isLocked)) {
            SearchFilterSheet(client: client, filter: $session.filter) {
                isFilterSheetPresented = false
                session.setSelectedTags(filter.tags)
                if isShowingResults {
                    restartVisibleSearch()
                } else {
                    Task { await executeSearch() }
                }
            }
        }
        .alert(l10n.t("saveQuickSearch"), isPresented: $isSaveQuickSearchAlertPresented.gated(by: client.isLocked)) {
            TextField(l10n.t("quickSearchName"), text: $quickSearchName)
            Button(l10n.t("save")) {
                Task { await performSaveQuickSearch() }
            }
            .disabled(quickSearchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(l10n.t("cancel"), role: .cancel) {}
        } message: {
            if quickSearchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(l10n.t("quickSearchName"))
            }
        }
        .task {
            await loadSearchHistory()
            await consumePendingNavigationIfNeeded()
        }
        .onChange(of: navModel.pendingSearchKeyword) { _, pending in
            guard !pending.isEmpty || navModel.pendingQuickSearchConfig != nil else { return }
            Task { await consumePendingNavigationIfNeeded() }
        }
        .onChange(of: navModel.pendingQuickSearchConfig) { _, cfg in
            guard cfg != nil else { return }
            Task { await consumePendingNavigationIfNeeded() }
        }
    }

    // MARK: - Discovery & Editing View

    private var discoveryLanding: some View {
        let l10n = client.l10n
        let directMatch = SearchURLDetector.detectDirectGallery(in: queryText)
        let isImageURL = SearchURLDetector.isImagePageURL(queryText)

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .jhGlassCard(cornerRadius: 14)
                }

                // Direct EH/EX Gallery or Image Page URL banner
                if let directMatch {
                    Button {
                        navModel.openGallery(
                            GalleryDTO(
                                gid: directMatch.gid,
                                token: directMatch.token,
                                galleryUrl: directMatch.url,
                                title: "\(l10n.t("gallery")) #\(directMatch.gid)",
                                category: "Misc",
                                coverUrl: ""
                            )
                        )
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "link.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l10n.t("openDetectedGallery"))
                                    .font(.subheadline.weight(.semibold))
                                Text(l10n.t("detectedGalleryUrlHint"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .jhGlassCard(cornerRadius: 16, interactive: true)
                    }
                    .buttonStyle(.plain)
                } else if isImageURL {
                    Button {
                        client.pendingDeepLinkURL = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "link.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l10n.t("openDetectedGallery"))
                                    .font(.subheadline.weight(.semibold))
                                Text(l10n.t("detectedGalleryUrlHint"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .jhGlassCard(cornerRadius: 16, interactive: true)
                    }
                    .buttonStyle(.plain)
                }

                // Selected Multi-Tag Bar
                if !selectedTags.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("\(l10n.t("selectedTags")) (\(selectedTags.count))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(l10n.t("clear")) {
                                session.setSelectedTags([])
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 4)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(selectedTags) { tag in
                                    Button {
                                        toggleSelectTag(tag)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text((tag.namespace.hasPrefix("-") ? "−" : "") + tag.displayText)
                                                .font(.caption.weight(.semibold))
                                            Image(systemName: "xmark")
                                                .font(.system(size: 9, weight: .bold))
                                        }
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color.accentColor, in: Capsule())
                                        .jhTouchTarget(outset: 8)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(l10n.t("removeTag")) \(tag.displayText)")
                                    .contextMenu {
                                        Button {
                                            session.setSelectedTags(SearchTagComposerHelper.toggleExcludeTag(tag, in: selectedTags))
                                        } label: {
                                            Label(l10n.t(tag.namespace.hasPrefix("-") ? "includeSearchTag" : "excludeSearchTag"),
                                                  systemImage: tag.namespace.hasPrefix("-") ? "plus.circle" : "minus.circle")
                                        }
                                    }
                                }
                            }
                        }

                        Button {
                            Task { await executeSearch() }
                        } label: {
                            Label(
                                "\(l10n.t("searchWithTags")) (\(selectedTags.count) \(l10n.t("tagsUnit")))",
                                systemImage: "magnifyingglass"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.accentColor, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Live tag autocomplete suggestions
                if !tagSuggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(l10n.t("tagSuggestions"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(tagSuggestions.enumerated()), id: \.element.id) { idx, item in
                                let savedCandidate = SavedSearchTag(
                                    namespace: item.namespace,
                                    key: item.key,
                                    translatedNamespace: item.translatedNamespace,
                                    tagName: item.tagName
                                )
                                let saved = isTagSaved(savedCandidate)

                                HStack(spacing: 10) {
                                    Button {
                                        if !selectedTags.contains(where: { $0.id == savedCandidate.id }) {
                                            session.setSelectedTags(selectedTags + [savedCandidate])
                                        }
                                        // Clear the partial token from queryText so user can keep picking tags
                                        queryText = SearchTagComposerHelper.removeLastToken(from: queryText)
                                        tagSuggestions = []
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(item.translatedNamespace ?? item.namespace)
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(.secondary)
                                                Text(item.tagName ?? item.key)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(.primary)
                                            }
                                            if let intro = item.intro, !intro.isEmpty {
                                                Text(intro)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        toggleSaveTag(savedCandidate)
                                    } label: {
                                        Image(systemName: saved ? "star.fill" : "star")
                                            .font(.subheadline)
                                            .foregroundStyle(saved ? .yellow : .secondary)
                                            .padding(6)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(saved ? l10n.t("removeSavedTag") : l10n.t("saveTag"))
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)

                                if idx + 1 < tagSuggestions.count {
                                    Divider().padding(.leading, 14)
                                }
                            }
                        }
                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }

                // Saved / Pinned Tags ("常用标签") with multi-select toggle
                if !savedTags.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(l10n.t("savedTags"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        let savedCols = [GridItem(.adaptive(minimum: 105), spacing: 8)]
                        LazyVGrid(columns: savedCols, alignment: .leading, spacing: 8) {
                            ForEach(savedTags) { tag in
                                let active = selectedTags.contains(where: { $0.id == tag.id })
                                Button {
                                    toggleSelectTag(tag)
                                } label: {
                                    HStack(spacing: 5) {
                                        if active {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 10, weight: .bold))
                                        }
                                        Text(tag.displayText)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(active ? .white : .primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        active ? Color.accentColor : Color.clear,
                                        in: Capsule()
                                    )
                                    .jhGlassCapsule(interactive: true)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        toggleSaveTag(tag)
                                    } label: {
                                        Label(l10n.t("removeSavedTag"), systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }

                // Compact wrapping history chips with Clear & single-item delete
                if !searchHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(l10n.t("recentSearches"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(l10n.t("clear")) {
                                isConfirmingClearHistory = true
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .confirmationDialog(
                                l10n.t("recentSearches"),
                                isPresented: $isConfirmingClearHistory.gated(by: client.isLocked),
                                titleVisibility: .visible
                            ) {
                                Button(l10n.t("clear"), role: .destructive) {
                                    Task { await clearAllHistory() }
                                }
                                Button(l10n.t("cancel"), role: .cancel) {}
                            } message: {
                                Text(l10n.t("clearSearchHistoryConfirm"))
                            }
                        }
                        .padding(.horizontal, 4)

                        let chipColumns = [GridItem(.adaptive(minimum: 110), spacing: 8)]
                        LazyVGrid(columns: chipColumns, alignment: .leading, spacing: 8) {
                            ForEach(searchHistory) { item in
                                Button {
                                    queryText = item.rawKeyword
                                    Task { await executeSearch() }
                                } label: {
                                    Text(item.translatedKeyword ?? item.rawKeyword)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .jhGlassCapsule(interactive: true)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        Task { await deleteHistoryItem(item.rawKeyword) }
                                    } label: {
                                        Label(l10n.t("delete"), systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                } else if tagSuggestions.isEmpty && savedTags.isEmpty && selectedTags.isEmpty && directMatch == nil && !isImageURL {
                    ContentUnavailableView(
                        l10n.t("searchGalleries"),
                        systemImage: "magnifyingglass",
                        description: Text(l10n.t("searchHint"))
                    )
                    .padding(.top, 48)
                }
            }
            .padding(16)
        }
    }

    // MARK: - Results Grid

    private var resultsGrid: some View {
        let l10n = client.l10n
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let fileLabel = session.fileSearchLabel, session.fileSearchRedirectURL != nil {
                    HStack(spacing: 8) {
                        Image(systemName: "photo.badge.magnifyingglass")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tint)
                        Text("\(l10n.t("fileSearchActive")): \(fileLabel)")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Button {
                            session.fileSearchRedirectURL = nil
                            session.fileSearchLabel = nil
                            results = []
                            totalCount = nil
                            nextGid = nil
                            hasMore = false
                            isShowingResults = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(l10n.t("clear"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .jhGlassCard(cornerRadius: 12)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }

                if let errorMessage, !results.isEmpty {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                }

                if let totalCount {
                    Text("\(l10n.t("totalResults")): \(totalCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                }

                NativeGalleryCollection(
                    galleries: results.map(navModel.displayGallery),
                    mode: listMode,
                    onOpen: { navModel.openGallery($0) },
                    onAppear: { gallery in
                        triggerLoadMoreIfNeeded(current: gallery)
                    }
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

                if isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .padding(.vertical, 16)
                } else if let loadMoreError {
                    VStack(spacing: 8) {
                        Text(loadMoreError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button(l10n.t("retry")) {
                            self.loadMoreError = nil
                            Task { await loadMoreResults() }
                        }
                        .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else if hasMore && !isSearching {
                    Color.clear
                        .frame(height: 1)
                        .onAppear {
                            Task { await loadMoreResults() }
                        }
                }
            }
        }
        .refreshable {
            await Task { @MainActor in
                await executeSearch()
            }.value
        }
    }

    // MARK: - Actions & Networking

    private func loadSearchHistory() async {
        if let history = try? await client.getSearchHistory() {
            searchHistory = history
        }
    }

    private func clearAllHistory() async {
        if (try? await client.clearSearchHistory().ok) == true {
            searchHistory = []
        }
    }

    private func deleteHistoryItem(_ rawKeyword: String) async {
        if (try? await client.deleteSearchHistoryItem(rawKeyword: rawKeyword).ok) == true {
            searchHistory.removeAll { $0.rawKeyword == rawKeyword }
        }
    }

    private func performSaveQuickSearch() async {
        let trimmedName = quickSearchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            client.showLocalToast(client.t("quickSearchName"))
            return
        }
        let rawKeyword = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let res = try await client.saveQuickSearch(
                name: trimmedName,
                searchConfig: filter.toSearchConfig(
                    keyword: rawKeyword,
                    tags: selectedTags,
                    includeHiddenFilters: useSearchFilters
                )
            )
            if res.ok {
                client.showLocalToast(client.t("save"))
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func scheduleSuggestions(for text: String) {
        session.suggestionTask?.cancel()
        let generation = session.suggestionGeneration.begin()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let lastToken = SearchTagComposerHelper.suggestionQuery(from: trimmed),
              SearchURLDetector.detectDirectGallery(in: trimmed) == nil,
              !SearchURLDetector.isImagePageURL(trimmed) else {
            tagSuggestions = []
            return
        }
        session.suggestionTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, session.suggestionGeneration.accepts(generation) else { return }
            do {
                let suggestions = try await client.getTagSuggestions(query: lastToken, limit: 15)
                guard !Task.isCancelled, session.suggestionGeneration.accepts(generation) else { return }
                tagSuggestions = suggestions
            } catch {
                guard !Task.isCancelled, session.suggestionGeneration.accepts(generation) else { return }
            }
        }
    }



    private func consumePendingNavigationIfNeeded() async {
        let pendingKeyword = navModel.pendingSearchKeyword
        let pendingConfig = navModel.pendingQuickSearchConfig
        guard !pendingKeyword.isEmpty || pendingConfig != nil else { return }

        navModel.pendingSearchKeyword = ""
        navModel.pendingQuickSearchConfig = nil

        if let pendingConfig {
            filter.apply(searchConfig: pendingConfig)
            session.setSelectedTags(filter.tags)
        } else {
            filter.reset()
            session.setSelectedTags([])
        }
        if queryText != pendingKeyword {
            suppressQueryChangeReset = true
            queryText = pendingKeyword
        }
        await executeSearch()
    }

    private func activeSearchConfig(keyword: String) -> [String: JSONValue] {
        filter.toSearchConfig(keyword: keyword, tags: selectedTags, includeHiddenFilters: useSearchFilters)
    }

    private func restartVisibleSearch() {
        guard isShowingResults else { return }
        // Invalidate immediately, before the new task can yield to old work.
        let generation = searchGeneration.begin()
        _ = loadMoreGeneration.begin()
        isSearching = true
        isLoadingMore = false
        loadMoreError = nil
        Task {
            guard searchGeneration.accepts(generation), !Task.isCancelled else { return }
            await executeSearch()
        }
    }

    private func executeSearch(useCacheIfAvailable: Bool = false) async {
        let generation = searchGeneration.begin()
        _ = loadMoreGeneration.begin()
        let rawKeyword = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = activeSearchConfig(keyword: rawKeyword)
        let previousQuery = activeResultsQuery
        let hadResults = !results.isEmpty
        let keepsPreviousResults = SearchResultsRetention.keepsPreviousResults(
            hadResults: hadResults,
            previousQuery: previousQuery,
            nextQuery: query
        )
        let statusRevision = navModel.galleryStatusRevision
        isShowingResults = true
        isSearching = true
        isLoadingMore = false
        errorMessage = nil
        loadMoreError = nil
        defer { if searchGeneration.accepts(generation) { isSearching = false } }

        do {
            let response = try await client.fetchGalleryList(
                source: .search,
                searchConfig: query,
                useCacheIfAvailable: useCacheIfAvailable,
                redirectUrl: session.fileSearchRedirectURL
            )
            guard searchGeneration.accepts(generation), !Task.isCancelled else { return }
            _ = loadMoreGeneration.begin()
            activeResultsQuery = query
            results = response.galleries.uniqueGalleries()
            totalCount = response.totalCount
            nextGid = response.nextGid
            hasMore = response.hasMore
            if !useCacheIfAvailable {
                navModel.clearGalleryStatusOverlays(
                    for: response.galleries.map(\.gid),
                    notNewerThan: statusRevision
                )
            }
            await loadSearchHistory()
        } catch {
            guard searchGeneration.accepts(generation), !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
            if keepsPreviousResults {
                isShowingResults = true
                client.showLocalToast("\(client.t("unableToLoad")): \(error.localizedDescription)")
            } else {
                isShowingResults = false
                hasMore = false
            }
        }
    }

    private func triggerLoadMoreIfNeeded(current: GalleryDTO) {
        guard isShowingResults, hasMore, !isSearching, !isLoadingMore, loadMoreError == nil,
              results.suffix(6).contains(where: { $0.id == current.id }) else {
            return
        }
        Task { await loadMoreResults() }
    }

    private func loadMoreResults() async {
        guard isShowingResults, !isSearching, !isLoadingMore, hasMore, loadMoreError == nil,
              let cursor = nextGid else { return }
        let generation = searchGeneration.current
        let pageGeneration = loadMoreGeneration.current
        isLoadingMore = true
        defer {
            if searchGeneration.accepts(generation), loadMoreGeneration.accepts(pageGeneration) {
                isLoadingMore = false
            }
        }

        do {
            let response = try await client.fetchGalleryList(
                source: .search,
                nextGid: cursor,
                searchConfig: activeResultsQuery,
                redirectUrl: session.fileSearchRedirectURL
            )
            guard searchGeneration.accepts(generation), loadMoreGeneration.accepts(pageGeneration),
                  !Task.isCancelled else { return }
            let newItems = response.galleries.uniqueGalleries(excluding: Set(results.map(\.id)))
            results.append(contentsOf: newItems)
            nextGid = response.nextGid
            hasMore = response.hasMore && !newItems.isEmpty
        } catch {
            guard searchGeneration.accepts(generation), loadMoreGeneration.accepts(pageGeneration),
                  !Task.isCancelled else { return }
            loadMoreError = error.localizedDescription
        }
    }

    // MARK: - File Search (Reverse Image Search)

    private func performFileSearch(fileURL: URL) async {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }

        let fileName = fileURL.lastPathComponent.isEmpty ? "search_image.jpg" : fileURL.lastPathComponent
        let ext = fileURL.pathExtension.isEmpty ? "jpg" : fileURL.pathExtension
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("jhentai_filesearch_\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            try FileManager.default.copyItem(at: fileURL, to: tempURL)
            await runFileSearchUpload(imagePath: tempURL.path, fileName: fileName)
        } catch {
            client.showLocalToast("\(client.t("fileSearchFailed")): \(error.localizedDescription)")
        }
    }

    #if os(iOS)
    private func performFileSearch(photoItem: PhotosPickerItem) async {
        do {
            guard let data = try await photoItem.loadTransferable(type: Data.self), !data.isEmpty else {
                client.showLocalToast(client.t("fileSearchFailed"))
                return
            }
            let ext = photoItem.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let fileName = "photo_search.\(ext)"
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("jhentai_filesearch_\(UUID().uuidString).\(ext)")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            try data.write(to: tempURL, options: .atomic)
            await runFileSearchUpload(imagePath: tempURL.path, fileName: fileName)
        } catch {
            client.showLocalToast("\(client.t("fileSearchFailed")): \(error.localizedDescription)")
        }
    }
    #endif

    private func runFileSearchUpload(imagePath: String, fileName: String) async {
        guard !isUploadingFileSearch else { return }
        let generation = searchGeneration.begin()
        _ = loadMoreGeneration.begin()
        isUploadingFileSearch = true
        isShowingResults = true
        isSearching = true
        errorMessage = nil
        loadMoreError = nil
        results = []
        totalCount = nil
        nextGid = nil
        hasMore = false
        defer {
            isUploadingFileSearch = false
        }

        do {
            let response = try await client.fileSearch(imagePath: imagePath, imageName: fileName)
            guard searchGeneration.accepts(generation), !Task.isCancelled else { return }
            session.fileSearchRedirectURL = response.redirectUrl
            session.fileSearchLabel = fileName
            if !queryText.isEmpty {
                suppressQueryChangeReset = true
                queryText = ""
            }
            await executeSearch()
        } catch {
            guard searchGeneration.accepts(generation), !Task.isCancelled else { return }
            isSearching = false
            isShowingResults = false
            session.fileSearchRedirectURL = nil
            session.fileSearchLabel = nil
            errorMessage = "\(client.t("fileSearchFailed")): \(error.localizedDescription)"
            client.showLocalToast(errorMessage ?? client.t("fileSearchFailed"))
        }
    }
}

struct SearchRequestGeneration {
    private(set) var current = 0

    mutating func begin() -> Int {
        current += 1
        return current
    }

    func accepts(_ generation: Int) -> Bool { current == generation }
}

/// Decides whether a failed search may keep the results that are already on screen.
/// Only a refresh of the same query is allowed to keep them; a failed search for a
/// different query must not masquerade the previous query's results as the new ones.
public enum SearchResultsRetention {
    public static func keepsPreviousResults(
        hadResults: Bool,
        previousQuery: [String: JSONValue],
        nextQuery: [String: JSONValue]
    ) -> Bool {
        hadResults && previousQuery == nextQuery
    }
}

/// Native Filter Sheet for `SearchView` (`SearchConfig` scope, 10 categories, rating, page count).
@available(iOS 26.0, macOS 26.0, *)
public struct SearchFilterSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var filter: SearchFilterState
    public let lockSearchScope: Bool
    public let onApply: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: SearchFilterState

    public init(
        client: JHenTaiBridgeClient,
        filter: Binding<SearchFilterState>,
        lockSearchScope: Bool = false,
        onApply: @escaping () -> Void
    ) {
        self.client = client
        self._filter = filter
        self.lockSearchScope = lockSearchScope
        self.onApply = onApply
        self._draft = State(initialValue: filter.wrappedValue)
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            JHSettingsForm {
                if !lockSearchScope {
                    Section(l10n.t("searchScope")) {
                        Picker(l10n.t("searchScope"), selection: $draft.searchType) {
                            ForEach(SearchFilterState.searchScopeOptions) { option in
                                Text(l10n.t(option.titleKey)).tag(option.value)
                            }
                        }
                    }
                }

                Section(l10n.t("categories")) {
                    let cols = [GridItem(.adaptive(minimum: 100), spacing: 8)]
                    LazyVGrid(columns: cols, spacing: 8) {
                        ForEach(SearchFilterState.allCategories, id: \.key) { cat in
                            let selected = draft.includedCategories.contains(cat.key)
                            Button {
                                if selected {
                                    draft.includedCategories.remove(cat.key)
                                } else {
                                    draft.includedCategories.insert(cat.key)
                                }
                            } label: {
                                Text(cat.label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(selected ? .white : .secondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .background(
                                        selected ? EHCategoryStyle.color(for: cat.label) : Color.secondary.opacity(0.12),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section(l10n.t("minimumRating")) {
                    Picker(l10n.t("minimumRating"), selection: $draft.minimumRating) {
                        Text(l10n.t("noLimit")).tag(1)
                        Text("2★").tag(2)
                        Text("3★").tag(3)
                        Text("4★").tag(4)
                        Text("5★").tag(5)
                    }
                    .pickerStyle(.segmented)
                }

                Section(l10n.t("pageCountRange")) {
                    HStack {
                        TextField(l10n.t("minPages"), text: $draft.pageAtLeast)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        Text("—")
                            .foregroundStyle(.secondary)
                        TextField(l10n.t("maxPages"), text: $draft.pageAtMost)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                    }
                }

                Section(l10n.t("language")) {
                    TextField(l10n.t("language"), text: $draft.language)
                    Toggle(l10n.t("onlySearchExpungedGalleries"), isOn: $draft.onlySearchExpunged)
                }

                if draft.searchType == "favorite" {
                    Section(l10n.t("favorite")) {
                        Picker(l10n.t("favorite"), selection: Binding(
                            get: { draft.searchFavoriteCategoryIndex ?? -1 },
                            set: { draft.searchFavoriteCategoryIndex = $0 >= 0 ? $0 : nil }
                        )) {
                            Text(l10n.t("allFavorites")).tag(-1)
                            ForEach(0..<10, id: \.self) { index in
                                Text("\(l10n.t("favoriteSlot")) \(index)").tag(index)
                            }
                        }
                    }
                }

                Section {
                    Button(l10n.t("resetFilters"), role: .destructive) {
                        let preservedScope = draft.searchType
                        draft.reset()
                        if lockSearchScope {
                            draft.searchType = preservedScope
                        }
                    }
                }
            }
            .navigationTitle(l10n.t("searchFilters"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("applyFilters")) {
                        filter = draft
                        onApply()
                    }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// Pure helpers for composing multi-tag queries shared by `SearchTabContentView` and `QuickSearchSheet`.
public enum SearchTagComposerHelper {
    /// Extracts the last whitespace-delimited token for live tag autocomplete.
    public static func suggestionQuery(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.split(whereSeparator: { $0.isWhitespace }).last.map(String.init)
    }

    /// Removes the last whitespace-delimited token after picking a tag candidate.
    public static func removeLastToken(from text: String) -> String {
        var parts = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !parts.isEmpty else { return "" }
        parts.removeLast()
        return parts.joined(separator: " ")
    }

    /// Adds `tag` if absent or removes it if already selected (matched by `id`).
    public static func toggleTag(_ tag: SavedSearchTag, in tags: [SavedSearchTag]) -> [SavedSearchTag] {
        if tags.contains(where: { $0.id == tag.id }) {
            return tags.filter { $0.id != tag.id }
        }
        return tags + [tag]
    }

    /// Toggles the leading `-` exclude prefix on a selected tag's namespace.
    public static func toggleExcludeTag(_ tag: SavedSearchTag, in tags: [SavedSearchTag]) -> [SavedSearchTag] {
        guard let index = tags.firstIndex(where: { $0.id == tag.id }) else {
            return tags
        }
        let nextNamespace = tag.namespace.hasPrefix("-")
            ? String(tag.namespace.dropFirst())
            : "-" + tag.namespace
        let edited = SavedSearchTag(
            namespace: nextNamespace,
            key: tag.key,
            translatedNamespace: tag.translatedNamespace,
            tagName: tag.tagName
        )
        var next = tags
        if next.contains(where: { $0.id == edited.id }) {
            next.remove(at: index)
        } else {
            next[index] = edited
        }
        return next
    }

    /// Resolves the quick search title: uses the custom input when provided,
    /// otherwise derives a readable name from selected tags and keyword.
    public static func resolvedName(
        inputName: String,
        keyword: String,
        tags: [SavedSearchTag]
    ) -> String {
        let trimmedName = inputName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            return trimmedName
        }
        var parts = tags.map { ($0.namespace.hasPrefix("-") ? "−" : "") + $0.displayText }
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKeyword.isEmpty {
            parts.append(trimmedKeyword)
        }
        return parts.joined(separator: " ")
    }

    /// Encodes the quick search keyword and selected tags into a Dart `SearchConfig` map.
    public static func buildSearchConfig(
        keyword: String,
        tags: [SavedSearchTag]
    ) -> [String: JSONValue] {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        return SearchFilterState().toSearchConfig(keyword: trimmedKeyword, tags: tags)
    }
}

/// Sheet displaying saved Quick Searches from Dart (`gallery.getQuickSearches`).
@available(iOS 26.0, macOS 26.0, *)
public struct QuickSearchSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let onSelectItem: (QuickSearchItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var items: [QuickSearchItem] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var isCreating = false
    @State private var newName = ""
    @State private var newKeyword = ""
    @State private var selectedTags: [SavedSearchTag] = []
    @State private var tagSuggestions: [TagSuggestionItem] = []
    @State private var suggestionTask: Task<Void, Never>?
    @State private var suggestionGeneration = SearchRequestGeneration()
    @State private var isSaving = false

    public init(
        client: JHenTaiBridgeClient,
        onSelectItem: @escaping (QuickSearchItem) -> Void
    ) {
        self.client = client
        self.onSelectItem = onSelectItem
    }

    public var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(client.t("quickSearch"))
                    .font(.headline)
                Spacer()
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        isCreating.toggle()
                        if !isCreating {
                            clearComposerState()
                        }
                    }
                } label: {
                    Label(client.t("addQuickSearch"), systemImage: isCreating ? "xmark" : "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(client.t("close")) {
                    dismiss()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if isCreating {
                createPanel
                Divider()
            }

            sheetBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 460, idealWidth: 520, minHeight: 380, idealHeight: 500)
        .task { await reload() }
        .onDisappear { suggestionTask?.cancel() }
        #else
        NavigationStack {
            VStack(spacing: 0) {
                if isCreating {
                    createPanel
                    Divider()
                }
                sheetBody
            }
            .navigationTitle(client.t("quickSearch"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(client.t("close")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            isCreating.toggle()
                            if !isCreating {
                                clearComposerState()
                            }
                        }
                    } label: {
                        Image(systemName: isCreating ? "xmark" : "plus")
                    }
                    .accessibilityLabel(client.t("addQuickSearch"))
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
        .task { await reload() }
        .onDisappear { suggestionTask?.cancel() }
        #endif
    }

    private var canSaveNewQuickSearch: Bool {
        let hasKeyword = !newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !isSaving && (hasKeyword || !selectedTags.isEmpty)
    }

    private var createPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(client.t("quickSearchName"), text: $newName)
                .textFieldStyle(.roundedBorder)
            TextField(client.t("quickSearchKeyword"), text: $newKeyword)
                .textFieldStyle(.roundedBorder)
                .onChange(of: newKeyword) { _, value in
                    scheduleTagSuggestions(for: value)
                }

            if !selectedTags.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(client.t("selectedTags")) (\(selectedTags.count))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(client.t("clear")) {
                            withAnimation(.snappy(duration: 0.15)) {
                                selectedTags = []
                            }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(selectedTags) { tag in
                                Button {
                                    withAnimation(.snappy(duration: 0.15)) {
                                        selectedTags = SearchTagComposerHelper.toggleTag(tag, in: selectedTags)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text((tag.namespace.hasPrefix("-") ? "−" : "") + tag.displayText)
                                            .font(.caption.weight(.semibold))
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .bold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.accentColor, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(client.t("removeTag")) \(tag.displayText)")
                                .contextMenu {
                                    Button {
                                        withAnimation(.snappy(duration: 0.15)) {
                                            selectedTags = SearchTagComposerHelper.toggleExcludeTag(tag, in: selectedTags)
                                        }
                                    } label: {
                                        Label(
                                            client.t(tag.namespace.hasPrefix("-") ? "includeSearchTag" : "excludeSearchTag"),
                                            systemImage: tag.namespace.hasPrefix("-") ? "plus.circle" : "minus.circle"
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if !tagSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(client.t("tagSuggestions"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(tagSuggestions.enumerated()), id: \.element.id) { idx, item in
                                let candidate = SavedSearchTag(
                                    namespace: item.namespace,
                                    key: item.key,
                                    translatedNamespace: item.translatedNamespace,
                                    tagName: item.tagName
                                )
                                let isSelected = selectedTags.contains(where: { $0.id == candidate.id })

                                Button {
                                    selectCandidate(candidate)
                                } label: {
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(item.translatedNamespace ?? item.namespace)
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(.secondary)
                                                Text(item.tagName ?? item.key)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(.primary)
                                            }
                                            if let intro = item.intro, !intro.isEmpty {
                                                Text(intro)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                                            .font(.subheadline)
                                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if idx + 1 < tagSuggestions.count {
                                    Divider().padding(.leading, 10)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 165)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            HStack {
                Spacer()
                Button(client.t("cancel")) {
                    clearComposerState()
                    isCreating = false
                }
                .controlSize(.small)
                Button(client.t("save")) {
                    Task { await saveNewQuickSearch() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canSaveNewQuickSearch)
            }
        }
        .padding(14)
        .background(Color.secondary.opacity(0.06))
    }

    @ViewBuilder
    private var sheetBody: some View {
        if isLoading {
            ProgressView(client.t("loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let loadError {
            ContentUnavailableView {
                Label(client.t("unableToLoad"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(loadError)
            } actions: {
                Button(client.t("retry")) {
                    Task { await reload() }
                }
                .buttonStyle(.borderedProminent)
            }
        } else if items.isEmpty {
            ContentUnavailableView {
                Label(client.t("noQuickSearches"), systemImage: "sparkle.magnifyingglass")
            } description: {
                Text(client.t("searchHint"))
            } actions: {
                if !isCreating {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            isCreating = true
                        }
                    } label: {
                        Label(client.t("addQuickSearch"), systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        } else {
            List {
                ForEach(items) { item in
                    let savedTags = SavedSearchTag.decodeJSON(item.searchConfig["tags"])
                    let keyword = item.searchConfig["keyword"]?.stringValue?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    HStack(spacing: 10) {
                        Button {
                            onSelectItem(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                if !keyword.isEmpty {
                                    Text(keyword)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if !savedTags.isEmpty {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 4) {
                                            ForEach(savedTags) { tag in
                                                Text((tag.namespace.hasPrefix("-") ? "−" : "") + tag.displayText)
                                                    .font(.caption2.weight(.medium))
                                                    .foregroundStyle(.secondary)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                                            }
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        #if os(macOS)
                        Button(role: .destructive) {
                            Task { await deleteItems([item]) }
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(client.t("delete"))
                        #endif
                    }
                }
                .onDelete { offsets in
                    let targets = offsets.map { items[$0] }
                    Task { await deleteItems(targets) }
                }
            }
        }
    }

    private func scheduleTagSuggestions(for text: String) {
        suggestionTask?.cancel()
        let generation = suggestionGeneration.begin()
        guard let query = SearchTagComposerHelper.suggestionQuery(from: text) else {
            tagSuggestions = []
            return
        }
        suggestionTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, suggestionGeneration.accepts(generation) else { return }
            do {
                let suggestions = try await client.getTagSuggestions(query: query, limit: 15)
                guard !Task.isCancelled, suggestionGeneration.accepts(generation) else { return }
                tagSuggestions = suggestions
            } catch {
                guard !Task.isCancelled, suggestionGeneration.accepts(generation) else { return }
            }
        }
    }

    private func selectCandidate(_ candidate: SavedSearchTag) {
        withAnimation(.snappy(duration: 0.15)) {
            if !selectedTags.contains(where: { $0.id == candidate.id }) {
                selectedTags.append(candidate)
            }
            newKeyword = SearchTagComposerHelper.removeLastToken(from: newKeyword)
            tagSuggestions = []
        }
    }

    private func clearComposerState() {
        suggestionTask?.cancel()
        newName = ""
        newKeyword = ""
        selectedTags = []
        tagSuggestions = []
    }

    private func saveNewQuickSearch() async {
        let finalName = SearchTagComposerHelper.resolvedName(
            inputName: newName,
            keyword: newKeyword,
            tags: selectedTags
        )
        let config = SearchTagComposerHelper.buildSearchConfig(
            keyword: newKeyword,
            tags: selectedTags
        )
        guard !finalName.isEmpty,
              !newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !selectedTags.isEmpty else {
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            _ = try await client.saveQuickSearch(
                name: finalName,
                searchConfig: config
            )
            clearComposerState()
            isCreating = false
            await reload()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func deleteItems(_ targets: [QuickSearchItem]) async {
        let snapshot = items
        let targetIds = Set(targets.map(\.id))
        items.removeAll { targetIds.contains($0.id) }
        var failed = false
        for target in targets {
            do {
                _ = try await client.deleteQuickSearch(name: target.name)
            } catch {
                failed = true
                client.showLocalToast("\(client.t("deleteQuickSearchFailed")): \(error.localizedDescription)")
            }
        }
        if failed {
            if let fresh = try? await client.getQuickSearches() {
                items = fresh
            } else {
                items = snapshot
            }
        }
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            items = try await client.getQuickSearches()
            loadError = nil
        } catch {
            items = []
            loadError = error.localizedDescription
        }
    }
}
