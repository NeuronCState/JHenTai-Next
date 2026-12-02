import Foundation
import Testing
@testable import JHenTaiNativeUI

struct GalleryZoomNavigationTests {
    @Test("Gallery destinations use the namespace owned by their navigation stack on iOS")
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
    }

    @Test("Gallery rows, cards, and download details use the shared iOS zoom source")
    func gallerySourcesUseMatchingIDs() throws {
        let collection = try source("Views/NativeGalleryCollection.swift")
        #expect(collection.contains("GalleryRowCard(gallery: gallery, mode: mode)\n                            .galleryZoomSource(id: gallery.id, cornerRadius: mode.isFlat ? 0 : 16)"))
        #expect(collection.contains("GalleryGridCard(gallery: gallery)\n                                    .galleryZoomSource(id: gallery.id, cornerRadius: 18)"))
        let lan = try source("Features/Settings/NetworkAndLanViews.swift")
        #expect(lan.contains("GalleryGridCard(gallery: gallery)\n                                .galleryZoomSource(id: gallery.id, cornerRadius: 18)"))
        let downloads = try source("Views/DownloadsView.swift")
        #expect(downloads.contains("downloadedGalleryRow(item)\n                        .galleryZoomSource(id: item.id)"))

        let modifier = try source("Environment/GalleryZoomEnvironment.swift")
        let iosModifier = try #require(modifier.components(separatedBy: "#if os(iOS)").last?
            .components(separatedBy: "#endif").first)
        #expect(iosModifier.contains("@Environment(\\.galleryZoomNamespace)"))
        #expect(iosModifier.contains("if let zoomNamespace"))
        #expect(iosModifier.contains(".matchedTransitionSource(id: id, in: zoomNamespace)"))
    }

    @Test("Repeated gallery IDs are filtered without reordering cards")
    func uniqueSourceIDs() {
        let first = GalleryDTO(gid: 42, token: "first", galleryUrl: "", title: "First", category: "", coverUrl: "")
        let duplicate = GalleryDTO(gid: 42, token: "second", galleryUrl: "", title: "Duplicate", category: "", coverUrl: "")
        let second = GalleryDTO(gid: 12, token: "third", galleryUrl: "", title: "Second", category: "", coverUrl: "")
        #expect([first, second, duplicate, second].uniqueGalleries() == [first, second])
        #expect([duplicate, second, second].uniqueGalleries(excluding: [first.id]) == [second])
    }

    private func source(_ path: String) throws -> String {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/\(path)"), encoding: .utf8)
    }
}
