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
    @Published public var pendingSearchKeyword: String = ""
    @Published public var pendingQuickSearchConfig: [String: JSONValue]?
    @Published public var isQuickSearchPresented: Bool = false
    @Published public var isUserProfileSheetPresented: Bool = false
    @Published public var isLanSilentModePresented: Bool = false
    @Published public var activeReaderRequest: ReaderLaunchRequest?

    public init() {}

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

    public func selectBrowseChannel(_ channel: JHenTaiDestination) {
        activeBrowseChannel = channel
        selectedDestination = channel
        mainSitePath.removeAll()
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
        activeReaderRequest = request
    }

    public func closeReader() {
        activeReaderRequest = nil
    }

    public func openGallery(_ gallery: GalleryDTO) {
        if detailPath.last?.gid != gallery.gid {
            detailPath.append(gallery)
        }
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
        searchPath.removeAll()
    }
}
