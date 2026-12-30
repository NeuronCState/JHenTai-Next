import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
@testable import JHenTaiNativeUI

@Suite("Reader and Downloads regressions")
struct ReaderDownloadsRegressionTests {
    @Test("Final-page bookmark jumps have no forward prefetch")
    func finalPageBookmarkJump() throws {
        let target = try #require(ReaderBookmarkNavigation.targetPage(31, totalPages: 32))
        #expect(ReaderBookmarkNavigation.forwardPrefetchPages(after: target, totalPages: 32).isEmpty)
        #expect(ReaderBookmarkNavigation.forwardPrefetchPages(after: 29, totalPages: 32) == [30, 31])
    }

    @Test("LAN pages load outward from the page being read")
    func outwardPageOrder() {
        #expect(ReaderBookmarkNavigation.outwardPages(around: 5, totalPages: 20, radius: 3) == [5, 6, 4, 7, 3, 8, 2])
        #expect(ReaderBookmarkNavigation.outwardPages(around: 0, totalPages: 3, radius: 3) == [0, 1, 2])
        #expect(ReaderBookmarkNavigation.outwardPages(around: 19, totalPages: 20, radius: 2) == [19, 18, 17])
        #expect(ReaderBookmarkNavigation.outwardPages(around: 3, totalPages: 3, radius: 2).isEmpty)
    }

    @Test("LAN previews follow a jump and widen once the near pages are there")
    func nextLanThumbnailBatch() {
        let first = ReaderBookmarkNavigation.nextLanThumbnails(around: 50, totalPages: 200) { _ in false }
        #expect(first == [50, 51, 49, 52])
        let far = ReaderBookmarkNavigation.nextLanThumbnails(around: 50, totalPages: 200) { abs($0 - 50) <= 10 }
        #expect(far.count == 10 && far.prefix(2) == [61, 39])
        #expect(ReaderBookmarkNavigation.nextLanThumbnails(around: 1, totalPages: 3) { _ in true }.isEmpty)
    }

    @Test("In-memory previews outlive a cache purge but not their reader session")
    func lanThumbnailMemory() async throws {
        let context = try #require(CGContext(data: nil, width: 8, height: 12, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bitmap = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, bitmap, nil)
        #expect(CGImageDestinationFinalize(destination))
        let loader = NativeImageLoader(transport: MockBridgeTransport(), thumbnailDirectory: nil)
        let key = "mem://reader/s1/4/thumb"
        await loader.storeMemoryThumbnail(data as Data, forKey: key)
        await loader.clearCache()
        #expect(await loader.loadImage(url: nil, localPath: key, maxPixelSize: 220) != nil)
        await loader.clearCache()
        await loader.removeMemoryImageBytes(prefix: "mem://reader/s1/")
        #expect(await loader.loadImage(url: nil, localPath: key, maxPixelSize: 220) == nil)
    }

    @Test("One-page galleries open a bookmark without a forward range")
    func singlePageBookmarkJump() throws {
        let target = try #require(ReaderBookmarkNavigation.targetPage(0, totalPages: 1))
        #expect(ReaderBookmarkNavigation.forwardPrefetchPages(after: target, totalPages: 1).isEmpty)
    }

    @Test("A newer Downloads request and authorization changes invalidate the old generation")
    func downloadsGenerations() {
        var lan = DownloadsRequestGeneration()
        var bookmarks = DownloadsRequestGeneration()
        let old = lan.begin()
        let bookmarkRequest = bookmarks.begin()
        let latest = lan.begin()
        #expect(!lan.accepts(old) && lan.accepts(latest))
        _ = lan.begin()
        #expect(!lan.accepts(latest) && bookmarks.accepts(bookmarkRequest))
    }

    @MainActor
    @Test("A download summary clears progress for completed and removed galleries")
    func completedDownloadDropsStaleProgress() {
        let client = JHenTaiBridgeClient(transport: MockBridgeTransport())
        func sendProgress(for gid: Int) {
            client.handle(event: .downloadProgress(DownloadProgressEvent(
                kind: "gallery", gid: gid, status: "downloading",
                downloadedCount: 1, totalCount: 2, speed: "1 B/s", progress: 0.5
            )))
        }
        func gallery(gid: Int, status: String) -> DownloadedGalleryDTO {
            DownloadedGalleryDTO(gid: gid, token: "token", title: "Gallery", category: "Manga",
                                 pageCount: 2, downloadedCount: 2, status: status, group: "default",
                                 coverUrl: "", coverPath: nil, insertTime: "", speed: nil)
        }
        [1, 2, 3].forEach(sendProgress)
        client.reconcileDownloadProgress(with: DownloadSummaryDTO(
            galleries: [gallery(gid: 1, status: "downloaded"), gallery(gid: 2, status: "downloading")],
            archives: [], localGalleries: [], groups: []
        ))
        #expect(client.downloadProgress["gallery:1"] == nil)
        #expect(client.downloadProgress["gallery:3"] == nil)
        #expect(client.liveDownloadProgress(kind: "gallery", gid: 2, summaryStatus: "downloading")?.progress == 0.5)

        sendProgress(for: 1)
        #expect(client.liveDownloadProgress(kind: "gallery", gid: 1, summaryStatus: "downloaded") == nil)
    }

    @Test("DownloadSummaryDTO decodes both with and without cachedGalleries")
    func downloadSummaryDecodesCachedGalleries() throws {
        let withoutCached = Data("""
        {
          "galleries": [],
          "archives": [],
          "localGalleries": [],
          "groups": ["default"]
        }
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(DownloadSummaryDTO.self, from: withoutCached)
        #expect(decodedLegacy.cachedGalleries == nil)
        #expect(decodedLegacy.groups == ["default"])

        let withCached = Data("""
        {
          "galleries": [],
          "archives": [],
          "localGalleries": [],
          "cachedGalleries": [
            {
              "gid": 12345,
              "token": "tok",
              "title": "Cached Title",
              "galleryUrl": "https://e-hentai.org/g/12345/tok/",
              "category": "Manga",
              "pageCount": 10,
              "cachedCount": 6,
              "isComplete": false,
              "source": "local",
              "daysLeft": 5,
              "expired": false
            }
          ],
          "groups": []
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(DownloadSummaryDTO.self, from: withCached)
        let cached = try #require(decoded.cachedGalleries?.first)
        #expect(cached.gid == 12345)
        #expect(cached.cachedCount == 6)
        #expect(cached.pageCount == 10)
        #expect(cached.source == "local")
        #expect(cached.daysLeft == 5)
    }

    @Test("A new search generation rejects both a previous search and its pagination")
    func searchGenerations() {
        var requests = SearchRequestGeneration()
        let oldSearch = requests.begin()
        let oldPagination = requests.current
        let toggled = requests.begin()
        #expect(!requests.accepts(oldSearch))
        #expect(!requests.accepts(oldPagination))
        #expect(requests.accepts(toggled))
        let newSearch = requests.begin()
        #expect(requests.current == newSearch && !requests.accepts(toggled))
    }

    @available(iOS 26.0, macOS 26.0, *)
    @MainActor
    @Test("Translation blocks occupy the fitted image rectangle and stay inside its edges")
    func fittedTranslationBounds() {
        let rect = ZoomableReaderPageView.aspectFitRect(imageSize: CGSize(width: 100, height: 200),
                                                       in: CGSize(width: 400, height: 400))
        #expect(rect == CGRect(x: 100, y: 0, width: 200, height: 400))
        let leadingRect = ZoomableReaderPageView.aspectFitRect(
            imageSize: CGSize(width: 100, height: 200),
            in: CGSize(width: 400, height: 400),
            horizontalAlignment: .leading
        )
        #expect(leadingRect == CGRect(x: 0, y: 0, width: 200, height: 400))
        let trailingRect = ZoomableReaderPageView.aspectFitRect(
            imageSize: CGSize(width: 100, height: 200),
            in: CGSize(width: 400, height: 400),
            horizontalAlignment: .trailing
        )
        #expect(trailingRect == CGRect(x: 200, y: 0, width: 200, height: 400))
        #expect(trailingRect.maxX == 400)
        let block = TranslatedTextBlockDTO(x: 0.75, y: 0.25, width: 0.5, height: 0.5, text: "Text")
        #expect(ZoomableReaderPageView.blockRect(block, in: rect) == CGRect(x: 250, y: 100, width: 50, height: 200))
        #expect(JHL10n.translationStatusKey("ENGINE_NOT_READY") == "translationNeedsModel")
        for code in ["TRANSLATION_NOT_INSTALLED", "TRANSLATOR_NOT_CONFIGURED", "OCR_TIMEOUT", "INPAINT_FALLBACK", "HOST_TRANSLATION_FAILED", "HOST_TRANSLATION_NOT_READY"] {
            let key = JHL10n.translationStatusKey(code)
            for locale in ["zh_CN", "zh_TW", "en_US"] {
                #expect(JHL10n(locale: locale).t(key) != key)
            }
        }
        #expect(ImageTranslationSettingsView.contextBatchSizes.map(\.name) == ["one", "two", "four", "eight"])
    }

    @MainActor
    @Test("Opening a LAN gallery carries its authenticated source ID")
    func lanLaunchIdentity() async throws {
        let transport = MockBridgeTransport()
        transport.register(method: "reader.openSession") { args in
            #expect(args?["source"] as? String == "lan")
            #expect(args?["sourceDeviceId"] as? String == "peer-id")
            throw NativeBridgeError.remoteError(code: "LAN_GALLERY_UNAVAILABLE", message: "")
        }
        let client = JHenTaiBridgeClient(transport: transport)
        let request = ReaderLaunchRequest(source: .lan, sourceDeviceId: "peer-id", title: "Gallery")
        do {
            _ = try await client.openReaderSession(request: request)
            Issue.record("Expected mock to end the open request")
        } catch {
            #expect(transport.invocationCount(for: "reader.openSession") == 1)
        }
    }

    @MainActor
    @Test("Deleting in the Reader invokes only the remove RPC")
    func removeBookmarkRPC() async throws {
        let transport = MockBridgeTransport()
        transport.register(method: "reader.removeBookmark") { args in
            #expect(args?["sessionId"] as? String == "reader")
            #expect(args?["pageIndex"] as? Int == 3)
            return ["pageIndex": 3, "bookmarked": false, "bookmarks": [1]]
        }
        let client = JHenTaiBridgeClient(transport: transport)
        for _ in 0..<2 {
            let removed = try await client.removeReaderBookmark(sessionId: "reader", pageIndex: 3)
            #expect(!removed.bookmarked && removed.bookmarks == [1])
        }
        #expect(transport.invocationCount(for: "reader.toggleBookmark") == 0)
    }

    @Test("Repaired rasters toggle to the original and embedded text is drawn once")
    func repairedImagePresentation() {
        let repaired = ReaderPageImageDTO(pageIndex: 3, filePath: "/original.jpg", isTranslated: true,
                                         translatedImagePath: "/repair.png", translationImageEmbedded: false)
        #expect(repaired.displayPath(showTranslation: true) == "/repair.png")
        #expect(repaired.displayPath(showTranslation: false) == "/original.jpg")
        #expect(repaired.showsTranslationBlocks(showTranslation: true, decodedPath: "/repair.png"))
        let embedded = ReaderPageImageDTO(pageIndex: 3, filePath: "/original.jpg", isTranslated: true,
                                          translatedImagePath: "/rendered.png", translationImageEmbedded: true)
        #expect(!embedded.showsTranslationBlocks(showTranslation: true, decodedPath: "/rendered.png"))
        #expect(embedded.showsTranslationBlocks(showTranslation: true, decodedPath: "/original.jpg"))
        #expect(!embedded.originalImage.isTranslated && embedded.originalImage.translatedImagePath == nil)
    }

    @Test("A decoded image is available synchronously until the cache is cleared", arguments: [220, 900])
    func synchronousImageCache(maxPixelSize: Int) async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: path) }
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(path as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))

        let loader = NativeImageLoader(transport: MockBridgeTransport(), thumbnailDirectory: nil)
        #expect(loader.cachedImage(url: nil, localPath: path.path, maxPixelSize: maxPixelSize) == nil)
        let loaded = await loader.loadImage(url: nil, localPath: path.path, maxPixelSize: maxPixelSize)
        let decoded = try #require(loaded)
        #expect(loader.cachedImage(url: nil, localPath: path.path, maxPixelSize: maxPixelSize) === decoded)
        await loader.clearCache()
        #expect(loader.cachedImage(url: nil, localPath: path.path, maxPixelSize: maxPixelSize) == nil)
    }

    @Test("Bookmark progress maps valid pages to the full slider track and clamps invalid pages")
    func bookmarkProgress() {
        #expect(ReaderBookmarkNavigation.normalizedProgress(for: 0, totalPages: 101) == 0)
        #expect(ReaderBookmarkNavigation.normalizedProgress(for: 25, totalPages: 101) == 0.25)
        #expect(ReaderBookmarkNavigation.normalizedProgress(for: 100, totalPages: 101) == 1)
        #expect(ReaderBookmarkNavigation.normalizedProgress(for: -1, totalPages: 101) == 0)
        #expect(ReaderBookmarkNavigation.normalizedProgress(for: 101, totalPages: 101) == 1)
        #expect(ReaderBookmarkNavigation.normalizedProgress(for: 0, totalPages: 1) == 0)
        #expect(ReaderBookmarkNavigation.normalizedProgress(for: 0, totalPages: 0) == 0)
    }

    @Test("Thumbnail source uses a loaded page, then an entry path, then a remote sprite")
    func thumbnailSourcePriority() {
        let sprite = ThumbnailDTO(href: "page", thumbUrl: "sprite", isLarge: false,
                                  thumbWidth: 100, thumbHeight: 150, offset: 75)
        let local = ReaderThumbnailDTO(pageIndex: 4, localPath: "/downloaded.png", thumbnail: sprite)
        let remote = ReaderThumbnailDTO(pageIndex: 4, localPath: nil, thumbnail: sprite)

        let loaded = ReaderThumbnailSource(loadedFilePath: "/loaded.png", entry: local, fallback: sprite)
        #expect(loaded.localPath == "/loaded.png" && loaded.url == nil && loaded.spriteCropRect == nil)
        let downloaded = ReaderThumbnailSource(loadedFilePath: nil, entry: local, fallback: sprite)
        #expect(downloaded.localPath == "/downloaded.png" && downloaded.url == nil && downloaded.spriteCropRect == nil)

        let source = ReaderThumbnailSource(loadedFilePath: nil, entry: remote, fallback: nil)
        #expect(source.localPath == nil && source.url == "sprite")
        #expect(source.spriteCropRect == CGRect(x: 75, y: 0, width: 100, height: 150))
        #expect(ReaderThumbnailSource(loadedFilePath: nil, entry: nil, fallback: sprite) == source)
    }

    @Test("Clearing the cache invalidates a resolution already in flight")
    func thumbnailClearInvalidatesPendingRequest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = directory.appendingPathComponent("source.png")
        let derivatives = directory.appendingPathComponent("thumbnails")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(source as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))

        let transport = PendingImageTransport()
        let loader = NativeImageLoader(transport: transport, thumbnailDirectory: derivatives)
        async let pending = loader.loadImage(url: "sheet", maxPixelSize: 220)
        await transport.waitForResolution()
        await loader.clearCache()
        await transport.finish(path: source.path)
        let stale = await pending
        #expect(stale == nil)
        #expect(!FileManager.default.fileExists(atPath: derivatives.path))
        #expect(loader.cachedImage(url: "sheet", localPath: nil, maxPixelSize: 220, spriteCropRect: nil) == nil)
    }

    @Test("Image cache clear removes derivatives and pruning enforces age and byte limits")
    func thumbnailDiskMaintenance() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        for (name, age) in [("new", 0.0), ("earlier", 30.0), ("expired", 32 * 86400.0)] {
            let url = directory.appendingPathComponent(name + ".png")
            try Data(repeating: 1, count: 10).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        NativeImageLoader.pruneThumbnails(in: directory, now: now, byteLimit: 10)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["new.png"])
        let loader = NativeImageLoader(transport: MockBridgeTransport(), thumbnailDirectory: directory)
        await loader.clearCache()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("Sprite keys distinguish source, fractional crop coordinates, and decode size")
    func thumbnailCacheKeys() {
        let rect = CGRect(x: 10.1, y: 0, width: 100, height: 150)
        let key = NativeImageLoader.cacheKey(source: "sprite", spriteRect: rect, maxPixelSize: 220)
        #expect(key == NativeImageLoader.cacheKey(source: "sprite", spriteRect: rect, maxPixelSize: 220))
        #expect(key != NativeImageLoader.cacheKey(source: "sprite", spriteRect: rect, maxPixelSize: 100))
        #expect(key != NativeImageLoader.cacheKey(source: "sprite", spriteRect: rect.offsetBy(dx: 0.1, dy: 0), maxPixelSize: 220))
        #expect(key != NativeImageLoader.cacheKey(source: "another", spriteRect: rect, maxPixelSize: 220))
    }

    @Test("Cropped sprites are cached directly; resolution is shared across crops")
    func croppedSpriteCache() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: path) }
        let context = try #require(CGContext(data: nil, width: 600, height: 300, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 300, y: 0, width: 300, height: 300))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(path as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let transport = MockBridgeTransport()
        transport.register(method: "image.resolveImagePath") { _ in ["filePath": path.path, "cached": true] }
        let loader = NativeImageLoader(transport: transport)
        let crop = CGRect(x: 0, y: 0, width: 300, height: 300)
        async let a = loader.loadImage(url: "sprite", maxPixelSize: 220, spriteCropRect: crop)
        async let b = loader.loadImage(url: "sprite", maxPixelSize: 220, spriteCropRect: crop.offsetBy(dx: 300, dy: 0))
        let (first, other) = await (a, b)
        let repeated = await loader.loadImage(url: "sprite", maxPixelSize: 220, spriteCropRect: crop)
        #expect(first === repeated)
        #expect(first?.width == 220 && other?.height == 220)
        #expect(loader.cachedImage(url: "sprite", localPath: nil, maxPixelSize: 220, spriteCropRect: crop) === first)
        #expect(transport.invocationCount(for: "image.resolveImagePath") == 1)
        let smaller = await loader.loadImage(url: "sprite", galleryId: 99, pageIndex: 0, maxPixelSize: 110, spriteCropRect: crop)
        #expect(transport.invocationCount(for: "image.resolveImagePath") == 1)
        _ = await loader.loadImage(url: "sprite", galleryId: 99, pageIndex: 0)
        #expect(transport.invocationCount(for: "image.resolveImagePath") == 2)
        #expect(smaller?.width == 110)
        #expect(NativeImageLoader.decodeImage(atPath: path.path, maxPixelSize: 220, cropRect: CGRect(x: 999, y: 0, width: 5, height: 5)) == nil)
    }

    @Test("Bookmarked gallery DTO decodes every source and launches at the chosen exact page")
    func bookmarkGalleryDecodingAndJump() throws {
        for source in ReaderSourceKind.allTestSources {
            let response = try BridgeBox(["galleries": [[
                "galleryKey": "gid:12", "title": "Book", "gid": 12, "token": "abcdef1234",
                "localPath": "/book", "coverPath": "/cover.png", "source": source.rawValue,
                "pageCount": 90, "pageIndices": [11, 44], "latestPageIndex": 44, "updatedAt": "2026-12-02T00:00:00Z"
            ]]]).decode(BookmarkGalleriesResponse.self)
            let gallery = try #require(response.galleries.first)
            #expect(gallery.coverPath == "/cover.png")
            #expect(gallery.launchRequest()?.initialIndex == 44)
            #expect(gallery.launchRequest(pageIndex: 0)?.initialIndex == 0)
            #expect(gallery.launchRequest(pageIndex: 11)?.source == source)
        }
        #expect(ReaderBookmarkNavigation.sortedPages([44, 11, -1, 100], totalPages: 90) == [11, 44])
        #expect(ReaderBookmarkNavigation.targetPage(44, totalPages: 90) == 44)
        #expect(ReaderBookmarkNavigation.targetPage(90, totalPages: 90) == nil)
        for rtl in [true, false] {
            let spreads = ReaderSpreadLayout.computeSpreads(totalPages: 90, displayFirstPageAlone: true, isRTL: rtl)
            let index = ReaderSpreadLayout.spreadIndex(forPage: 44, in: spreads)
            #expect(spreads[index].contains(44))
        }
    }

    @Test("Phone fold/unfold always keeps tab shell; source tree has no geometry-dependent root replacement")
    func duoFoldIdentityAndLayout() throws {
        for width in [393.0, 900.0, 393.0, 900.0] {
            for leading in [0.0, 44.0] {
                let metrics = DuoLayoutMetrics.evaluate(viewportSize: CGSize(width: width, height: 852),
                    safeAreaTop: leading > 0 ? 0 : 59, safeAreaBottom: 34,
                    safeAreaLeading: leading, safeAreaTrailing: 0,
                    isCompactHorizontalSizeClass: width < 680, isPhoneIdiom: true)
                #expect(!metrics.layoutMode.usesSplitView)
                #expect(ContentShiftDrawerMetrics.clampedOffset(baseOpen: false, translationX: 0, drawerWidth: 300) == 0)
            }
        }
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = package.appendingPathComponent("Sources/JHenTaiNativeUI")
        let root = try String(contentsOf: sources.appendingPathComponent("Views/JHenTaiNativeEntryView.swift"), encoding: .utf8)
        let shell = try #require(root.components(separatedBy: "private var compactTabShell: some View {").last?.components(separatedBy: "private func coreTabView").first)
        #expect(shell.contains("coreTabView(wrapMainSiteInDrawer: true)"))
        #expect(!shell.contains("if "))
        let reader = try String(contentsOf: sources.appendingPathComponent("Features/Reader/ReaderView.swift"), encoding: .utf8)
        let canvas = try #require(reader.components(separatedBy: "private var readerCanvas: some View {").last?.components(separatedBy: "private var horizontalCanvas").first)
        #expect(canvas.contains("case .doublePageLTR, .doublePageRTL, .horizontalLTR, .horizontalRTL:"))
        #expect(reader.contains("@State private var zoomController = ReaderViewportZoomController()"))
        #expect(reader.contains("ReaderViewportZoomContainer("))
        let pageView = try String(contentsOf: sources.appendingPathComponent("Features/Reader/ZoomableReaderPageView.swift"), encoding: .utf8)
        #expect(pageView.contains("@Binding private var transform: ReaderPageTransform"))
    }

    @Test("New labels are translated in all supported languages")
    func localizedLabels() {
        for locale in ["zh_CN", "zh_TW", "en_US"] {
            let l10n = JHL10n(locale: locale)
            for key in ["bookmarks", "bookBookmarks", "bookmarkPage", "bookmarkCount", "noBookmarks", "bookmarkUnavailable", "localDeviceGalleries", "lanSharedGalleries", "lanNoConnectedPeers", "lanNoSharedGalleries"] {
                #expect(l10n.t(key) != key)
            }
            #expect(l10n.pageLabel(11).contains("12"))
            #expect(l10n.bookBookmarks(3).contains("3"))
        }
    }

    @Test("Continuous visible page resolver tracks dominant page and does not flip on peeking neighbors")
    func continuousVisiblePageAlignment() {
        let viewportLength: CGFloat = 800
        let peeking: [Int: CGRect] = [
            0: CGRect(x: 0, y: -300, width: 400, height: 1000),
            1: CGRect(x: 0, y: 700, width: 400, height: 1000),
        ]
        #expect(
            ReaderVisiblePageResolver.dominantPage(
                frames: peeking,
                viewportLength: viewportLength,
                isVertical: true
            ) == 0
        )

        let crossedCenter: [Int: CGRect] = [
            0: CGRect(x: 0, y: -610, width: 400, height: 1000),
            1: CGRect(x: 0, y: 390, width: 400, height: 1000),
        ]
        #expect(
            ReaderVisiblePageResolver.dominantPage(
                frames: crossedCenter,
                viewportLength: viewportLength,
                isVertical: true
            ) == 1
        )

        let scrolledBackUp: [Int: CGRect] = [
            0: CGRect(x: 0, y: -200, width: 400, height: 1000),
            1: CGRect(x: 0, y: 800, width: 400, height: 1000),
        ]
        #expect(
            ReaderVisiblePageResolver.dominantPage(
                frames: scrolledBackUp,
                viewportLength: viewportLength,
                isVertical: true
            ) == 0
        )

        let shortStartEnd: [Int: CGRect] = [
            0: CGRect(x: 0, y: 0, width: 400, height: 250),
            1: CGRect(x: 0, y: 250, width: 400, height: 1000),
        ]
        #expect(
            ReaderVisiblePageResolver.dominantPage(
                frames: shortStartEnd,
                viewportLength: viewportLength,
                isVertical: true,
                isAtStart: true
            ) == 0
        )

        let shortTrailing: [Int: CGRect] = [
            8: CGRect(x: 0, y: -350, width: 400, height: 900),
            9: CGRect(x: 0, y: 550, width: 400, height: 250),
        ]
        #expect(
            ReaderVisiblePageResolver.dominantPage(
                frames: shortTrailing,
                viewportLength: viewportLength,
                isVertical: true,
                isAtEnd: true
            ) == 9
        )

        let horizontalFrames: [Int: CGRect] = [
            2: CGRect(x: -550, y: 0, width: 700, height: 800),
            3: CGRect(x: 150, y: 0, width: 700, height: 800),
        ]
        #expect(
            ReaderVisiblePageResolver.dominantPage(
                frames: horizontalFrames,
                viewportLength: 800,
                isVertical: false
            ) == 3
        )
    }

    @Test("Visible action pages and translation batch targets cover single, double spread, and gallery end")
    func translationTargetsIncludeVisiblePages() {
        let singleVisible = ReaderVisiblePageResolver.visiblePages(
            currentPage: 3,
            mode: .vertical,
            totalPages: 10,
            displayFirstPageAlone: true
        )
        #expect(singleVisible == [3])
        #expect(
            ReaderVisiblePageResolver.translationTargets(
                visiblePages: singleVisible,
                totalPages: 10,
                batchCount: 3
            ) == [3, 4, 5]
        )

        let spreadVisible = ReaderVisiblePageResolver.visiblePages(
            currentPage: 2,
            mode: .doublePageLTR,
            totalPages: 10,
            displayFirstPageAlone: true
        )
        #expect(spreadVisible == [1, 2])
        #expect(
            ReaderVisiblePageResolver.translationTargets(
                visiblePages: spreadVisible,
                totalPages: 10,
                batchCount: 1
            ) == [1, 2]
        )
        #expect(
            ReaderVisiblePageResolver.translationTargets(
                visiblePages: spreadVisible,
                totalPages: 10,
                batchCount: 3
            ) == [1, 2, 3]
        )

        #expect(
            ReaderVisiblePageResolver.translationTargets(
                visiblePages: [9],
                totalPages: 10,
                batchCount: 5
            ) == [9]
        )

        // Pages 1–5 (indices 0..4) already translated; triggering at page 4 (index 3)
        // with batchCount=5 skips pages 4–5 and translates pages 6–8 (indices 5..7).
        #expect(
            ReaderVisiblePageResolver.translationTargets(
                visiblePages: [3],
                totalPages: 12,
                batchCount: 5,
                alreadyTranslated: [0, 1, 2, 3, 4]
            ) == [5, 6, 7]
        )
    }

    @Test("Pagination trigger fires within threshold and respects loading, hasMore, and errors")
    func paginationTriggerThresholdAndGuards() {
        #expect(
            !NativePaginationTrigger.shouldAutoLoadMore(
                visibleIndex: 18,
                totalCount: 25,
                hasMore: true,
                isLoading: false,
                threshold: 6
            )
        )
        #expect(
            NativePaginationTrigger.shouldAutoLoadMore(
                visibleIndex: 19,
                totalCount: 25,
                hasMore: true,
                isLoading: false,
                threshold: 6
            )
        )
        #expect(
            NativePaginationTrigger.shouldAutoLoadMore(
                visibleIndex: 24,
                totalCount: 25,
                hasMore: true,
                isLoading: false,
                threshold: 6
            )
        )
        #expect(
            !NativePaginationTrigger.shouldAutoLoadMore(
                visibleIndex: 24,
                totalCount: 25,
                hasMore: false,
                isLoading: false,
                threshold: 6
            )
        )
        #expect(
            !NativePaginationTrigger.shouldAutoLoadMore(
                visibleIndex: 24,
                totalCount: 25,
                hasMore: true,
                isLoading: true,
                threshold: 6
            )
        )
        #expect(
            !NativePaginationTrigger.shouldAutoLoadMore(
                visibleIndex: 24,
                totalCount: 25,
                hasMore: true,
                isLoading: false,
                hasError: true,
                threshold: 6
            )
        )
        #expect(
            !NativePaginationTrigger.shouldAutoLoadMore(
                visibleIndex: 0,
                totalCount: 0,
                hasMore: true,
                isLoading: false,
                threshold: 6
            )
        )
        #expect(
            !NativePaginationTrigger.shouldAutoLoadMore(
                visibleIndex: -1,
                totalCount: 10,
                hasMore: true,
                isLoading: false,
                threshold: 6
            )
        )
        #expect(
            NativePaginationTrigger.shouldAutoLoadMore(
                visibleIndex: 0,
                totalCount: 3,
                hasMore: true,
                isLoading: false,
                threshold: 6
            )
        )
    }

    @Test("StartDownloadResponse decodes with and without alreadyExists")
    func startDownloadResponseDecoding() throws {
        let legacyData = Data(#"{"started":true,"gid":42,"group":"default"}"#.utf8)
        let legacy = try JSONDecoder().decode(StartDownloadResponse.self, from: legacyData)
        #expect(legacy.started)
        #expect(legacy.gid == 42)
        #expect(legacy.group == "default")
        #expect(legacy.alreadyExists == nil)

        let existingData = Data(#"{"started":false,"gid":42,"group":"fav","alreadyExists":true}"#.utf8)
        let existing = try JSONDecoder().decode(StartDownloadResponse.self, from: existingData)
        #expect(!existing.started)
        #expect(existing.alreadyExists == true)
        #expect(existing.group == "fav")
    }

    @Test("Detail action, pagination, and auth error labels are localized")
    func detailAndPaginationLocalizedLabels() {
        for locale in ["zh_CN", "zh_TW", "en_US"] {
            let l10n = JHL10n(locale: locale)
            for key in [
                "archive",
                "loadingMoreThumbnails",
                "loginRequired",
                "archiveBotNotConfigured",
                "alreadyInDownloads",
                "inpaintingDetector",
                "inpaintingDetectorCtd",
                "inpaintingDetectorPpocrDet",
                "inpaintingDetectorPpocrDetHint",
            ] {
                #expect(l10n.t(key) != key)
            }
        }
    }

    @Test("Detail hit-testing, separated actions, auto-pagination, and reader alignment source contracts")
    func nativeUiRegressionSourceContracts() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = package.appendingPathComponent("Sources/JHenTaiNativeUI")

        let imageLoader = try String(contentsOf: sources.appendingPathComponent("Image/NativeImageLoader.swift"), encoding: .utf8)
        #expect(imageLoader.contains(".clipped()\n            .contentShape(Rectangle())"))

        let detailView = try String(contentsOf: sources.appendingPathComponent("Views/GalleryDetailView.swift"), encoding: .utf8)
        #expect(detailView.contains(".sheet(item: $activeSheet.gated(by: client.isLocked))"))
        #expect(!detailView.contains(".confirmationDialog("))
        #expect(detailView.contains(#".accessibilityLabel(client.t("download"))"#))
        #expect(detailView.contains(#".accessibilityLabel(client.t("archive"))"#))
        #expect(!detailView.contains(#"client.t("loadMoreThumbnails")"#))

        let readerView = try String(contentsOf: sources.appendingPathComponent("Features/Reader/ReaderView.swift"), encoding: .utf8)
        #expect(readerView.contains(".onScrollGeometryChange"))
        #expect(readerView.contains("ReaderVisiblePageResolver"))
        #expect(readerView.contains("reconcileContinuousCurrentPage()"))
        #expect(!readerView.contains("lastAppearedVerticalPage"))
    }

    @Test("Gallery text auto-translation decodes bootstrap flag, caches results, and skips RPC when disabled")
    @MainActor
    func galleryTextAutoTranslationCachingAndGuard() async throws {
        let disabledTransport = MockBridgeTransport()
        let disabledClient = JHenTaiBridgeClient(
            transport: disabledTransport,
            initialBootstrap: NativeBootstrapState(ready: true, autoTranslateGalleryText: false)
        )
        #expect(!disabledClient.isGalleryTextAutoTranslateEnabled)
        let unchanged = await disabledClient.translateGalleryText("テストタイトル")
        #expect(unchanged == "テストタイトル")
        #expect(disabledTransport.invocationCount(for: "ai.translateGalleryText") == 0)

        let enabledTransport = MockBridgeTransport()
        enabledTransport.register(method: "ai.translateGalleryText") { args in
            let source = args?["text"] as? String ?? ""
            return ["text": source, "translated": "测试标题", "enabled": true]
        }
        let client = JHenTaiBridgeClient(
            transport: enabledTransport,
            initialBootstrap: NativeBootstrapState(ready: true, autoTranslateGalleryText: true)
        )
        #expect(client.isGalleryTextAutoTranslateEnabled)

        let first = await client.translateGalleryText("テストタイトル")
        #expect(first == "测试标题")
        #expect(client.galleryTextTranslations["テストタイトル"] == "测试标题")
        #expect(enabledTransport.invocationCount(for: "ai.translateGalleryText") == 1)

        let second = await client.translateGalleryText("テストタイトル")
        #expect(second == "测试标题")
        #expect(enabledTransport.invocationCount(for: "ai.translateGalleryText") == 1)

        client.updateAutoTranslateGalleryTextEnabled(false)
        #expect(!client.isGalleryTextAutoTranslateEnabled)
        #expect(client.galleryTextTranslations.isEmpty)
    }

    @MainActor
    @Test("translateGalleryText deduplicates concurrent calls and avoids objectWillChange broadcasts")
    func translateGalleryTextDeduplicatesWithoutRedrawStorm() async {
        let transport = DelayedTranslateTransport()
        let client = JHenTaiBridgeClient(
            transport: transport,
            initialBootstrap: NativeBootstrapState(ready: true, autoTranslateGalleryText: true)
        )
        var changeEvents = 0
        let cancellable = client.objectWillChange.sink { _ in
            changeEvents += 1
        }
        defer { cancellable.cancel() }

        async let a = client.translateGalleryText("同じタイトル")
        async let b = client.translateGalleryText("同じタイトル")
        let (ra, rb) = await (a, b)

        let calls = await transport.callCount
        #expect(ra == "译:同じタイトル")
        #expect(rb == "译:同じタイトル")
        #expect(calls == 1)
        #expect(changeEvents == 0)
    }

    @Test("NativeImageLoader bounds concurrent image.resolveImagePath RPCs to 6")
    func nativeImageLoaderBoundsBridgeResolveConcurrency() async {
        let transport = ConcurrencyCountingImageTransport()
        let loader = NativeImageLoader(transport: transport, thumbnailDirectory: nil, retryDelayNanoseconds: 0)

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask {
                    _ = await loader.loadImage(
                        url: "https://example.test/img_\(i).jpg",
                        maxPixelSize: 220
                    )
                }
            }
        }

        let peak = await transport.peakConcurrent
        let total = await transport.totalCalls
        // 20 initial resolves + 20 automatic forceRefresh retries on empty path.
        #expect(total == 40)
        #expect(peak <= 6)
    }

    @Test("HistoryTimelineGrouping.parseReadTime fast parser handles ISO-8601 and local timestamps")
    func historyTimelineFastDateParser() throws {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        let utcFrac = try #require(HistoryTimelineGrouping.parseReadTime("2026-12-29T08:15:30.123Z"))
        let c1 = utcCal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: utcFrac)
        #expect(c1.year == 2026 && c1.month == 12 && c1.day == 29)
        #expect(c1.hour == 8 && c1.minute == 15 && c1.second == 30)

        let offset = try #require(HistoryTimelineGrouping.parseReadTime("2026-12-29T16:15:30+08:00"))
        let c2 = utcCal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: offset)
        #expect(c2.year == 2026 && c2.month == 12 && c2.day == 29)
        #expect(c2.hour == 8 && c2.minute == 15 && c2.second == 30)

        let localIso = try #require(HistoryTimelineGrouping.parseReadTime("2026-12-29T16:15:30.123456"))
        let c3 = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: localIso)
        #expect(c3.year == 2026 && c3.month == 12 && c3.day == 29)
        #expect(c3.hour == 16 && c3.minute == 15 && c3.second == 30)

        let localSpace = try #require(HistoryTimelineGrouping.parseReadTime("2026-12-29 16:15:30"))
        let c4 = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: localSpace)
        #expect(c4.year == 2026 && c4.month == 12 && c4.day == 29)
        #expect(c4.hour == 16 && c4.minute == 15 && c4.second == 30)
    }

    @Test("ReaderThumbnailStripScroll keeps strip still when target thumbnail is already visible")
    func thumbnailStripScrollBehavior() {
        // itemWidth=44, spacing=8 -> stride=52, leadingPadding=4
        // Page 10 starts at x = 4 + 10*52 = 524; page 20 ends at x = 4 + 20*52 + 44 = 1088.
        let visible = ReaderThumbnailStripScroll.visibleIndexRange(
            contentOffsetX: 524,
            viewportWidth: 564,
            totalPages: 60
        )
        #expect(visible == 10...20)
        #expect(ReaderThumbnailStripScroll.scrollAnchor(for: 10, visibleRange: 10...20) == nil)
        #expect(ReaderThumbnailStripScroll.scrollAnchor(for: 15, visibleRange: 10...20) == nil)
        #expect(ReaderThumbnailStripScroll.scrollAnchor(for: 20, visibleRange: 10...20) == nil)
        #expect(ReaderThumbnailStripScroll.scrollAnchor(for: 9, visibleRange: 10...20) == .leading)
        #expect(ReaderThumbnailStripScroll.scrollAnchor(for: 21, visibleRange: 10...20) == .trailing)
        #expect(ReaderThumbnailStripScroll.scrollAnchor(for: 50, visibleRange: 10...20) == .center)
        #expect(ReaderThumbnailStripScroll.scrollAnchor(for: 12, visibleRange: nil) == .center)
    }

    @Test("ReaderColorEnhancer luminance-locked EDR preserves midtones and expands highlights")
    func luminanceLockedEDRScaleBehavior() {
        let black = ReaderColorEnhancer.luminanceLockedEDRScale(luminance: 0.0)
        #expect(black == 1.0)
        let midtone = ReaderColorEnhancer.luminanceLockedEDRScale(luminance: 0.45)
        #expect(abs(midtone - 1.0) < 0.001)
        let highlight = ReaderColorEnhancer.luminanceLockedEDRScale(luminance: 0.95)
        #expect(highlight > 1.2)
        let peak = ReaderColorEnhancer.luminanceLockedEDRScale(luminance: 1.0)
        #expect(abs(peak - 1.75) < 0.01)
    }

    @Test("HDRTVNetEnhanceResultDTO decodes ready and missing-model payloads")
    func hdrtvnetResultDTODecoding() throws {
        let missing = Data(#"{"ready":false,"modelId":"hdrtvnet-pp","expectedPath":"/tmp/hdrtvnetpp.onnx"}"#.utf8)
        let decodedMissing = try JSONDecoder().decode(HDRTVNetEnhanceResultDTO.self, from: missing)
        #expect(!decodedMissing.ready)
        #expect(decodedMissing.expectedPath == "/tmp/hdrtvnetpp.onnx")

        let ready = Data(#"{"ready":true,"modelId":"hdrtvnet-pp","enhancedPath":"/tmp/out.png"}"#.utf8)
        let decodedReady = try JSONDecoder().decode(HDRTVNetEnhanceResultDTO.self, from: ready)
        #expect(decodedReady.ready)
        #expect(decodedReady.enhancedPath == "/tmp/out.png")
    }
}

private actor DelayedTranslateTransport: NativeBridgeTransport {
    nonisolated let events = AsyncStream<BridgeBox> { $0.finish() }
    private(set) var callCount = 0

    func invoke(method: String, arguments: [String: any Sendable]?) async throws -> BridgeBox {
        if method == "ai.translateGalleryText" {
            callCount += 1
            try? await Task.sleep(nanoseconds: 40_000_000)
            let source = arguments?["text"] as? String ?? ""
            return BridgeBox(["text": source, "translated": "译:\(source)", "enabled": true])
        }
        return BridgeBox([:])
    }
}

private actor ConcurrencyCountingImageTransport: NativeBridgeTransport {
    nonisolated let events = AsyncStream<BridgeBox> { $0.finish() }
    private(set) var currentConcurrent = 0
    private(set) var peakConcurrent = 0
    private(set) var totalCalls = 0

    func invoke(method: String, arguments: [String: any Sendable]?) async throws -> BridgeBox {
        guard method == "image.resolveImagePath" else {
            return BridgeBox([:])
        }
        totalCalls += 1
        currentConcurrent += 1
        if currentConcurrent > peakConcurrent {
            peakConcurrent = currentConcurrent
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
        currentConcurrent -= 1
        return BridgeBox(["filePath": "", "cached": false])
    }
}

private extension ReaderSourceKind {
    static let allTestSources: [Self] = [.online, .downloaded, .archive, .local]
}


private actor PendingImageTransport: NativeBridgeTransport {
    nonisolated let events = AsyncStream<BridgeBox> { $0.finish() }
    private var resolution: CheckedContinuation<String, Never>?
    private var started: CheckedContinuation<Void, Never>?

    func invoke(method: String, arguments: [String: any Sendable]?) async throws -> BridgeBox {
        let path = await withCheckedContinuation { continuation in
            resolution = continuation
            started?.resume()
            started = nil
        }
        return BridgeBox(["filePath": path, "cached": true])
    }

    func waitForResolution() async {
        if resolution != nil { return }
        await withCheckedContinuation { started = $0 }
    }

    func finish(path: String) {
        resolution?.resume(returning: path)
        resolution = nil
    }
}
