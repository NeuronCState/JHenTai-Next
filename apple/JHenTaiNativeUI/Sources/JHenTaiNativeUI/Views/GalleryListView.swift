import SwiftUI

enum ListFilterFingerprint {
    static func make(_ config: [String: JSONValue]?) -> String {
        guard let config else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(config),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }
}

/// Adaptive Gallery list/grid view supporting Home, Popular, Ranklist, Watched, Favorite, and History.
@available(iOS 26.0, macOS 26.0, *)
public struct GalleryListView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let source: GallerySource
    @ObservedObject var navModel: JHenTaiNavigationModel

    @Environment(\.duoLayoutMetrics) private var duo

    @State private var galleries: [GalleryDTO] = []
    @State private var nextGid: String?
    @State private var pageIndex: Int = 0
    @State private var hasMore: Bool = false
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var loadMoreError: String?
    @State private var errorMessage: String?
    @State private var refreshGeneration = SearchRequestGeneration()
    @State private var pageGeneration = SearchRequestGeneration()
    @State private var selectedRanklist: RanklistType = .allTime
    @State private var selectedFavCat: Int? = nil
    @State private var isConfirmingClearHistory: Bool = false
    @State private var lastLoadedFilterKey: String? = nil
    @State private var lastLoadedFilterFingerprint: String? = nil
    @State private var listFilter = SearchFilterState()
    @State private var hasLoadedSavedFilter: Bool = false
    @State private var filterRevision: Int = 0
    @State private var isFilterSheetPresented: Bool = false
    /// Task id whose data is on screen; coming back to it must not reload the first page.
    @State private var loadedTaskID: String?
    @State private var scrollPosition = ScrollPosition()
    @State private var scrollTracker = GalleryListScrollTracker()

    private var supportsSavedFilter: Bool {
        source == .gallery || source == .watched || source == .favorite
    }

    private var activeListSearchConfig: [String: JSONValue]? {
        guard supportsSavedFilter else { return nil }
        var effective = listFilter
        effective.searchType = source.rawValue
        if source == .favorite {
            effective.searchFavoriteCategoryIndex = selectedFavCat
        }
        return effective.toSearchConfig(keyword: "", tags: effective.tags, includeHiddenFilters: true)
    }

    /// Stable encoding of the filter that would be sent with the next list request.
    private var currentFilterFingerprint: String {
        ListFilterFingerprint.make(activeListSearchConfig)
    }

    private var isHistoryTimelineMode: Bool {
        source == .history && listMode == .timeline
    }

    private var filterKey: String {
        let modeKey = isHistoryTimelineMode ? "timeline" : "normal"
        return "\(source.rawValue)-\(modeKey)-\(selectedRanklist.rawValue)-\(selectedFavCat.map(String.init) ?? "all")-f\(filterRevision)"
    }

    private var taskID: String { "\(filterKey)-\(sourceRefreshRevision)" }

    private var listMode: NativeGalleryListMode {
        client.bootstrapState.galleryListMode(for: source)
    }

    private var sourceRefreshRevision: Int {
        switch source {
        case .favorite: return client.favoriteRevision
        case .history: return client.historyRevision
        default: return 0
        }
    }

    public init(
        client: JHenTaiBridgeClient,
        source: GallerySource,
        navModel: JHenTaiNavigationModel
    ) {
        self.client = client
        self.source = source
        self.navModel = navModel
        if let snapshot = navModel.listSnapshot(for: source, context: Self.listContext(client)) {
            _galleries = State(initialValue: snapshot.galleries)
            _nextGid = State(initialValue: snapshot.nextGid)
            _pageIndex = State(initialValue: snapshot.pageIndex)
            _hasMore = State(initialValue: snapshot.hasMore)
            _selectedRanklist = State(initialValue: snapshot.ranklist)
            _selectedFavCat = State(initialValue: snapshot.favCat)
            _lastLoadedFilterKey = State(initialValue: snapshot.filterKey)
            _lastLoadedFilterFingerprint = State(initialValue: snapshot.filterFingerprint)
            _filterRevision = State(initialValue: snapshot.filterRevision)
            _loadedTaskID = State(initialValue: snapshot.taskID)
            _scrollTracker = State(initialValue: GalleryListScrollTracker(restoring: snapshot))
        }
    }

    private static func listContext(_ client: JHenTaiBridgeClient) -> String {
        let state = client.bootstrapState
        return "\(state.site)|\(state.hasLoggedIn)|\(state.userName ?? "")"
    }

    private func saveSnapshot() {
        guard let loadedTaskID, let lastLoadedFilterKey, !galleries.isEmpty else { return }
        navModel.saveListSnapshot(
            GalleryListSnapshot(
                context: Self.listContext(client),
                filterKey: lastLoadedFilterKey,
                taskID: loadedTaskID,
                galleries: galleries,
                nextGid: nextGid,
                pageIndex: pageIndex,
                hasMore: hasMore,
                ranklist: selectedRanklist,
                favCat: selectedFavCat,
                scrollOffset: scrollTracker.offset,
                filterFingerprint: lastLoadedFilterFingerprint ?? currentFilterFingerprint,
                filterRevision: filterRevision
            ),
            for: source
        )
    }

    public var body: some View {
        let l10n = client.l10n
        VStack(spacing: 0) {
            if source == .ranklist {
                Picker(l10n.t("ranklist"), selection: $selectedRanklist) {
                    ForEach(RanklistType.allCases) { type in
                        Text(l10n.ranklistTitle(type)).tag(type)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }

            if source == .favorite {
                favoriteCategoryFilterBar(l10n: l10n)
                    .padding(.bottom, 6)
            }

            Group {
                if isLoading && galleries.isEmpty {
                    ProgressView(l10n.t("loading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, galleries.isEmpty {
                    ContentUnavailableView {
                        Label(l10n.t("unableToLoad"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button(l10n.t("retry")) {
                            Task { await loadInitial(useCacheIfAvailable: false) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if galleries.isEmpty {
                    ContentUnavailableView {
                        Label(l10n.t("noGalleries"), systemImage: source.systemImage)
                    } description: {
                        Text(l10n.t("pullToRefresh"))
                    } actions: {
                        Button(l10n.t("refresh")) {
                            Task { await loadInitial(useCacheIfAvailable: false) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            if isHistoryTimelineMode {
                                HistoryTimelineView(
                                    galleries: galleries.map(navModel.displayGallery),
                                    l10n: l10n,
                                    onOpen: { navModel.openGallery($0) },
                                    onAppear: { triggerLoadMoreIfNeeded(current: $0) },
                                    onDelete: { item in
                                        Task { await deleteHistoryItem(item) }
                                    }
                                )
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                            } else {
                                NativeGalleryCollection(
                                    galleries: galleries.map(navModel.displayGallery),
                                    mode: listMode,
                                    l10n: l10n,
                                    onOpen: { navModel.openGallery($0) },
                                    onAppear: { triggerLoadMoreIfNeeded(current: $0) },
                                    onDelete: source == .history
                                        ? { gallery in Task { await deleteHistoryGallery(gallery) } }
                                        : nil
                                )
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                            }

                            if isLoadingMore {
                                ProgressView()
                                    .padding(.vertical, 16)
                            } else if let loadMoreError {
                                VStack(spacing: 8) {
                                    Text(loadMoreError)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                    Button(l10n.t("retry")) {
                                        self.loadMoreError = nil
                                        Task { await loadMore() }
                                    }
                                    .buttonStyle(.bordered)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                            } else if hasMore && !isLoading {
                                Color.clear
                                    .frame(height: 1)
                                    .onAppear {
                                        Task { await loadMore() }
                                    }
                            }
                        }
                    }
                    .scrollPosition($scrollPosition)
                    .onScrollPhaseChange { _, phase in
                        if phase != .idle { scrollTracker.pendingOffset = nil }
                    }
                    .onScrollGeometryChange(for: GalleryListScrollMetrics.self) { geometry in
                        GalleryListScrollMetrics(
                            offset: geometry.contentOffset.y,
                            contentHeight: geometry.contentSize.height
                        )
                    } action: { _, metrics in
                        if let target = scrollTracker.pendingOffset {
                            guard metrics.contentHeight > target else { return }
                            scrollTracker.pendingOffset = nil
                            scrollTracker.offset = target
                            scrollPosition.scrollTo(y: target)
                        } else {
                            scrollTracker.offset = metrics.offset
                        }
                    }
                    .task {
                        // Fallback when the geometry never changes after the first layout.
                        try? await Task.sleep(for: .milliseconds(80))
                        guard !Task.isCancelled, let target = scrollTracker.pendingOffset else { return }
                        scrollTracker.pendingOffset = nil
                        scrollPosition.scrollTo(y: target)
                    }
                    .refreshable {
                        await Task { @MainActor in
                            await loadInitial(useCacheIfAvailable: false)
                        }.value
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(l10n.sourceTitle(source))
        #if os(macOS)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        #endif
        .toolbar {
            if !duo.layoutMode.usesSplitView && navModel.detailPath.isEmpty {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        navModel.toggleCompactDrawer()
                    } label: {
                        Label(l10n.t("channels"), systemImage: "line.3.horizontal")
                    }
                }
                #else
                ToolbarItem(placement: .navigation) {
                    Button {
                        navModel.toggleCompactDrawer()
                    } label: {
                        Label(l10n.t("channels"), systemImage: "line.3.horizontal")
                    }
                }
                #endif
            }

            #if os(macOS)
            let showsListToolbar = navModel.activeReaderRequest == nil && navModel.detailPath.isEmpty
            #else
            let showsListToolbar = true
            #endif
            if showsListToolbar {
                ToolbarItemGroup(placement: .automatic) {
                    if source == .history {
                        Button(role: .destructive) {
                            isConfirmingClearHistory = true
                        } label: {
                            Label(l10n.t("deleteAll"), systemImage: "trash")
                        }
                        .disabled(galleries.isEmpty || isLoading)
                    }

                    Button {
                        Task { await loadInitial(useCacheIfAvailable: false) }
                    } label: {
                        Label(l10n.t("refresh"), systemImage: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                    .symbolEffect(.rotate, isActive: isLoading)

                    if supportsSavedFilter {
                        Button {
                            isFilterSheetPresented = true
                        } label: {
                            Label(
                                l10n.t("filter"),
                                systemImage: listFilter.hasActiveFilters(forScope: source.rawValue)
                                    ? "line.3.horizontal.decrease.circle.fill"
                                    : "line.3.horizontal.decrease.circle"
                            )
                        }
                    }

                    Button {
                        navModel.isQuickSearchPresented = true
                    } label: {
                        Label(l10n.t("quickSearch"), systemImage: "sparkle.magnifyingglass")
                    }

                    Picker(selection: Binding(
                        get: { listMode },
                        set: { mode in
                            Task {
                                do {
                                    try await client.updateDetailedSettingsSection(
                                        "style", values: ["pageListMode": .object([source.styleRoute: .string(mode.rawValue)])]
                                    )
                                } catch { client.showLocalToast(error.localizedDescription) }
                            }
                        }
                    )) {
                        ForEach(NativeGalleryListMode.availableModes(for: source)) { mode in
                            Text(l10n.t(mode.titleKey)).tag(mode)
                        }
                    } label: {
                        Label(
                            l10n.t("pageListStyle"),
                            systemImage: listMode == .timeline
                                ? "calendar.day.timeline.left"
                                : (listMode.isList ? "list.bullet" : "square.grid.2x2")
                        )
                    }
                    .pickerStyle(.menu)
                }
            }
        }
        .alert(
            l10n.t("deleteAll"),
            isPresented: $isConfirmingClearHistory.gated(by: client.isLocked)
        ) {
            Button(l10n.t("cancel"), role: .cancel) {}
            Button(l10n.t("deleteAll"), role: .destructive) {
                Task { await clearAllHistory() }
            }
        } message: {
            Text(l10n.t("clearHistoryHint"))
        }
        .sheet(isPresented: $isFilterSheetPresented.gated(by: client.isLocked)) {
            SearchFilterSheet(
                client: client,
                filter: $listFilter,
                lockSearchScope: true
            ) {
                isFilterSheetPresented = false
                listFilter.searchType = source.rawValue
                if source == .favorite {
                    selectedFavCat = listFilter.searchFavoriteCategoryIndex
                }
                if let cfg = activeListSearchConfig {
                    Task { _ = try? await client.saveListFilter(source: source, searchConfig: cfg) }
                }
                filterRevision += 1
            }
        }
        .onAppear { GalleryStatusBroadcast.register(navModel) }
        .onDisappear { saveSnapshot() }
        .task(id: taskID) {
            if supportsSavedFilter && !hasLoadedSavedFilter {
                if let saved = try? await client.getListFilter(source: source) {
                    listFilter.apply(searchConfig: saved.searchConfig)
                    listFilter.searchType = source.rawValue
                    if source == .favorite && selectedFavCat == nil {
                        selectedFavCat = listFilter.searchFavoriteCategoryIndex
                    }
                }
                hasLoadedSavedFilter = true
            }
            // Runs again on every return from a detail page or another sidebar item.
            // Saved filters are applied above, so a restored snapshot must match that
            // filter; otherwise the unfiltered pages would stay on screen.
            let fingerprint = currentFilterFingerprint
            if loadedTaskID == taskID, !galleries.isEmpty, lastLoadedFilterFingerprint == fingerprint {
                return
            }
            if lastLoadedFilterKey != filterKey || lastLoadedFilterFingerprint != fingerprint {
                galleries = []
                nextGid = nil
                hasMore = false
                errorMessage = nil
                loadedTaskID = nil
                scrollTracker.pendingOffset = nil
                lastLoadedFilterKey = filterKey
            }
            await loadInitial(useCacheIfAvailable: source != .history && filterRevision == 0)
        }
    }

    private func favoriteCategoryFilterBar(l10n: JHL10n) -> some View {
        let names = client.bootstrapState.favoriteTagNames ?? (0..<10).map { "\(l10n.t("favorite")) \($0)" }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                favFilterChip(title: l10n.t("allFavorites"), isSelected: selectedFavCat == nil) {
                    selectedFavCat = nil
                    listFilter.searchFavoriteCategoryIndex = nil
                    if hasLoadedSavedFilter, let cfg = activeListSearchConfig {
                        Task { _ = try? await client.saveListFilter(source: source, searchConfig: cfg) }
                    }
                }
                ForEach(0..<min(10, names.count), id: \.self) { idx in
                    favFilterChip(title: names[idx], isSelected: selectedFavCat == idx) {
                        selectedFavCat = idx
                        listFilter.searchFavoriteCategoryIndex = idx
                        if hasLoadedSavedFilter, let cfg = activeListSearchConfig {
                            Task { _ = try? await client.saveListFilter(source: source, searchConfig: cfg) }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
    }

    private func favFilterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : .primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? Color.accentColor : Color.secondary.opacity(0.12),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private func loadInitial(useCacheIfAvailable: Bool = true) async {
        let generation = refreshGeneration.begin()
        _ = pageGeneration.begin()
        let statusRevision = navModel.galleryStatusRevision
        let requestedTaskID = taskID
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        loadMoreError = nil
        defer { if refreshGeneration.accepts(generation) { isLoading = false } }

        do {
            let response = try await client.fetchGalleryList(
                source: source,
                pageIndex: source == .ranklist || source == .history ? 0 : nil,
                ranklistType: source == .ranklist ? selectedRanklist : nil,
                favcat: source == .favorite ? selectedFavCat : nil,
                searchConfig: activeListSearchConfig,
                useCacheIfAvailable: useCacheIfAvailable,
                timeline: source == .history ? isHistoryTimelineMode : nil
            )
            guard refreshGeneration.accepts(generation), !Task.isCancelled else { return }
            _ = pageGeneration.begin()
            galleries = deduplicated(response.galleries)
            loadedTaskID = requestedTaskID
            lastLoadedFilterFingerprint = currentFilterFingerprint
            nextGid = response.nextGid
            pageIndex = 0
            hasMore = response.hasMore
            saveSnapshot()
            if !useCacheIfAvailable {
                navModel.clearGalleryStatusOverlays(
                    for: response.galleries.map(\.gid),
                    notNewerThan: statusRevision
                )
            }
        } catch {
            guard refreshGeneration.accepts(generation), !Task.isCancelled else { return }
            if galleries.isEmpty {
                errorMessage = error.localizedDescription
            } else {
                client.showLocalToast("\(client.t("unableToLoad")): \(error.localizedDescription)")
            }
        }
    }

    private func triggerLoadMoreIfNeeded(current: GalleryDTO) {
        guard hasMore, !isLoading, !isLoadingMore, loadMoreError == nil,
              galleries.suffix(6).contains(where: { $0.id == current.id }) else {
            return
        }

        Task {
            await loadMore()
        }
    }

    private func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore, loadMoreError == nil else { return }
        let generation = refreshGeneration.current
        let page = pageGeneration.current
        isLoadingMore = true
        defer {
            if refreshGeneration.accepts(generation), pageGeneration.accepts(page) {
                isLoadingMore = false
            }
        }

        let nextPage = pageIndex + 1
        do {
            let response = try await client.fetchGalleryList(
                source: source,
                nextGid: nextGid,
                pageIndex: (source == .ranklist || source == .history) ? nextPage : nil,
                ranklistType: source == .ranklist ? selectedRanklist : nil,
                favcat: source == .favorite ? selectedFavCat : nil,
                searchConfig: activeListSearchConfig,
                timeline: source == .history ? isHistoryTimelineMode : nil
            )
            guard refreshGeneration.accepts(generation), pageGeneration.accepts(page),
                  !Task.isCancelled else { return }
            let newItems = deduplicated(response.galleries, excluding: galleries)
            galleries.append(contentsOf: newItems)
            nextGid = response.nextGid
            pageIndex = nextPage
            hasMore = response.hasMore && !newItems.isEmpty
            saveSnapshot()
        } catch {
            guard refreshGeneration.accepts(generation), pageGeneration.accepts(page),
                  !Task.isCancelled else { return }
            loadMoreError = error.localizedDescription
        }
    }

    private func deduplicated(_ items: [GalleryDTO], excluding existing: [GalleryDTO] = []) -> [GalleryDTO] {
        if isHistoryTimelineMode {
            var seen = Set(existing.map(HistoryTimelineGrouping.dedupeKey))
            return items.filter { seen.insert(HistoryTimelineGrouping.dedupeKey(for: $0)).inserted }
        }
        return items.uniqueGalleries(excluding: Set(existing.map(\.id)))
    }

    private func clearAllHistory() async {
        do {
            let result = try await client.clearHistory()
            if result.ok {
                galleries = []
                nextGid = nil
                pageIndex = 0
                hasMore = false
                errorMessage = nil
                loadMoreError = nil
                navModel.clearListSnapshot(for: source)
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func deleteHistoryItem(_ item: HistoryTimelineItem) async {
        do {
            let result = try await client.deleteHistoryItem(gid: item.gallery.gid, readDate: item.readDate)
            if result.ok {
                galleries.removeAll { HistoryTimelineGrouping.dedupeKey(for: $0) == item.id }
                if galleries.isEmpty {
                    navModel.clearListSnapshot(for: source)
                } else {
                    saveSnapshot()
                }
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    /// Normal history mode keeps one row per gallery, so delete by gid only.
    private func deleteHistoryGallery(_ gallery: GalleryDTO) async {
        do {
            let result = try await client.deleteHistoryItem(gid: gallery.gid)
            if result.ok {
                galleries.removeAll { $0.gid == gallery.gid }
                if galleries.isEmpty {
                    navModel.clearListSnapshot(for: source)
                } else {
                    saveSnapshot()
                }
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}

private struct GalleryListScrollMetrics: Equatable, Sendable {
    let offset: CGFloat
    let contentHeight: CGFloat
}

/// Scroll offset to keep, and the one still to restore. Not observed: scrolling must not
/// re-render the list.
@MainActor
private final class GalleryListScrollTracker {
    var offset: CGFloat = 0
    var pendingOffset: CGFloat?

    init() {}

    init(restoring snapshot: GalleryListSnapshot) {
        offset = snapshot.scrollOffset
        pendingOffset = snapshot.scrollOffset > 1 ? snapshot.scrollOffset : nil
    }
}

/// Waterfall/Grid gallery card with cover, category badge, rating, and favorite badge.
@available(iOS 26.0, macOS 26.0, *)
public struct GalleryGridCard: View {
    public let gallery: GalleryDTO

    public init(gallery: GalleryDTO) {
        self.gallery = gallery
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .aspectRatio(NativeGalleryWaterfall.coverAspectRatio(gallery), contentMode: .fit)
                    .overlay {
                        EHNativeImage(
                            url: gallery.coverUrl,
                            localPath: gallery.coverPath,
                            galleryId: gallery.gid,
                            maxPixelSize: 640
                        )
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                HStack {
                    CategoryBadge(category: gallery.category)
                    Spacer()
                    if gallery.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(.pink)
                            .padding(5)
                            .jhGlassCapsule()
                    }
                }
                .padding(8)
            }

            NativeTranslatedText(gallery.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack(spacing: 6) {
                RatingBadgeView(rating: gallery.rating, hasRated: gallery.hasRated)
                Spacer()
                if let pageCount = gallery.pageCount {
                    Text("\(pageCount)P")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let language = gallery.language, !language.isEmpty {
                    Text(Self.languageCode(for: language))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private static func languageCode(for raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "chinese", "zh", "zh-cn", "zh-tw", "zh-hans", "zh-hant": return "ZH"
        case "japanese", "ja", "jp": return "JA"
        case "english", "en": return "EN"
        case "korean", "ko", "kr": return "KO"
        case "french", "fr": return "FR"
        case "german", "de": return "DE"
        case "spanish", "es": return "ES"
        case "russian", "ru": return "RU"
        case "italian", "it": return "IT"
        case "portuguese", "pt": return "PT"
        default: return String(raw.prefix(2)).uppercased()
        }
    }
}

/// Horizontal list gallery card with tags preview.
@available(iOS 26.0, macOS 26.0, *)
public struct GalleryRowCard: View {
    public let gallery: GalleryDTO
    public let mode: NativeGalleryListMode

    public init(gallery: GalleryDTO, mode: NativeGalleryListMode = .listWithTags) {
        self.gallery = gallery
        self.mode = mode
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 12) {
            EHNativeImage(
                url: gallery.coverUrl,
                localPath: gallery.coverPath,
                galleryId: gallery.gid,
                maxPixelSize: 480
            )
            .frame(width: mode.showsTags ? 96 : 72, height: mode.showsTags ? 136 : 102)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                NativeTranslatedText(gallery.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)

                if let uploader = gallery.uploader, !uploader.isEmpty {
                    Text(uploader)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if mode.showsTags && !gallery.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(gallery.tags.prefix(6)) { tag in
                                TagPillView(tag: tag)
                            }
                        }
                    }
                }

                Spacer(minLength: 2)

                HStack(spacing: 8) {
                    CategoryBadge(category: gallery.category)
                    RatingBadgeView(rating: gallery.rating, hasRated: gallery.hasRated)
                    Spacer()
                    if gallery.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(.pink)
                    }
                    if let pageCount = gallery.pageCount {
                        Text("\(pageCount)P")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(10)
        .background(mode.isFlat ? Color.clear : Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: mode.isFlat ? 0 : 16, style: .continuous))
        .overlay(alignment: .bottom) {
            if mode.isFlat { Divider() }
        }
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
