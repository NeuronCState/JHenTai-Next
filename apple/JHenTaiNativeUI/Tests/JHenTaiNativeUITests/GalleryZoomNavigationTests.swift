import Foundation
import Testing
@testable import JHenTaiNativeUI

struct GalleryZoomNavigationTests {
    @Test("Gallery destinations use the namespace owned by their navigation stack")
    func stackOwnsZoomNamespace() throws {
        let entry = try source("Views/JHenTaiNativeEntryView.swift")
        #expect(entry.contains("GalleryZoomNavigationStack(path: pathBinding(for: destination))"))
        let stack = try #require(entry.components(separatedBy: "private struct GalleryZoomNavigationStack").dropFirst().first)
        #expect(stack.contains("@Namespace private var galleryZoomNamespace"))
        #expect(stack.contains("NavigationStack(path: $path)"))
        #expect(stack.contains("content(galleryZoomNamespace)"))
        #expect(stack.contains(".environment(\\.galleryZoomNamespace, galleryZoomNamespace)"))

        let destination = try #require(entry.components(separatedBy: ".navigationDestination(for: GalleryDTO.self)").dropFirst().first?
            .components(separatedBy: "private func destinationRootContent").first)
        #expect(destination.contains("let detail = GalleryDetailView("))
        #expect(destination.contains("#if os(iOS)\n                detail.navigationTransition(.zoom(sourceID: gallery.id, in: galleryZoomNamespace))"))
        #expect(destination.contains("detail.navigationTransition(.automatic)"))
    }

    @Test("Reader presentation keeps a single back button and the split sidebar")
    func readerHidesHostBackAndKeepsSidebar() throws {
        let entry = try source("Views/JHenTaiNativeEntryView.swift")
        #expect(entry.contains(".navigationBarBackButtonHidden(hidesHostToolbar)"))
        #expect(entry.contains(".toolbar(hidesHostToolbar ? .hidden : .automatic)"))
        #expect(!entry.contains("toolbar(removing: .sidebarToggle)"))
        #expect(entry.contains("if !duo.layoutMode.usesSplitView"))
        #expect(entry.contains("readerOverlay"))
        let reader = try source("Features/Reader/ReaderView.swift")
        #expect(reader.contains("Image(systemName: \"chevron.backward\")"))
        let nav = try source("Views/JHenTaiNavigationModel.swift")
        #expect(nav.contains("closeReader()"))
        #expect(nav.contains("returnToReaderSourceList()"))
        #expect(entry.contains("navModel.returnToReaderSourceList()"))
    }

    @MainActor
    @Test("Revealing the sidebar returns to the list that opened the reader")
    func readerSidebarReturnsToSourceList() {
        let nav = JHenTaiNavigationModel()
        nav.selectSidebarDestination(.favorite)
        nav.openGallery(
            GalleryDTO(
                gid: 7,
                token: "fav",
                galleryUrl: "https://e-hentai.org/g/7/fav/",
                title: "Fav",
                category: "Misc",
                coverUrl: ""
            )
        )
        nav.openReader(ReaderLaunchRequest(source: .online, gid: 7, token: "fav", title: "Fav"))
        nav.returnToReaderSourceList()
        #expect(nav.activeReaderRequest == nil)
        #expect(nav.selectedDestination == .favorite)
        #expect(nav.mainSitePath.isEmpty)

        nav.selectSidebarDestination(.watched)
        nav.openGallery(
            GalleryDTO(
                gid: 8,
                token: "watch",
                galleryUrl: "https://e-hentai.org/g/8/watch/",
                title: "Watch",
                category: "Misc",
                coverUrl: ""
            )
        )
        nav.openReader(ReaderLaunchRequest(source: .online, gid: 8, token: "watch", title: "Watch"))
        nav.returnToReaderSourceList()
        #expect(nav.selectedDestination == .watched)
        #expect(nav.mainSitePath.isEmpty)
    }

    @Test("Gallery rows, cards, and download details use the shared zoom source")
    func gallerySourcesUseMatchingIDs() throws {
        let collection = try source("Views/NativeGalleryCollection.swift")
        #expect(collection.contains("GalleryRowCard(gallery: gallery, mode: mode)\n                            .galleryZoomSource(id: gallery.id, cornerRadius: mode.isFlat ? 0 : 16)"))
        #expect(collection.contains("mode.listColumnCount(availableWidth: availableWidth)"))
        #expect(collection.contains("GalleryGridCard(gallery: gallery)\n                                    .galleryZoomSource(id: gallery.id, cornerRadius: 18)"))
        let lan = try source("Features/Settings/NetworkAndLanViews.swift")
        #expect(lan.contains("GalleryGridCard(gallery: gallery)\n                                .galleryZoomSource(id: gallery.id, cornerRadius: 18)"))
        let downloads = try source("Views/DownloadsView.swift")
        #expect(downloads.contains("downloadedGalleryRow(item)"))
        #expect(downloads.contains(".galleryZoomSource(id: item.id)"))

        let modifier = try source("Environment/GalleryZoomEnvironment.swift")
        #expect(modifier.contains("@Environment(\\.galleryZoomNamespace)"))
        #expect(modifier.contains("if let zoomNamespace"))
        #expect(modifier.contains(".matchedTransitionSource(id: id, in: zoomNamespace)"))
        #expect(!modifier.contains("#if os(iOS)"))
        // Matched geometry cannot cross a navigation push.
        #expect(!modifier.contains("matchedGeometryEffect"))
        #expect(modifier.contains("GalleryCoverEntrance"))
    }

    @Test("Repeated gallery IDs are filtered without reordering cards")
    func uniqueSourceIDs() {
        let first = GalleryDTO(gid: 42, token: "first", galleryUrl: "", title: "First", category: "", coverUrl: "")
        let duplicate = GalleryDTO(gid: 42, token: "second", galleryUrl: "", title: "Duplicate", category: "", coverUrl: "")
        let second = GalleryDTO(gid: 12, token: "third", galleryUrl: "", title: "Second", category: "", coverUrl: "")
        #expect([first, second, duplicate, second].uniqueGalleries() == [first, second])
        #expect([duplicate, second, second].uniqueGalleries(excluding: [first.id]) == [second])
    }

    @MainActor
    @Test("Sidebar selection resets split detail stack ID on switch and re-select")
    func splitDetailStackIDResetsOnSelection() throws {
        let nav = JHenTaiNavigationModel()
        nav.selectSidebarDestination(.settings)
        let settingsID = nav.splitDetailStackID

        nav.selectSidebarDestination(.settings)
        let reselectedSettingsID = nav.splitDetailStackID
        #expect(reselectedSettingsID != settingsID)

        nav.selectSidebarDestination(.downloads)
        let downloadsID = nav.splitDetailStackID
        #expect(downloadsID != reselectedSettingsID)

        let entry = try source("Views/JHenTaiNativeEntryView.swift")
        let macHost = try #require(
            entry.components(separatedBy: "private func macDetailHost(").dropFirst().first?
                .components(separatedBy: "private func destinationStack(").first
        )
        #expect(macHost.contains("NavigationStack {"))
        #expect(macHost.contains(".id(navModel.splitDetailStackID)"))
        #expect(!macHost.contains("NavigationStack(path:"))
    }

    private func source(_ path: String) throws -> String {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/\(path)"), encoding: .utf8)
    }
}
