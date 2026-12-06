import SwiftUI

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
}

/// Native Search filter state mapped to Dart `SearchConfig` keys.
public struct SearchFilterState: Sendable, Equatable {
    public static let allCategories: [(key: String, label: String)] = [
        ("includeDoujinshi", "Doujinshi"),
        ("includeManga", "Manga"),
        ("includeArtistCG", "Artist CG"),
        ("includeGameCG", "Game CG"),
        ("includeWestern", "Western"),
        ("includeNonH", "Non-H"),
        ("includeImageSet", "Image Set"),
        ("includeCosplay", "Cosplay"),
        ("includeAsianPorn", "Asian Porn"),
        ("includeMisc", "Misc"),
    ]

    public var searchType: String = "gallery" // gallery | favorite | watched
    public var includedCategories: Set<String> = Set(allCategories.map(\.key))
    public var minimumRating: Int = 1 // 1 = Any, 2..5 = stars
    public var pageAtLeast: String = ""
    public var pageAtMost: String = ""
    public var onlySearchExpunged = false

    public init() {}

    public var hasActiveFilters: Bool {
        searchType != "gallery"
            || includedCategories.count != Self.allCategories.count
            || onlySearchExpunged
            || minimumRating > 1
            || !pageAtLeast.trimmingCharacters(in: .whitespaces).isEmpty
            || !pageAtMost.trimmingCharacters(in: .whitespaces).isEmpty
    }

    public mutating func reset() {
        self = SearchFilterState()
    }

    public mutating func apply(searchConfig: [String: JSONValue]) {
        reset()
        onlySearchExpunged = searchConfig["searchExpungedGalleries"]?.boolValue
            ?? searchConfig["onlySearchExpungedGalleries"]?.boolValue ?? false
        if let st = searchConfig["searchType"]?.stringValue, !st.isEmpty {
            searchType = st
        }
        var hasExplicitCategoryKey = false
        var nextCategories = Set<String>()
        for cat in Self.allCategories {
            if let flag = searchConfig[cat.key]?.boolValue {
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
    }

    public func toSearchConfig(keyword: String) -> [String: JSONValue] {
        var config: [String: JSONValue] = [
            "keyword": .string(keyword),
            "searchType": .string(searchType),
            "minimumRating": .int(minimumRating),
            "onlySearchExpungedGalleries": .bool(onlySearchExpunged),
        ]
        for cat in Self.allCategories {
            config[cat.key] = .bool(includedCategories.contains(cat.key))
        }
        if let minP = Int(pageAtLeast.trimmingCharacters(in: .whitespaces)), minP > 0 {
            config["pageAtLeast"] = .int(minP)
        }
        if let maxP = Int(pageAtMost.trimmingCharacters(in: .whitespaces)), maxP > 0 {
            config["pageAtMost"] = .int(maxP)
        }
        return config
    }
}

/// Native Search view with strict 2-mode state (Discovery/Editing vs Results),
/// direct EH/EX URL detection, compact wrapping history chips with clear/delete,
/// tag autocomplete, native Filter sheet, and Save Quick Search.
@available(iOS 26.0, macOS 26.0, *)
public struct SearchView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel

    @Environment(\.duoLayoutMetrics) private var duo

    @State private var queryText: String = ""
    @State private var isShowingResults: Bool = false
    @State private var suppressQueryChangeReset: Bool = false
    private var listMode: NativeGalleryListMode {
        client.bootstrapState.galleryListMode(for: .search)
    }
    @State private var results: [GalleryDTO] = []
    @State private var totalCount: Int?
    @State private var nextGid: String?
    @State private var hasMore: Bool = false
    @State private var isSearching: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?
    @State private var searchGeneration = SearchRequestGeneration()
    @State private var activeResultsQuery: [String: JSONValue] = [:]

    @State private var filter = SearchFilterState()
    @State private var useSearchFilters = true
    @State private var isFilterSheetPresented: Bool = false
    @State private var isSaveQuickSearchAlertPresented: Bool = false
    @State private var quickSearchName: String = ""

    @State private var searchHistory: [SearchHistoryItem] = []
    @State private var tagSuggestions: [TagSuggestionItem] = []
    @State private var selectedTags: [SavedSearchTag] = []
    @AppStorage(SavedSearchTag.storageKey) private var savedTagsJSON: String = "[]"
    @State private var suggestionTask: Task<Void, Never>?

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
        if let idx = selectedTags.firstIndex(where: { $0.id == tag.id }) {
            selectedTags.remove(at: idx)
        } else {
            selectedTags.append(tag)
        }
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

    public init(client: JHenTaiBridgeClient, navModel: JHenTaiNavigationModel) {
        self.client = client
        self.navModel = navModel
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
        .searchable(text: $queryText, prompt: l10n.t("searchPrompt"))
        .onSubmit(of: .search) {
            Task { await executeSearch() }
        }
        .onChange(of: queryText) { _, newValue in
            if suppressQueryChangeReset {
                suppressQueryChangeReset = false
                return
            }
            // Strict 2-mode rule: manual editing reveals suggestions/history immediately.
            _ = searchGeneration.begin()
            isShowingResults = false
            isSearching = false
            isLoadingMore = false
            scheduleSuggestions(for: newValue)
        }
        .toolbar {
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
                    Menu {
                        ForEach(NativeGalleryListMode.allCases) { mode in
                            Button {
                                Task {
                                    do {
                                        try await client.updateDetailedSettingsSection(
                                            "style", values: ["pageListMode": .object([GallerySource.search.styleRoute: .string(mode.rawValue)])]
                                        )
                                    } catch { client.showLocalToast(error.localizedDescription) }
                                }
                            } label: {
                                if mode == listMode {
                                    Label(l10n.t(mode.titleKey), systemImage: "checkmark")
                                } else {
                                    Text(l10n.t(mode.titleKey))
                                }
                            }
                        }
                    } label: {
                        Label(l10n.t("pageListStyle"), systemImage: listMode.isList ? "list.bullet" : "square.grid.2x2")
                    }
                }

                if !combinedSearchKeyword.isEmpty || filter.hasActiveFilters {
                    Button {
                        quickSearchName = combinedSearchKeyword
                        isSaveQuickSearchAlertPresented = true
                    } label: {
                        Label(l10n.t("saveQuickSearch"), systemImage: "star.badge.plus")
                    }
                }

                Button {
                    navModel.isQuickSearchPresented = true
                } label: {
                    Label(l10n.t("quickSearch"), systemImage: "sparkle.magnifyingglass")
                }
            }
        }
        .sheet(isPresented: $isFilterSheetPresented) {
            SearchFilterSheet(client: client, filter: $filter) {
                isFilterSheetPresented = false
                if isShowingResults {
                    restartVisibleSearch()
                } else {
                    Task { await executeSearch() }
                }
            }
        }
        .alert(l10n.t("saveQuickSearch"), isPresented: $isSaveQuickSearchAlertPresented) {
            TextField(l10n.t("quickSearchName"), text: $quickSearchName)
            Button(l10n.t("save")) {
                Task { await performSaveQuickSearch() }
            }
            Button(l10n.t("cancel"), role: .cancel) {}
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
                                selectedTags.removeAll()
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
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button {
                                            if let index = selectedTags.firstIndex(where: { $0.id == tag.id }) {
                                                let namespace = tag.namespace.hasPrefix("-")
                                                    ? String(tag.namespace.dropFirst()) : "-" + tag.namespace
                                                let edited = SavedSearchTag(namespace: namespace, key: tag.key,
                                                                           translatedNamespace: tag.translatedNamespace,
                                                                           tagName: tag.tagName)
                                                if selectedTags.contains(where: { $0.id == edited.id }) {
                                                    selectedTags.remove(at: index)
                                                } else {
                                                    selectedTags[index] = edited
                                                }
                                            }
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
                                            selectedTags.append(savedCandidate)
                                        }
                                        // Clear the partial token from queryText so user can keep picking tags
                                        var parts = queryText.split(separator: " ").map(String.init)
                                        if !parts.isEmpty { parts.removeLast() }
                                        queryText = parts.joined(separator: " ")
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
                                Task { await clearAllHistory() }
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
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
                if let totalCount {
                    Text("\(l10n.t("totalResults")): \(totalCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                }

                NativeGalleryCollection(
                    galleries: results,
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
            await executeSearch()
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
        guard !trimmedName.isEmpty else { return }
        let trimmedQuery = combinedSearchKeyword
        do {
            let res = try await client.saveQuickSearch(
                name: trimmedName,
                searchConfig: filter.toSearchConfig(keyword: trimmedQuery)
            )
            if res.ok {
                client.showLocalToast(client.t("save"))
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func scheduleSuggestions(for text: String) {
        suggestionTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              SearchURLDetector.detectDirectGallery(in: trimmed) == nil,
              !SearchURLDetector.isImagePageURL(trimmed) else {
            tagSuggestions = []
            return
        }
        let lastToken = trimmed.split(separator: " ").last.map(String.init) ?? trimmed
        suggestionTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            if let suggestions = try? await client.getTagSuggestions(query: lastToken, limit: 15) {
                tagSuggestions = suggestions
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
        } else {
            filter.reset()
        }
        selectedTags.removeAll()
        if queryText != pendingKeyword {
            suppressQueryChangeReset = true
            queryText = pendingKeyword
        }
        await executeSearch()
    }

    private func activeSearchConfig(keyword: String) -> [String: JSONValue] {
        if useSearchFilters { return filter.toSearchConfig(keyword: keyword) }
        return [
            "keyword": .string(keyword),
            "searchType": .string(filter.searchType),
            "onlySearchExpungedGalleries": .bool(filter.onlySearchExpunged),
            "disableFilterForLanguage": .bool(true),
            "disableFilterForUploader": .bool(true),
            "disableFilterForTags": .bool(true),
        ]
    }

    private func restartVisibleSearch() {
        guard isShowingResults else { return }
        // Invalidate immediately, before the new task can yield to old work.
        let generation = searchGeneration.begin()
        isSearching = true
        Task {
            guard searchGeneration.accepts(generation), !Task.isCancelled else { return }
            await executeSearch()
        }
    }

    private func executeSearch(useCacheIfAvailable: Bool = false) async {
        let generation = searchGeneration.begin()
        let query = activeSearchConfig(keyword: combinedSearchKeyword)
        activeResultsQuery = query
        isShowingResults = true
        isSearching = true
        isLoadingMore = false
        errorMessage = nil
        nextGid = nil
        hasMore = false
        defer { if searchGeneration.accepts(generation) { isSearching = false } }

        do {
            let response = try await client.fetchGalleryList(
                source: .search,
                searchConfig: query,
                useCacheIfAvailable: useCacheIfAvailable
            )
            guard searchGeneration.accepts(generation), !Task.isCancelled else { return }
            results = response.galleries.uniqueGalleries()
            totalCount = response.totalCount
            nextGid = response.nextGid
            hasMore = response.hasMore
            await loadSearchHistory()
        } catch {
            guard searchGeneration.accepts(generation), !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
            isShowingResults = false
        }
    }

    private func triggerLoadMoreIfNeeded(current: GalleryDTO) {
        guard isShowingResults else { return }
        guard let idx = results.firstIndex(where: { $0.gid == current.gid }),
              NativePaginationTrigger.shouldAutoLoadMore(
                  visibleIndex: idx,
                  totalCount: results.count,
                  hasMore: hasMore,
                  isLoading: isSearching || isLoadingMore,
                  threshold: 6
              ) else {
            return
        }
        Task { await loadMoreResults() }
    }

    private func loadMoreResults() async {
        guard isShowingResults, !isSearching, !isLoadingMore, hasMore, let cursor = nextGid else { return }
        let generation = searchGeneration.current
        isLoadingMore = true
        defer { if searchGeneration.accepts(generation) { isLoadingMore = false } }

        do {
            let response = try await client.fetchGalleryList(
                source: .search,
                nextGid: cursor,
                searchConfig: activeResultsQuery
            )
            guard searchGeneration.accepts(generation), !Task.isCancelled else { return }
            let newItems = response.galleries.uniqueGalleries(excluding: Set(results.map(\.id)))
            results.append(contentsOf: newItems)
            nextGid = response.nextGid
            hasMore = response.hasMore && !newItems.isEmpty
        } catch {
            guard searchGeneration.accepts(generation), !Task.isCancelled else { return }
            client.showLocalToast(error.localizedDescription)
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

/// Native Filter Sheet for `SearchView` (`SearchConfig` scope, 10 categories, rating, page count).
@available(iOS 26.0, macOS 26.0, *)
public struct SearchFilterSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var filter: SearchFilterState
    public let onApply: () -> Void

    @Environment(\.dismiss) private var dismiss

    public init(
        client: JHenTaiBridgeClient,
        filter: Binding<SearchFilterState>,
        onApply: @escaping () -> Void
    ) {
        self.client = client
        self._filter = filter
        self.onApply = onApply
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            JHSettingsForm {
                Section(l10n.t("searchScope")) {
                    Picker(l10n.t("searchScope"), selection: $filter.searchType) {
                        Text(l10n.t("mainSite")).tag("gallery")
                        Text(l10n.t("favorite")).tag("favorite")
                        Text(l10n.t("watched")).tag("watched")
                    }
                    .pickerStyle(.segmented)
                }

                Section(l10n.t("categories")) {
                    let cols = [GridItem(.adaptive(minimum: 100), spacing: 8)]
                    LazyVGrid(columns: cols, spacing: 8) {
                        ForEach(SearchFilterState.allCategories, id: \.key) { cat in
                            let selected = filter.includedCategories.contains(cat.key)
                            Button {
                                if selected {
                                    filter.includedCategories.remove(cat.key)
                                } else {
                                    filter.includedCategories.insert(cat.key)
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
                    Picker(l10n.t("minimumRating"), selection: $filter.minimumRating) {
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
                        TextField(l10n.t("minPages"), text: $filter.pageAtLeast)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        Text("—")
                            .foregroundStyle(.secondary)
                        TextField(l10n.t("maxPages"), text: $filter.pageAtMost)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                    }
                }

                Section {
                    Button(l10n.t("resetFilters"), role: .destructive) {
                        filter.reset()
                    }
                }
            }
            .navigationTitle(l10n.t("searchFilters"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("applyFilters"), action: onApply)
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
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

    public init(
        client: JHenTaiBridgeClient,
        onSelectItem: @escaping (QuickSearchItem) -> Void
    ) {
        self.client = client
        self.onSelectItem = onSelectItem
    }

    public var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView(client.t("loading"))
                } else if items.isEmpty {
                    ContentUnavailableView(
                        client.t("noQuickSearches"),
                        systemImage: "sparkle.magnifyingglass",
                        description: Text(client.t("searchHint"))
                    )
                } else {
                    List {
                        ForEach(items) { item in
                            Button {
                                onSelectItem(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.name)
                                        .font(.headline)
                                    if let keyword = item.searchConfig["keyword"]?.stringValue, !keyword.isEmpty {
                                        Text(keyword)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in
                            let targets = offsets.map { items[$0] }
                            items.remove(atOffsets: offsets)
                            Task {
                                for target in targets {
                                    do {
                                        _ = try await client.deleteQuickSearch(name: target.name)
                                    } catch {
                                        client.showLocalToast("\(client.t("deleteQuickSearchFailed")): \(error.localizedDescription)")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(client.t("quickSearch"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(client.t("close")) {
                        dismiss()
                    }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
        .task {
            defer { isLoading = false }
            items = (try? await client.getQuickSearches()) ?? []
        }
    }
}
