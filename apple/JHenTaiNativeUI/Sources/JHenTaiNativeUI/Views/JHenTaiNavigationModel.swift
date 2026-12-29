import Foundation
import SwiftUI

/// All top-level destinations in JHenTai's native Apple UI.
public enum JHenTaiDestination: String, CaseIterable, Identifiable, Hashable, Sendable {
    case home
    case popular
    case ranklist
    case watched
    case favorite
    case history
    case search
    case downloads
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Home"
        case .popular: return "Popular"
        case .ranklist: return "Ranklist"
        case .watched: return "Watched"
        case .favorite: return "Favorite"
        case .history: return "History"
        case .search: return "Search"
        case .downloads: return "Downloads"
        case .settings: return "Settings"
        }
    }

    public var systemImage: String {
        switch self {
        case .home: return "house"
        case .popular: return "flame"
        case .ranklist: return "chart.bar"
        case .watched: return "eye"
        case .favorite: return "heart"
        case .history: return "clock.arrow.circlepath"
        case .search: return "magnifyingglass"
        case .downloads: return "arrow.down.circle"
        case .settings: return "gearshape"
        }
    }

    public var gallerySource: GallerySource? {
        switch self {
        case .home: return .gallery
        case .popular: return .popular
        case .ranklist: return .ranklist
        case .watched: return .watched
        case .favorite: return .favorite
        case .history: return .history
        case .search: return .search
        case .downloads, .settings: return nil
        }
    }

    /// Sidebar browse destinations for iPhone Duo / iPadOS / macOS `NavigationSplitView`.
    public static let browseDestinations: [JHenTaiDestination] = [
        .home, .popular, .ranklist, .watched, .favorite, .history, .search,
    ]

    /// Channel destinations displayed inside the compact content-shift drawer.
    public static let drawerBrowseChannels: [JHenTaiDestination] = [
        .home, .popular, .ranklist, .watched, .favorite, .history,
    ]

    /// Sidebar library/system destinations.
    public static let libraryDestinations: [JHenTaiDestination] = [
        .downloads, .settings,
    ]
}

/// Top-level compact tab buckets (3 core tabs + dedicated Search tab).
public enum CompactRootTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case mainSite
    case downloads
    case settings
    case search

    public var id: String { rawValue }
}

/// Lightweight favorite/rating overlay keyed by gid.
/// List rows are value types, so cells consult this instead of waiting for a full reload.
public struct GalleryStatusOverlay: Sendable, Equatable {
    public var isFavorite: Bool?
    public var rating: Double?
    public var hasRated: Bool?
    public var favoriteCount: Int?
    public var replacesFavoriteTag = false
    public var favoriteTagIndex: Int?
    public var favoriteTagName: String?
    /// Monotonic write revision used to avoid clearing an overlay that was updated
    /// after a list request started.
    public var revision = 0

    public init() {}
}

/// Pushes a gallery, or pops back to an existing gid instead of stacking a duplicate.
public enum GalleryStackPolicy {
    public static func pushing(_ gallery: GalleryDTO, onto path: [GalleryDTO]) -> [GalleryDTO] {
        if let index = path.lastIndex(where: { $0.gid == gallery.gid }) {
            return Array(path.prefix(through: index))
        }
        var copy = path
        copy.append(gallery)
        return copy
    }
}

extension GalleryDTO {
    func applying(_ overlay: GalleryStatusOverlay?) -> GalleryDTO {
        guard let overlay else { return self }
        return GalleryDTO(
            gid: gid,
            token: token,
            galleryUrl: galleryUrl,
            title: title,
            category: category,
            coverUrl: coverUrl,
            coverWidth: coverWidth,
            coverHeight: coverHeight,
            coverPath: coverPath,
            pageCount: pageCount,
            rating: overlay.rating ?? rating,
            hasRated: overlay.hasRated ?? hasRated,
            isFavorite: overlay.isFavorite ?? isFavorite,
            favoriteTagIndex: overlay.replacesFavoriteTag ? overlay.favoriteTagIndex : favoriteTagIndex,
            favoriteTagName: overlay.replacesFavoriteTag ? overlay.favoriteTagName : favoriteTagName,
            language: language,
            uploader: uploader,
            publishTime: publishTime,
            isExpunged: isExpunged,
            tags: tags,
            sourceDeviceId: sourceDeviceId,
            lastReadTime: lastReadTime,
            readDate: readDate
        )
    }
}

/// One list's loaded pages, kept while another sidebar item is shown.
struct GalleryListSnapshot {
    /// Site and account the pages were loaded with.
    let context: String
    let filterKey: String
    let taskID: String
    let galleries: [GalleryDTO]
    let nextGid: String?
    let pageIndex: Int
    let hasMore: Bool
    let ranklist: RanklistType
    let favCat: Int?
    let scrollOffset: CGFloat
    /// Filter used to load these pages. Empty when the source has no saved filter.
    var filterFingerprint: String = ""
    var filterRevision: Int = 0
    var savedAt = Date()
}

/// Search tab session. SearchView is removed from the hierarchy when the tab swaps to
/// `Color.clear`, so this reference type keeps the query, filters, tags, and cursors.
@MainActor
public final class SearchSession: ObservableObject, Identifiable {
    public let id: UUID
    @Published public var queryText = ""
    @Published public var isShowingResults = false
    @Published public var results: [GalleryDTO] = []
    @Published public var totalCount: Int?
    @Published public var nextGid: String?
    @Published public var hasMore = false
    @Published public var isSearching = false
    @Published public var isLoadingMore = false
    @Published public var errorMessage: String?
    @Published public var loadMoreError: String?
    @Published public var activeResultsQuery: [String: JSONValue] = [:]
    @Published public var filter = SearchFilterState()
    @Published public var useSearchFilters = true
    @Published public var selectedTags: [SavedSearchTag] = []
    @Published public var tagSuggestions: [TagSuggestionItem] = []
    @Published public var fileSearchRedirectURL: String?
    @Published public var fileSearchLabel: String?

    var requestGeneration = SearchRequestGeneration()
    var loadMoreGeneration = SearchRequestGeneration()
    var suggestionGeneration = SearchRequestGeneration()
    var suggestionTask: Task<Void, Never>?

    public init(id: UUID = UUID()) {
        self.id = id
    }

    public var tabTitle: String? {
        if let label = fileSearchLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if !selectedTags.isEmpty {
            return selectedTags.map(\.displayText).joined(separator: " ")
        }
        return nil
    }

    /// Keeps `selectedTags` and `filter.tags` in sync. `selectedTags` is the live UI
    /// state; `filter.tags` feeds `hasActiveFilters` and Quick Search save/apply.
    public func setSelectedTags(_ tags: [SavedSearchTag]) {
        if selectedTags != tags { selectedTags = tags }
        if filter.tags != tags { filter.tags = tags }
    }

    public func toggleSelectedTag(_ tag: SavedSearchTag) {
        var tags = selectedTags
        if let index = tags.firstIndex(where: { $0.id == tag.id }) {
            tags.remove(at: index)
        } else {
            tags.append(tag)
        }
        setSelectedTags(tags)
    }
}

/// Forwards favorite/rating updates to every live navigation model.
/// Detail views are not given the model by the shell, so they broadcast here.
@MainActor
public enum GalleryStatusBroadcast {
    private final class Box {
        weak var model: JHenTaiNavigationModel?
        init(_ model: JHenTaiNavigationModel) { self.model = model }
    }

    private static var boxes: [Box] = []

    public static func register(_ model: JHenTaiNavigationModel) {
        boxes.removeAll { $0.model == nil }
        if !boxes.contains(where: { $0.model === model }) {
            boxes.append(Box(model))
        }
    }

    public static func apply(gid: Int, _ mutate: (inout GalleryStatusOverlay) -> Void) {
        boxes.removeAll { $0.model == nil }
        for box in boxes {
            box.model?.updateGalleryStatus(gid: gid, mutate)
        }
    }
}

/// Shared navigation state held above the adaptive TabView / NavigationSplitView shell
/// so folding or unfolding an iPhone Duo preserves the active destination, pushed detail stack,
/// and search query without resetting.
@MainActor
public final class JHenTaiNavigationModel: ObservableObject {
    @Published public var selectedDestination: JHenTaiDestination = .home
    /// Remembers the active browse channel (`home`/`popular`/`ranklist`/`watched`/`favorite`/`history`)
    /// when switching between compact tabs (`Main Site`, `Downloads`, `Settings`, `Search`).
    @Published public var activeBrowseChannel: JHenTaiDestination = .home
    @Published public var isCompactDrawerOpen: Bool = false
    /// Independent per-tab navigation stacks so pushing a GalleryDetailView in one tab
    /// never leaks into Downloads, Settings, or Search tabs.
    @Published public var mainSitePath: [GalleryDTO] = []
    @Published public var downloadsPath: [GalleryDTO] = []
    @Published public var settingsPath: [GalleryDTO] = []
    @Published public var searchPath: [GalleryDTO] = []
    @Published public var columnVisibility: NavigationSplitViewVisibility = .automatic
    @Published public private(set) var sidebarSelectionEpoch: Int = 0

    /// Identity for `NavigationSplitView`'s detail `NavigationStack`.
    /// Bumping on every sidebar selection (including re-selecting the active
    /// destination) resets pushed `NavigationLink` subpages cleanly.
    public var splitDetailStackID: String {
        "\(selectedDestination.rawValue)#\(sidebarSelectionEpoch)"
    }
    @Published public var pendingSearchKeyword: String = ""
    @Published public var pendingQuickSearchConfig: [String: JSONValue]?
    @Published public var isQuickSearchPresented: Bool = false
    @Published public var isUserProfileSheetPresented: Bool = false
    @Published public var isLanSilentModePresented: Bool = false
    @Published public var activeReaderRequest: ReaderLaunchRequest?
    /// List the current gallery/reader was opened from, so revealing the sidebar
    /// returns to Favorites, Watched, Search, or whichever source was used.
    public private(set) var readerSourceDestination: JHenTaiDestination?
    @Published public var galleryStatusOverlays: [Int: GalleryStatusOverlay] = [:]
    /// Monotonic revision bumped by every `updateGalleryStatus`. Views snapshot this
    /// before a network load so a stale response cannot clear a newer local update.
    public private(set) var galleryStatusRevision: Int = 0
    @Published public var searchSessions: [SearchSession]
    @Published public var activeSearchSessionID: UUID

    public var searchSession: SearchSession {
        searchSessions.first(where: { $0.id == activeSearchSessionID }) ?? searchSessions[0]
    }

    /// Not published: only read when a list view is created.
    private var listSnapshots: [GallerySource: GalleryListSnapshot] = [:]
    static let listSnapshotLifetime: TimeInterval = 10 * 60

    public init() {
        let initial = SearchSession()
        self.searchSessions = [initial]
        self.activeSearchSessionID = initial.id
    }

    @discardableResult
    public func addSearchTab(activate: Bool = true) -> SearchSession {
        let session = SearchSession()
        searchSessions.append(session)
        if activate {
            activeSearchSessionID = session.id
        }
        return session
    }

    public func selectSearchTab(_ id: UUID) {
        guard searchSessions.contains(where: { $0.id == id }) else { return }
        activeSearchSessionID = id
    }

    public func closeSearchTab(_ id: UUID) {
        guard let index = searchSessions.firstIndex(where: { $0.id == id }) else { return }
        if searchSessions.count == 1 {
            let replacement = SearchSession()
            searchSessions = [replacement]
            activeSearchSessionID = replacement.id
            return
        }
        searchSessions.remove(at: index)
        if activeSearchSessionID == id {
            let nextIndex = max(0, index - 1)
            activeSearchSessionID = searchSessions[nextIndex].id
        }
    }

    public func closeOtherSearchTabs(keeping id: UUID) {
        guard let kept = searchSessions.first(where: { $0.id == id }) else { return }
        searchSessions = [kept]
        activeSearchSessionID = kept.id
    }

    func saveListSnapshot(_ snapshot: GalleryListSnapshot, for source: GallerySource) {
        listSnapshots[source] = snapshot
    }

    func clearListSnapshot(for source: GallerySource) {
        listSnapshots.removeValue(forKey: source)
    }

    func listSnapshot(for source: GallerySource, context: String, now: Date = Date()) -> GalleryListSnapshot? {
        guard let snapshot = listSnapshots[source], snapshot.context == context,
              now.timeIntervalSince(snapshot.savedAt) < Self.listSnapshotLifetime else { return nil }
        return snapshot
    }

    public var readerParentSourceDestination: JHenTaiDestination {
        readerSourceDestination ?? selectedDestination
    }

    public func readerParentGalleries() -> [GalleryDTO] {
        switch readerParentSourceDestination {
        case .search:
            return searchSession.results
        case .home:
            return listSnapshots[.gallery]?.galleries ?? []
        case .popular:
            return listSnapshots[.popular]?.galleries ?? []
        case .ranklist:
            return listSnapshots[.ranklist]?.galleries ?? []
        case .watched:
            return listSnapshots[.watched]?.galleries ?? []
        case .favorite:
            return listSnapshots[.favorite]?.galleries ?? []
        case .history:
            return listSnapshots[.history]?.galleries ?? []
        case .downloads, .settings:
            return []
        }
    }

    public func switchReader(to gallery: GalleryDTO) {
        if readerSourceDestination == nil {
            readerSourceDestination = selectedDestination
        }
        let sourceKind: ReaderSourceKind = (gallery.sourceDeviceId != nil) ? .lan : .online
        activeReaderRequest = ReaderLaunchRequest(
            source: sourceKind,
            sourceDeviceId: gallery.sourceDeviceId,
            gid: gallery.gid,
            token: gallery.token,
            galleryUrl: gallery.galleryUrl,
            title: gallery.title,
            pageCount: gallery.pageCount
        )
    }

    func clearListSnapshots() {
        listSnapshots.removeAll()
    }

    public func updateGalleryStatus(gid: Int, _ mutate: (inout GalleryStatusOverlay) -> Void) {
        var current = galleryStatusOverlays[gid] ?? GalleryStatusOverlay()
        mutate(&current)
        galleryStatusRevision &+= 1
        current.revision = galleryStatusRevision
        var next = galleryStatusOverlays
        next[gid] = current
        galleryStatusOverlays = next
    }

    /// Removes overlays for `gids` after fresh server data has been applied. When
    /// `revision` is given, overlays written after that snapshot are preserved so a
    /// slow list response cannot undo a newer favorite/rating action.
    public func clearGalleryStatusOverlays(for gids: [Int], notNewerThan revision: Int? = nil) {
        var next = galleryStatusOverlays
        var changed = false
        for gid in gids {
            guard let overlay = next[gid] else { continue }
            if let revision, overlay.revision > revision { continue }
            next.removeValue(forKey: gid)
            changed = true
        }
        if changed { galleryStatusOverlays = next }
    }

    public func displayGallery(_ gallery: GalleryDTO) -> GalleryDTO {
        gallery.applying(galleryStatusOverlays[gallery.gid])
    }

    /// Computed accessor for the currently active tab's navigation path.
    public var detailPath: [GalleryDTO] {
        get {
            switch compactRootTab {
            case .mainSite: return mainSitePath
            case .downloads: return downloadsPath
            case .settings: return settingsPath
            case .search: return searchPath
            }
        }
        set {
            switch compactRootTab {
            case .mainSite: mainSitePath = newValue
            case .downloads: downloadsPath = newValue
            case .settings: settingsPath = newValue
            case .search: searchPath = newValue
            }
        }
    }

    public func openUserProfileSheet() {
        isCompactDrawerOpen = false
        isUserProfileSheetPresented = true
    }

    public var compactRootTab: CompactRootTab {
        switch selectedDestination {
        case .downloads: return .downloads
        case .settings: return .settings
        case .search: return .search
        case .home, .popular, .ranklist, .watched, .favorite, .history:
            return .mainSite
        }
    }

    public func selectCompactTab(_ tab: CompactRootTab) {
        isCompactDrawerOpen = false
        switch tab {
        case .mainSite:
            selectedDestination = activeBrowseChannel
        case .downloads:
            selectedDestination = .downloads
        case .settings:
            selectedDestination = .settings
        case .search:
            selectedDestination = .search
        }
    }

    public func selectSidebarDestination(_ destination: JHenTaiDestination) {
        let previousDestination = selectedDestination
        closeReader()
        readerSourceDestination = nil
        if previousDestination != destination {
            clearPath(for: previousDestination)
        }
        if JHenTaiDestination.drawerBrowseChannels.contains(destination) {
            activeBrowseChannel = destination
        }
        selectedDestination = destination
        sidebarSelectionEpoch &+= 1
        if compactRootTabFor(previousDestination) != compactRootTabFor(destination) ||
            previousDestination == destination {
            clearPath(for: destination)
        }
        isCompactDrawerOpen = false
    }

    private func compactRootTabFor(_ destination: JHenTaiDestination) -> CompactRootTab {
        switch destination {
        case .downloads: return .downloads
        case .settings: return .settings
        case .search: return .search
        case .home, .popular, .ranklist, .watched, .favorite, .history:
            return .mainSite
        }
    }

    private func clearPath(for destination: JHenTaiDestination) {
        switch destination {
        case .downloads:
            if !downloadsPath.isEmpty { downloadsPath.removeAll() }
        case .settings:
            if !settingsPath.isEmpty { settingsPath.removeAll() }
        case .search:
            if !searchPath.isEmpty { searchPath.removeAll() }
        case .home, .popular, .ranklist, .watched, .favorite, .history:
            if !mainSitePath.isEmpty { mainSitePath.removeAll() }
        }
    }

    public func selectBrowseChannel(_ channel: JHenTaiDestination) {
        activeBrowseChannel = channel
        selectedDestination = channel
        if !mainSitePath.isEmpty {
            mainSitePath.removeAll()
        }
        isCompactDrawerOpen = false
    }

    public func toggleCompactDrawer() {
        isCompactDrawerOpen.toggle()
    }

    /// True when the compact right-swipe drawer gesture may engage without conflicting
    /// with `NavigationStack` swipe-back.
    public var canSwipeCompactDrawer: Bool {
        compactRootTab == .mainSite && mainSitePath.isEmpty
    }

    public func openReader(_ request: ReaderLaunchRequest) {
        if readerSourceDestination == nil {
            readerSourceDestination = selectedDestination
        }
        columnVisibility = .detailOnly
        activeReaderRequest = request
    }

    public func closeReader() {
        activeReaderRequest = nil
    }

    public func returnToReaderSourceList() {
        let source = readerSourceDestination ?? selectedDestination
        closeReader()
        if JHenTaiDestination.drawerBrowseChannels.contains(source) {
            activeBrowseChannel = source
        }
        selectedDestination = source
        sidebarSelectionEpoch &+= 1
        clearPath(for: source)
        readerSourceDestination = nil
        isCompactDrawerOpen = false
    }

    public func openGallery(_ gallery: GalleryDTO) {
        GalleryStatusBroadcast.register(self)
        if detailPath.isEmpty {
            readerSourceDestination = selectedDestination
        }
        detailPath = GalleryStackPolicy.pushing(gallery, onto: detailPath)
    }

    public func popGallery() {
        if !detailPath.isEmpty {
            detailPath.removeLast()
        }
    }

    public func navigateToSearch(keyword: String, searchConfig: [String: JSONValue]? = nil) {
        pendingSearchKeyword = keyword
        pendingQuickSearchConfig = searchConfig
        selectedDestination = .search
        sidebarSelectionEpoch &+= 1
        if !searchPath.isEmpty {
            searchPath.removeAll()
        }
    }
}
