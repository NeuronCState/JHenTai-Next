import CoreGraphics
import Foundation
import Testing
@testable import JHenTaiNativeUI

@Suite("List and search bugfixes")
struct ListSearchBugfixTests {
    @Test("searchType accepts Dart's integer index and the enum name")
    func searchTypeWire() {
        #expect(SearchTypeWire.names == ["gallery", "popular", "favorite", "watched", "history"])
        #expect(SearchTypeWire.parse(.int(0)) == "gallery")
        #expect(SearchTypeWire.parse(.int(2)) == "favorite")
        #expect(SearchTypeWire.parse(.int(3)) == "watched")
        #expect(SearchTypeWire.parse(.int(4)) == "history")
        #expect(SearchTypeWire.parse(.double(1)) == "popular")
        #expect(SearchTypeWire.parse(.string("Favorite")) == "favorite")
        #expect(SearchTypeWire.parse(.string("watched")) == "watched")
        #expect(SearchTypeWire.parse(.int(9)) == nil)
        #expect(SearchTypeWire.parse(.null) == nil)
    }

    @Test("Quick search reads includeGameCg and the legacy includeGameCG key")
    func gameCgKeyAndQuickSearchFields() {
        var fromLegacy = SearchFilterState()
        fromLegacy.apply(searchConfig: [
            "searchType": .int(2),
            "includeGameCG": .bool(false),
            "includeDoujinshi": .bool(true),
            "language": .string("japanese"),
            "searchFavoriteCategoryIndex": .int(3),
            "tags": .array([
                .object([
                    "namespace": .string("artist"),
                    "key": .string("test artist"),
                    "tagName": .string("Test Artist"),
                ]),
            ]),
        ])
        #expect(fromLegacy.searchType == "favorite")
        #expect(!fromLegacy.includedCategories.contains("includeGameCg"))
        #expect(fromLegacy.includedCategories.contains("includeDoujinshi"))
        #expect(fromLegacy.language == "japanese")
        #expect(fromLegacy.searchFavoriteCategoryIndex == 3)
        #expect(fromLegacy.tags.map(\.key) == ["test artist"])

        var fromCanonical = SearchFilterState()
        fromCanonical.apply(searchConfig: ["includeGameCg": .bool(false), "includeManga": .bool(true)])
        #expect(!fromCanonical.includedCategories.contains("includeGameCg"))

        let saved = fromLegacy.toSearchConfig(keyword: "touhou", tags: fromLegacy.tags)
        #expect(saved["includeGameCg"] == .bool(false))
        #expect(saved["includeGameCG"] == nil)
        #expect(saved["language"] == .string("japanese"))
        #expect(saved["searchFavoriteCategoryIndex"] == .int(3))
        #expect(saved["searchType"] == .string("favorite"))
        #expect(saved["tags"]?.arrayValue?.count == 1)

        let hidden = fromLegacy.toSearchConfig(keyword: "touhou", tags: fromLegacy.tags, includeHiddenFilters: false)
        #expect(hidden["includeGameCg"] == nil)
        #expect(hidden["language"] == nil)
        #expect(hidden["minimumRating"] == nil)
        #expect(hidden["searchFavoriteCategoryIndex"] == nil)
        #expect(hidden["tags"]?.arrayValue?.count == 1)
        #expect(hidden["disableFilterForTags"] == .bool(true))
        #expect(hidden["keyword"] == .string("touhou"))
    }

    @Test("A newer request generation drops the previous one")
    func requestGeneration() {
        var requests = SearchRequestGeneration()
        let first = requests.begin()
        let paging = requests.current
        #expect(requests.accepts(paging))
        let refresh = requests.begin()
        #expect(!requests.accepts(first))
        #expect(!requests.accepts(paging))
        #expect(requests.accepts(refresh))
    }

    @MainActor
    @Test("openGallery pops back to an existing gid and still stacks distinct galleries")
    func openGalleryDuplicatePolicy() {
        let a = GalleryDTO(gid: 1, token: "a", galleryUrl: "https://e-hentai.org/g/1/a/", title: "A", category: "Misc", coverUrl: "")
        let b = GalleryDTO(gid: 2, token: "b", galleryUrl: "https://e-hentai.org/g/2/b/", title: "B", category: "Misc", coverUrl: "")
        let aAgain = GalleryDTO(gid: 1, token: "a2", galleryUrl: "https://e-hentai.org/g/1/a2/", title: "A2", category: "Misc", coverUrl: "")

        #expect(GalleryStackPolicy.pushing(a, onto: []).map(\.gid) == [1])
        #expect(GalleryStackPolicy.pushing(b, onto: [a]).map(\.gid) == [1, 2])
        #expect(GalleryStackPolicy.pushing(aAgain, onto: [a, b]).map(\.gid) == [1])
        #expect(GalleryStackPolicy.pushing(a, onto: [a]).map(\.title) == ["A"])

        let nav = JHenTaiNavigationModel()
        nav.openGallery(a)
        nav.openGallery(b)
        nav.openGallery(aAgain)
        #expect(nav.mainSitePath.map(\.gid) == [1])
        #expect(nav.mainSitePath.first?.title == "A")
        nav.openGallery(b)
        #expect(nav.mainSitePath.map(\.gid) == [1, 2])
    }

    @Test("Archive byte text uses the live progress counts")
    func archiveByteLabelFollowsLiveProgress() {
        let live = DownloadProgressEvent(
            kind: "archive",
            gid: 9,
            status: "downloading",
            downloadedCount: 2_500_000,
            totalCount: 8_000_000,
            speed: "1 MB/s",
            progress: 0.31
        )
        let counts = ArchiveDownloadByteLabel.counts(summaryDownloaded: 100, summaryTotal: 9_000_000, live: live)
        #expect(counts.downloaded == 2_500_000)
        #expect(counts.total == 8_000_000)
        let idle = ArchiveDownloadByteLabel.counts(summaryDownloaded: 100, summaryTotal: 9_000_000, live: nil)
        #expect(idle.downloaded == 100)
        #expect(idle.total == 9_000_000)
    }

    @Test("iPad asymmetric insets are not Duo; only the hosting window fills a zero proxy")
    func iPadIsNotDuoAndHostWindowSafeArea() {
        let ipad = DuoLayoutMetrics.evaluate(
            viewportSize: CGSize(width: 1024, height: 768),
            safeAreaTop: 0,
            safeAreaBottom: 0,
            safeAreaLeading: 62,
            safeAreaTrailing: 0,
            isCompactHorizontalSizeClass: false,
            isMacOS: false,
            isPhoneIdiom: false
        )
        #expect(!ipad.isDuoVerticalBar)
        #expect(ipad.barSide == .none)
        #expect(ipad.layoutMode == .regularSplit)

        let phone = DuoLayoutMetrics.evaluate(
            viewportSize: CGSize(width: 780, height: 640),
            safeAreaTop: 0,
            safeAreaBottom: 0,
            safeAreaLeading: 0,
            safeAreaTrailing: 62,
            isCompactHorizontalSizeClass: true,
            isMacOS: false,
            isPhoneIdiom: true
        )
        #expect(phone.isDuoVerticalBar)
        #expect(phone.layoutMode == .duoSplit)

        let hosted = DuoLayoutMetrics.resolveSafeArea(
            proxyTop: 0, proxyBottom: 0, proxyLeading: 0, proxyTrailing: 0,
            hostTop: 47, hostBottom: 21, hostLeading: 0, hostTrailing: 0
        )
        #expect(hosted.top == 47)
        #expect(hosted.bottom == 21)

        let proxyWins = DuoLayoutMetrics.resolveSafeArea(
            proxyTop: 59, proxyBottom: 34, proxyLeading: 0, proxyTrailing: 0,
            hostTop: 1, hostBottom: 2, hostLeading: 3, hostTrailing: 4
        )
        #expect(proxyWins.top == 59)
        #expect(proxyWins.bottom == 34)

        let neither = DuoLayoutMetrics.resolveSafeArea(
            proxyTop: 0, proxyBottom: 0, proxyLeading: 0, proxyTrailing: 0,
            hostTop: nil, hostBottom: nil, hostLeading: nil, hostTrailing: nil
        )
        #expect(neither.top == 0)
        #expect(neither.leading == 0)
    }

    @MainActor
    @Test("Gallery status overlay replaces list favorite and rating without a reload")
    func galleryStatusOverlay() {
        let nav = JHenTaiNavigationModel()
        GalleryStatusBroadcast.register(nav)
        let original = GalleryDTO(
            gid: 42, token: "t", galleryUrl: "https://e-hentai.org/g/42/t/",
            title: "G", category: "Misc", coverUrl: "", rating: 3, hasRated: false, isFavorite: false
        )
        GalleryStatusBroadcast.apply(gid: 42) { overlay in
            overlay.isFavorite = true
            overlay.rating = 4.5
            overlay.hasRated = true
            overlay.favoriteCount = 12
            overlay.replacesFavoriteTag = true
            overlay.favoriteTagIndex = 2
            overlay.favoriteTagName = "Slot"
        }
        let displayed = nav.displayGallery(original)
        #expect(displayed.isFavorite)
        #expect(displayed.rating == 4.5)
        #expect(displayed.hasRated)
        #expect(displayed.favoriteTagIndex == 2)
        #expect(displayed.favoriteTagName == "Slot")
        #expect(displayed.title == "G")
    }

    @Test("Search scope picker excludes the local-only history source")
    func searchScopeOptions() {
        #expect(SearchFilterState.searchScopeOptions.map(\.value) == ["gallery", "popular", "favorite", "watched"])
        #expect(SearchTypeWire.searchableNames == SearchFilterState.searchScopeOptions.map(\.value))
        #expect(!SearchTypeWire.searchableNames.contains("history"))
        // Dart's enum index still decodes for wire parity, but cannot be selected as a scope.
        #expect(SearchTypeWire.parse(.int(4)) == "history")
        #expect(SearchTypeWire.parseSearchScope(.int(4)) == nil)
        #expect(SearchTypeWire.parseSearchScope(.string("History")) == nil)
        #expect(SearchTypeWire.parseSearchScope(.string("Favorite")) == "favorite")

        var state = SearchFilterState()
        state.searchType = "favorite"
        state.apply(searchConfig: ["searchType": .int(4)])
        #expect(state.searchType == "gallery")
    }

    @Test("Previous results are kept only for a failed refresh of the same query")
    func searchFailureRetentionPolicy() {
        let a: [String: JSONValue] = ["keyword": .string("a"), "searchType": .string("gallery")]
        let b: [String: JSONValue] = ["keyword": .string("b"), "searchType": .string("gallery")]
        #expect(SearchResultsRetention.keepsPreviousResults(hadResults: true, previousQuery: a, nextQuery: a))
        #expect(!SearchResultsRetention.keepsPreviousResults(hadResults: true, previousQuery: a, nextQuery: b))
        #expect(!SearchResultsRetention.keepsPreviousResults(hadResults: false, previousQuery: [:], nextQuery: a))
        #expect(!SearchResultsRetention.keepsPreviousResults(hadResults: true, previousQuery: [:], nextQuery: a))
    }

    @MainActor
    @Test("Overlay clear drops stale entries but keeps updates newer than the load snapshot")
    func galleryStatusOverlayClear() {
        let nav = JHenTaiNavigationModel()
        let original = GalleryDTO(
            gid: 42, token: "t", galleryUrl: "https://e-hentai.org/g/42/t/",
            title: "G", category: "Misc", coverUrl: "", rating: 4.5, hasRated: false, isFavorite: false
        )
        let snapshotBeforeUpdate = nav.galleryStatusRevision
        nav.updateGalleryStatus(gid: 42) { overlay in
            overlay.isFavorite = true
            overlay.rating = 4.8
        }
        let snapshotAfterUpdate = nav.galleryStatusRevision
        #expect(nav.displayGallery(original).isFavorite)
        #expect(nav.displayGallery(original).rating == 4.8)

        // A load that started before the local action must not clear it.
        nav.clearGalleryStatusOverlays(for: [42], notNewerThan: snapshotBeforeUpdate)
        #expect(nav.displayGallery(original).isFavorite)

        // A load that started after the local action drops the stale overlay and the
        // fresh list DTO (0.5-step rating) becomes visible again.
        nav.clearGalleryStatusOverlays(for: [42], notNewerThan: snapshotAfterUpdate)
        #expect(!nav.displayGallery(original).isFavorite)
        #expect(nav.displayGallery(original).rating == 4.5)

        // An overlay written after the captured snapshot survives a slow list response.
        nav.updateGalleryStatus(gid: 42) { $0.isFavorite = true }
        let loadSnapshot = nav.galleryStatusRevision
        nav.updateGalleryStatus(gid: 42) { $0.rating = 4.0 }
        nav.clearGalleryStatusOverlays(for: [42], notNewerThan: loadSnapshot)
        #expect(nav.displayGallery(original).isFavorite)
        #expect(nav.displayGallery(original).rating == 4.0)

        // Clearing other gids leaves 42 alone.
        nav.updateGalleryStatus(gid: 7) { $0.isFavorite = true }
        nav.clearGalleryStatusOverlays(for: [7], notNewerThan: nav.galleryStatusRevision)
        #expect(nav.galleryStatusOverlays[7] == nil)
        #expect(nav.galleryStatusOverlays[42] != nil)
    }

    @MainActor
    @Test("SearchSession keeps selected tags and filter.tags in sync")
    func selectedTagsSync() {
        let session = SearchSession()
        let artist = SavedSearchTag(namespace: "artist", key: "alice", tagName: "Alice")
        let tag = SavedSearchTag(namespace: "female", key: "glasses")

        session.setSelectedTags([artist])
        #expect(session.selectedTags == [artist])
        #expect(session.filter.tags == [artist])
        #expect(session.filter.hasActiveFilters)

        session.toggleSelectedTag(tag)
        #expect(session.selectedTags == [artist, tag])
        #expect(session.filter.tags == [artist, tag])

        session.toggleSelectedTag(artist)
        #expect(session.selectedTags == [tag])
        #expect(session.filter.tags == [tag])

        session.setSelectedTags([])
        #expect(session.selectedTags.isEmpty)
        #expect(session.filter.tags.isEmpty)
        #expect(!session.filter.hasActiveFilters)
    }

    @Test("View fixes keep their generation and ordering guards")
    func viewSourceContracts() throws {
        let detail = try source("Views/GalleryDetailView.swift")
        let deepLink = try source("Features/DeepLink/GalleryImageDeepLinkView.swift")
        let list = try source("Views/GalleryListView.swift")
        let search = try source("Views/SearchView.swift")

        // #4: a late deep-link resolution from an older URL is discarded.
        #expect(deepLink.contains("@State private var resolveGeneration = SearchRequestGeneration()"))
        #expect(deepLink.contains("let result = try await client.resolveImagePageUrl(url)"))
        #expect(deepLink.contains("resolveGeneration.accepts(generation)"))

        // #5: the favorite baseline is captured before the toggle request yields.
        let toggle = try section(in: detail, from: "private func performToggleFavorite", to: "private func submitRating")
        let wasFavorite = try #require(toggle.range(of: "let wasFavorite = isFavorite"))
        let toggleAwait = try #require(toggle.range(of: "try await client.toggleFavorite"))
        #expect(wasFavorite.lowerBound < toggleAwait.lowerBound)

        // #1: opening a detail no longer publishes the precise realRating to the list overlay.
        let load = try section(in: detail, from: "private func loadDetail", to: "private func searchSimilarGalleries")
        #expect(load.contains("rating: nil"))
        #expect(!load.contains("rating: fetched.realRating"))

        // #1/#3: fresh list/search responses clear overlays and only same-query refresh failures keep results.
        #expect(list.contains("navModel.clearGalleryStatusOverlays("))
        #expect(search.contains("navModel.clearGalleryStatusOverlays("))
        #expect(search.contains("SearchResultsRetention.keepsPreviousResults("))
    }

    private func source(_ path: String) throws -> String {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/\(path)"), encoding: .utf8)
    }

    private func section(in source: String, from start: String, to end: String) throws -> String {
        let afterStart = try #require(source.components(separatedBy: start).dropFirst().first)
        return try #require(afterStart.components(separatedBy: end).first)
    }
}
