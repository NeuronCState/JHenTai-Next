import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import JHenTaiNativeUI

// MARK: - Mock Transport

final class MockBridgeTransport: NativeBridgeTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: @Sendable ([String: any Sendable]?) throws -> Any?] = [:]
    private var _invocations: [(method: String, arguments: [String: any Sendable]?)] = []
    private let continuation: AsyncStream<BridgeBox>.Continuation
    public let events: AsyncStream<BridgeBox>

    init() {
        var cont: AsyncStream<BridgeBox>.Continuation!
        self.events = AsyncStream<BridgeBox> { continuation in
            cont = continuation
        }
        self.continuation = cont
    }

    func register(method: String, handler: @escaping @Sendable ([String: any Sendable]?) throws -> Any?) {
        lock.lock()
        handlers[method] = handler
        lock.unlock()
    }

    func emitEvent(type: String, payload: [String: Any]) {
        continuation.yield(BridgeBox(["type": type, "payload": payload]))
    }

    func invocationCount(for method: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return _invocations.filter { $0.method == method }.count
    }

    func invoke(method: String, arguments: [String: any Sendable]?) async throws -> BridgeBox {
        let handler: (@Sendable ([String: any Sendable]?) throws -> Any?)? = lock.withLock {
            _invocations.append((method, arguments))
            return handlers[method]
        }

        guard let handler else {
            throw NativeBridgeError.remoteError(code: "UNIMPLEMENTED", message: "No mock for \(method)")
        }
        return BridgeBox(try handler(arguments))
    }
}

// MARK: - iPhone Duo Environment Tests

@Suite("iPhone Duo Environment Detection")
struct DuoEnvironmentTests {
    @Test("Compact iPhone portrait uses compactTabs")
    func compactPortrait() {
        let metrics = DuoLayoutMetrics.evaluate(
            viewportSize: CGSize(width: 393, height: 852),
            safeAreaTop: 59,
            safeAreaBottom: 34,
            safeAreaLeading: 0,
            safeAreaTrailing: 0,
            isCompactHorizontalSizeClass: true,
            isMacOS: false
        )
        #expect(!metrics.isDuoVerticalBar)
        #expect(metrics.barSide == .none)
        #expect(metrics.layoutMode == .compactTabs)
        #expect(!metrics.layoutMode.usesSplitView)
        #expect(metrics.recommendedGridColumns == 2)
    }

    @Test("iPhone Duo unfolded with leading vertical bar uses duoSplit and keeps bottom TabView")
    func duoLeadingVerticalBar() {
        let metrics = DuoLayoutMetrics.evaluate(
            viewportSize: CGSize(width: 780, height: 640),
            safeAreaTop: 0,
            safeAreaBottom: 0,
            safeAreaLeading: 62,
            safeAreaTrailing: 0,
            isCompactHorizontalSizeClass: true,
            isMacOS: false,
            isPhoneIdiom: true
        )
        #expect(metrics.isDuoVerticalBar)
        #expect(metrics.barSide == .leading)
        #expect(metrics.layoutMode == .duoSplit)
        #expect(!metrics.layoutMode.usesSplitView)
        #expect(metrics.supportsErgonomicTrailingBack)
    }

    @Test("iPhone Duo unfolded wide without vertical bar still keeps bottom TabView on phone idiom")
    func duoWidePhoneKeepsBottomTabBar() {
        let metrics = DuoLayoutMetrics.evaluate(
            viewportSize: CGSize(width: 820, height: 680),
            safeAreaTop: 24,
            safeAreaBottom: 20,
            safeAreaLeading: 0,
            safeAreaTrailing: 0,
            isCompactHorizontalSizeClass: false,
            isMacOS: false,
            isPhoneIdiom: true
        )
        #expect(metrics.layoutMode == .duoSplit)
        #expect(!metrics.layoutMode.usesSplitView)
    }

    @Test("iPadOS regular viewport uses regularSplit NavigationSplitView")
    func iPadRegularSplit() {
        let metrics = DuoLayoutMetrics.evaluate(
            viewportSize: CGSize(width: 1024, height: 768),
            safeAreaTop: 24,
            safeAreaBottom: 20,
            safeAreaLeading: 0,
            safeAreaTrailing: 0,
            isCompactHorizontalSizeClass: false,
            isMacOS: false,
            isPhoneIdiom: false
        )
        #expect(metrics.layoutMode == .regularSplit)
        #expect(metrics.layoutMode.usesSplitView)
    }

    @Test("iPhone Duo unfolded with trailing vertical bar uses duoSplit")
    func duoTrailingVerticalBar() {
        let metrics = DuoLayoutMetrics.evaluate(
            viewportSize: CGSize(width: 780, height: 640),
            safeAreaTop: 0,
            safeAreaBottom: 0,
            safeAreaLeading: 0,
            safeAreaTrailing: 62,
            isCompactHorizontalSizeClass: true,
            isMacOS: false
        )
        #expect(metrics.isDuoVerticalBar)
        #expect(metrics.barSide == .trailing)
        #expect(metrics.layoutMode == .duoSplit)
        #expect(metrics.supportsErgonomicTrailingBack)
    }

    @Test("Standard symmetric landscape iPhone is NOT detected as Duo vertical bar")
    func symmetricLandscapeNotDuo() {
        let metrics = DuoLayoutMetrics.evaluate(
            viewportSize: CGSize(width: 667, height: 375),
            safeAreaTop: 0,
            safeAreaBottom: 21,
            safeAreaLeading: 44,
            safeAreaTrailing: 44,
            isCompactHorizontalSizeClass: true,
            isMacOS: false
        )
        #expect(!metrics.isDuoVerticalBar)
        #expect(metrics.barSide == .none)
        #expect(metrics.layoutMode == .compactTabs)
    }

    @Test("macOS always resolves to regularSplit and never Duo vertical bar")
    func macOSRegularSplit() {
        let metrics = DuoLayoutMetrics.evaluate(
            viewportSize: CGSize(width: 1280, height: 800),
            safeAreaTop: 0,
            safeAreaBottom: 0,
            safeAreaLeading: 20,
            safeAreaTrailing: 0,
            isCompactHorizontalSizeClass: false,
            isMacOS: true
        )
        #expect(!metrics.isDuoVerticalBar)
        #expect(metrics.layoutMode == .regularSplit)
        #expect(metrics.recommendedGridColumns == 5)
    }
}

// MARK: - Bridge Client & Protocol Parity Tests

@Suite("Bridge Client & Contract Parity")
struct BridgeClientTests {
    @Test("Canonical channel constants match Dart & Host contract")
    func channelConstants() {
        #expect(NativeBridgeChannels.methodChannel == "jhentai/native_bridge")
        #expect(NativeBridgeChannels.eventChannel == "jhentai/native_events")
        #expect(NativeBridgeChannels.nativeUILaunchArg == "--native-ui")
        #expect(NativeBridgeChannels.protocolVersion == 3)
    }

    @MainActor
    @Test("Bootstrap, gallery list, details, and Apple Visual Style toggle")
    func coreRPCsAndSwitchToFlutter() async throws {
        let transport = MockBridgeTransport()
        var switchedToFlutter = false

        transport.register(method: "app.getBootstrapState") { _ in
            [
                "protocolVersion": 1,
                "ready": true,
                "nativeMode": true,
                "appleVisualStyle": true,
                "themeMode": "dark",
                "locale": "zh_CN",
                "hasLoggedIn": true,
                "userName": "tester",
                "lockEnabled": false,
                "isOS26Plus": true,
                "site": "EX",
                "listMode": "waterfallFlowBig",
            ]
        }

        transport.register(method: "app.setAppleVisualStyle") { args in
            let enabled = (args?["enabled"] as? Bool) ?? true
            return ["appleVisualStyle": enabled]
        }

        transport.register(method: "gallery.fetchList") { _ in
            [
                "source": "gallery",
                "galleries": [
                    [
                        "gid": 123456,
                        "token": "abcdef1234",
                        "galleryUrl": "https://e-hentai.org/g/123456/abcdef1234/",
                        "title": "Sample Doujinshi",
                        "category": "Doujinshi",
                        "coverUrl": "https://ehgt.org/t/12/34/cover.jpg",
                        "pageCount": 42,
                        "rating": 4.8,
                        "hasRated": false,
                        "isFavorite": true,
                        "favoriteTagIndex": 0,
                        "favoriteTagName": "Favorites 0",
                        "language": "Japanese",
                        "uploader": "artist",
                        "publishTime": "2026-11-30 12:00",
                        "isExpunged": false,
                        "tags": [
                            [
                                "namespace": "language",
                                "key": "japanese",
                                "translatedNamespace": "语言",
                                "tagName": "日语",
                            ]
                        ],
                    ]
                ],
                "nextGid": "123455",
                "hasMore": true,
            ]
        }

        transport.register(method: "download.getSummary") { _ in
            [
                "galleries": [],
                "archives": [],
                "localGalleries": [],
                "groups": ["Default"],
            ]
        }

        let client = JHenTaiBridgeClient(
            transport: transport,
            onRequestSwitchToFlutter: {
                switchedToFlutter = true
            }
        )

        let boot = try await client.getBootstrapState()
        #expect(boot.ready)
        #expect(boot.site == "EX")
        #expect(boot.userName == "tester")

        let list = try await client.fetchGalleryList(source: .gallery)
        #expect(list.galleries.count == 1)
        #expect(list.galleries.first?.gid == 123456)
        #expect(list.galleries.first?.tags.first?.tagName == "日语")
        #expect(list.hasMore)

        let summary = try await client.getDownloadSummary()
        #expect(summary.groups == ["Default"])

        _ = try await client.setAppleVisualStyle(false)
        #expect(switchedToFlutter)
        #expect(!client.bootstrapState.appleVisualStyle)
    }

    @MainActor
    @Test("Switching to Apple Flutter keeps appleVisualStyle true while requesting Flutter host")
    func switchToAppleFlutter() async throws {
        let transport = MockBridgeTransport()
        transport.register(method: "app.setAppleVisualStyle") { args in
            let enabled = (args?["enabled"] as? Bool) ?? true
            let preferNative = (args?["preferNativeUI"] as? Bool) ?? enabled
            return [
                "appleVisualStyle": enabled,
                "preferNativeAppleUI": preferNative,
                "useNativeAppleUI": enabled && preferNative,
            ]
        }

        var switchedToFlutter = false
        let client = JHenTaiBridgeClient(
            transport: transport,
            onRequestSwitchToFlutter: {
                switchedToFlutter = true
            }
        )

        let resp = try await client.setAppleVisualStyle(true, preferNativeUI: false)
        #expect(resp.appleVisualStyle == true)
        #expect(resp.preferNativeAppleUI == false)
        #expect(resp.useNativeAppleUI == false)
        #expect(switchedToFlutter)
        #expect(client.bootstrapState.appleVisualStyle == true)
        #expect(client.bootstrapState.preferNativeAppleUI == false)
    }

    @Test("JSONValue.sendableFoundationValue strips nulls for FlutterStandardMessageCodec")
    func jsonValueNullStripping() {
        let config: [String: JSONValue] = [
            "keyword": .string("touhou"),
            "minRating": .null,
            "nested": .object(["a": .int(1), "b": .null]),
            "list": .array([.string("x"), .null, .bool(true)]),
        ]
        let converted = config.compactMapValues(\.sendableFoundationValue)
        #expect(converted["minRating"] == nil)
        #expect(JSONSerialization.isValidJSONObject(converted))
        let nested = converted["nested"] as? [String: any Sendable]
        #expect(nested?["b"] == nil)
        #expect((nested?["a"] as? Int) == 1)
        let list = converted["list"] as? [any Sendable]
        #expect(list?.count == 2)
    }

    @MainActor
    @Test("Event stream updates engine readiness, toast, snack, and download progress")
    func eventHandling() async throws {
        let transport = MockBridgeTransport()
        let client = JHenTaiBridgeClient(transport: transport)

        client.handle(event: .engineReady(NativeBootstrapState(ready: true, lockEnabled: true)))
        #expect(client.isEngineReady)
        #expect(client.isLocked)

        client.handle(event: .uiToast(ToastEvent(message: "Saved", isCenter: false, isShort: true)))
        #expect(client.activeToast?.message == "Saved")

        client.handle(event: .uiSnack(SnackEvent(title: "Download", message: "Completed", hasAction: true, actionId: "act-1")))
        #expect(client.activeSnack?.actionId == "act-1")

        client.handle(event: .downloadProgress(DownloadProgressEvent(
            kind: "gallery",
            gid: 99,
            status: "downloading",
            downloadedCount: 5,
            totalCount: 10,
            speed: "1.2 MB/s",
            progress: 0.5
        )))
        #expect(client.downloadProgress["gallery:99"]?.progress == 0.5)
    }

    @Test("LanStatusDTO indicatorState distinguishes connected (green), enabledIdle (blue), and disabled (red)")
    func lanIndicatorStates() throws {
        let decoder = JSONDecoder()

        let disabledData = """
        {"enabled":false,"serverRunning":false,"deviceName":"Mac","deviceId":"id1","peers":[],"trustedDevices":[]}
        """.data(using: .utf8)!
        let disabledStatus = try decoder.decode(LanStatusDTO.self, from: disabledData)
        #expect(disabledStatus.indicatorState == .disabled)

        let idleData = """
        {"enabled":true,"serverRunning":true,"deviceName":"Mac","deviceId":"id1","peers":[],"trustedDevices":[],"connectedPeerCount":0}
        """.data(using: .utf8)!
        let idleStatus = try decoder.decode(LanStatusDTO.self, from: idleData)
        #expect(idleStatus.indicatorState == .enabledIdle)

        let connectedData = """
        {"enabled":true,"serverRunning":true,"deviceName":"Mac","deviceId":"id1","peers":[],"trustedDevices":[{"deviceId":"p1","name":"iPhone","connected":true,"sentBytes":100,"receivedBytes":50,"transferredBytes":150}],"connectedPeerCount":1}
        """.data(using: .utf8)!
        let connectedStatus = try decoder.decode(LanStatusDTO.self, from: connectedData)
        #expect(connectedStatus.indicatorState == .connected)
        #expect(connectedStatus.trustedDevices.first?.transferredBytes == 150)

        let statsData = """
        {"downloadedGalleryCount":3,"localGalleryCount":2,"totalGalleryCount":5,"localDownloadBytes":1024,"localCacheBytes":512,"sentBytes":300,"receivedBytes":100,"totalTransferredBytes":400,"connectedDevices":[{"deviceId":"p1","name":"iPhone","sentBytes":300,"receivedBytes":100,"transferredBytes":400}]}
        """.data(using: .utf8)!
        let stats = try decoder.decode(LanHostDashboardStatsDTO.self, from: statsData)
        #expect(stats.totalGalleryCount == 5)
        #expect(stats.localDownloadBytes == 1024)
        #expect(stats.localCacheBytes == 512)
        #expect(stats.connectedDevices.first?.transferredBytes == 400)
    }
}

// MARK: - NativeImageLoader Tests

@Suite("NativeImageLoader ImageIO & NSCache")
struct NativeImageLoaderTests {
    private static func createTempPNG(width: Int, height: Int) throws -> String {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NativeBridgeError.invalidPayload("Unable to allocate CGContext")
        }
        ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = ctx.makeImage() else {
            throw NativeBridgeError.invalidPayload("Unable to create CGImage")
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jhentai_test_\(UUID().uuidString).png")
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NativeBridgeError.invalidPayload("Unable to create CGImageDestination")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NativeBridgeError.invalidPayload("Unable to write PNG")
        }
        return url.path
    }

    @Test("Resolves via image.resolveImagePath, decodes via ImageIO, and caches in NSCache")
    func resolveDecodeAndCache() async throws {
        let pngPath = try Self.createTempPNG(width: 200, height: 100)
        defer { try? FileManager.default.removeItem(atPath: pngPath) }

        let transport = MockBridgeTransport()
        transport.register(method: "image.resolveImagePath") { _ in
            ["filePath": pngPath, "cached": true, "mimeType": "image/png"]
        }

        let loader = NativeImageLoader(transport: transport)
        let first = await loader.loadImage(url: "https://ehgt.org/test.png", maxPixelSize: 200)
        #expect(first != nil)
        #expect(first?.width == 200)
        #expect(first?.height == 100)

        // Second call should hit NSCache without calling the bridge again.
        let second = await loader.loadImage(url: "https://ehgt.org/test.png", maxPixelSize: 200)
        #expect(second != nil)
        #expect(transport.invocationCount(for: "image.resolveImagePath") == 1)

        // Sprite-sheet cropping test.
        let cropped = await loader.loadImage(
            url: nil,
            localPath: pngPath,
            spriteCropRect: CGRect(x: 50, y: 0, width: 100, height: 100)
        )
        #expect(cropped?.width == 100)
        #expect(cropped?.height == 100)
    }

    @Test("Retries a failed remote resolution once with forceRefresh and caches the image")
    func retriesRemoteResolution() async throws {
        let pngPath = try Self.createTempPNG(width: 120, height: 60)
        defer { try? FileManager.default.removeItem(atPath: pngPath) }

        let method = "image.resolveImagePath"
        let url = "https://ehgt.org/retry.png"
        let transport = MockBridgeTransport()
        transport.register(method: method) { [weak transport] args in
            let attempt = transport?.invocationCount(for: method)
            #expect(args?["url"] as? String == url)
            if attempt == 1 {
                #expect(args?["forceRefresh"] as? Bool != true)
                throw NativeBridgeError.remoteError(code: "TRANSIENT", message: "Initial resolution failed")
            }
            #expect(attempt == 2)
            #expect(args?["forceRefresh"] as? Bool == true)
            return ["filePath": pngPath, "cached": false]
        }

        let loader = NativeImageLoader(transport: transport, thumbnailDirectory: nil, retryDelayNanoseconds: 0)
        let image = await loader.loadImage(url: url, maxPixelSize: 200)
        #expect(image?.width == 120)
        #expect(image?.height == 60)
        #expect(loader.cachedImage(url: url, maxPixelSize: 200) != nil)
        _ = await loader.loadImage(url: url, maxPixelSize: 200)
        #expect(transport.invocationCount(for: method) == 2)
    }
}

// MARK: - Phase 2+3 Reader Layout & v2 Bridge RPC Tests

@Suite("Reader Layout Engine & iPhone Duo Smart Spread")
struct ReaderLayoutEngineTests {
    @Test("Maps Dart ReadDirection strings accurately")
    func modeMapping() {
        #expect(ReaderMode.from(readDirection: "left2rightSinglePage") == .horizontalLTR)
        #expect(ReaderMode.from(readDirection: "right2leftSinglePage") == .horizontalRTL)
        #expect(ReaderMode.from(readDirection: "left2rightList") == .horizontalContinuousLTR)
        #expect(ReaderMode.from(readDirection: "right2leftList") == .horizontalContinuousRTL)
        #expect(ReaderMode.from(readDirection: "top2bottomList") == .vertical)
        #expect(ReaderMode.from(readDirection: "left2rightDoubleColumn") == .horizontalLTR)
        #expect(ReaderMode.from(readDirection: "right2leftDoubleColumn") == .horizontalRTL)
        #expect(ReaderMode.horizontalContinuousLTR.dartReadDirection == "left2rightList")
        #expect(ReaderMode.horizontalContinuousRTL.dartReadDirection == "right2leftList")
        #expect(ReaderMode.horizontalLTR.isSinglePageHorizontal)
        #expect(ReaderMode.horizontalRTL.isSinglePageHorizontal)
        #expect(!ReaderMode.vertical.isSinglePageHorizontal)
        #expect(!ReaderMode.doublePageLTR.isSinglePageHorizontal)
        #expect(!ReaderMode.doublePageRTL.isSinglePageHorizontal)
        #expect(!ReaderMode.horizontalContinuousLTR.isSinglePageHorizontal)
        #expect(!ReaderMode.horizontalContinuousRTL.isSinglePageHorizontal)
    }

    @Test("Dual-page mode is removed; wide screens stay single-page and normalize legacy modes")
    func smartAutoSpread() {
        let duo = DuoLayoutMetrics.evaluate(
            viewportSize: CGSize(width: 780, height: 640),
            safeAreaTop: 0,
            safeAreaBottom: 0,
            safeAreaLeading: 62,
            safeAreaTrailing: 0,
            isCompactHorizontalSizeClass: true,
            isMacOS: false
        )
        #expect(ReaderMode.horizontalRTL.effectiveMode(for: duo, smartAutoSpread: true) == .horizontalRTL)
        #expect(ReaderMode.horizontalLTR.effectiveMode(for: duo, smartAutoSpread: true) == .horizontalLTR)
        #expect(ReaderMode.doublePageLTR.effectiveMode(for: duo, smartAutoSpread: true) == .horizontalLTR)
        #expect(ReaderMode.doublePageRTL.effectiveMode(for: duo, smartAutoSpread: true) == .horizontalRTL)
        #expect(ReaderMode.horizontalContinuousLTR.effectiveMode(for: duo, smartAutoSpread: true) == .horizontalContinuousLTR)
        #expect(ReaderMode.horizontalContinuousRTL.effectiveMode(for: duo, smartAutoSpread: true) == .horizontalContinuousRTL)
        #expect(ReaderMode.vertical.effectiveMode(for: duo, smartAutoSpread: true) == .vertical)
        #expect(ReaderMode.horizontalRTL.effectiveMode(for: duo, smartAutoSpread: false) == .horizontalRTL)
        #expect(ReaderMode.horizontalRTL.effectiveMode(for: .defaultCompact, smartAutoSpread: true) == .horizontalRTL)
    }

    @Test("Double-page spread pairing respects firstPageAlone and RTL manga order")
    func spreadPairing() {
        let ltr = ReaderSpreadLayout.computeSpreads(totalPages: 5, displayFirstPageAlone: true, isRTL: false)
        #expect(ltr == [[0], [1, 2], [3, 4]])
        #expect(ReaderSpreadLayout.spreadIndex(forPage: 2, in: ltr) == 1)

        let rtl = ReaderSpreadLayout.computeSpreads(totalPages: 5, displayFirstPageAlone: true, isRTL: true)
        #expect(rtl == [[0], [2, 1], [4, 3]])
        #expect(ReaderSpreadLayout.spreadIndex(forPage: 3, in: rtl) == 2)

        let noCover = ReaderSpreadLayout.computeSpreads(totalPages: 4, displayFirstPageAlone: false, isRTL: false)
        #expect(noCover == [[0, 1], [2, 3]])
    }

    @Test("TapZone resolves LTR vs RTL navigation and center HUD toggle")
    func tapZones() {
        #expect(ReaderTapZone.resolve(normalizedX: 0.15, mode: .horizontalLTR) == .previous)
        #expect(ReaderTapZone.resolve(normalizedX: 0.85, mode: .horizontalLTR) == .next)
        #expect(ReaderTapZone.resolve(normalizedX: 0.50, mode: .horizontalLTR) == .toggleHUD)

        #expect(ReaderTapZone.resolve(normalizedX: 0.15, mode: .horizontalRTL) == .next)
        #expect(ReaderTapZone.resolve(normalizedX: 0.85, mode: .horizontalRTL) == .previous)
    }
}

@Suite("Phase 2+3 Bridge v2 RPCs")
struct BridgeV2RPCTests {
    @MainActor
    @Test("Reader session, Details actions, and Download management RPCs")
    func v2RPCs() async throws {
        let transport = MockBridgeTransport()

        transport.register(method: "reader.openSession") { _ in
            [
                "sessionId": "sess-1",
                "source": "online",
                "gid": 42,
                "token": "tok42",
                "galleryUrl": "https://e-hentai.org/g/42/tok42/",
                "title": "Test Manga",
                "totalPages": 10,
                "lastReadIndex": 2,
                "bookmarks": [2, 5],
                "readSettings": [
                    "readDirection": "right2leftSinglePage",
                    "keepScreenAwake": true,
                    "enableImmersiveMode": true,
                    "showThumbnails": true,
                    "showStatusInfo": true,
                    "displayFirstPageAlone": true,
                    "autoModeInterval": 3.5,
                    "enablePageTurnByVolumeKeys": true,
                    "enableDoubleTapToScaleUp": true,
                ],
            ]
        }
        transport.register(method: "reader.getPageImage") { args in
            [
                "pageIndex": (args?["pageIndex"] as? Int) ?? 0,
                "filePath": "/tmp/page0.jpg",
                "width": 1200.0,
                "height": 1800.0,
                "isSuperResolved": (args?["preferSuperResolution"] as? Bool) ?? false,
                "isTranslated": (args?["preferTranslation"] as? Bool) ?? false,
                "source": "online",
                "mimeType": "image/jpeg",
            ]
        }
        transport.register(method: "reader.prefetchPages") { args in
            let indices = (args?["pageIndices"] as? [Int]) ?? []
            return ["scheduled": indices.count]
        }
        transport.register(method: "reader.saveProgress") { args in
            ["ok": true, "pageIndex": (args?["pageIndex"] as? Int) ?? 0]
        }
        transport.register(method: "reader.toggleBookmark") { args in
            let idx = (args?["pageIndex"] as? Int) ?? 0
            return ["pageIndex": idx, "bookmarked": true, "bookmarks": [2, 5, idx]]
        }
        transport.register(method: "reader.closeSession") { _ in ["closed": true] }

        transport.register(method: "details.rate") { _ in
            ["gid": 42, "rating": 4.5, "ratingCount": 101, "hasRated": true]
        }
        transport.register(method: "details.postComment") { _ in ["ok": true] }
        transport.register(method: "details.voteComment") { args in
            ["commentId": (args?["commentId"] as? Int) ?? 1, "score": 12, "votedUp": true, "votedDown": false]
        }
        transport.register(method: "details.startDownload") { _ in
            ["started": true, "gid": 42, "group": "Default"]
        }
        transport.register(method: "details.startArchiveDownload") { _ in
            ["started": true, "gid": 42, "group": "Default"]
        }

        transport.register(method: "download.pauseGallery") { _ in ["ok": true, "gid": 42] }
        transport.register(method: "download.resumeGallery") { _ in ["ok": true, "gid": 42] }
        transport.register(method: "download.retryGallery") { _ in ["ok": true, "gid": 42] }
        transport.register(method: "download.reDownloadGallery") { _ in ["ok": true, "gid": 42] }
        transport.register(method: "download.deleteGallery") { _ in ["ok": true, "gid": 42] }
        transport.register(method: "download.changeGalleryGroup") { args in
            ["ok": true, "gid": 42, "group": (args?["group"] as? String) ?? "Fav"]
        }
        transport.register(method: "download.getGroups") { _ in
            ["galleryGroups": ["Default", "Fav"], "archiveGroups": ["Default"], "allGroups": ["Default", "Fav"]]
        }
        transport.register(method: "download.pauseArchive") { _ in ["ok": true, "gid": 42] }
        transport.register(method: "download.resumeArchive") { _ in ["ok": true, "gid": 42] }
        transport.register(method: "download.deleteArchive") { _ in ["ok": true, "gid": 42] }
        transport.register(method: "download.refreshLocalGalleries") { _ in ["ok": true, "count": 3] }
        transport.register(method: "download.searchDownloads") { _ in
            ["galleries": [], "archives": [], "localGalleries": []]
        }

        let client = JHenTaiBridgeClient(transport: transport)

        let session = try await client.openReaderSession(
            request: ReaderLaunchRequest(source: .online, gid: 42, token: "tok42", title: "Test Manga")
        )
        #expect(session.sessionId == "sess-1")
        #expect(session.totalPages == 10)
        #expect(session.readSettings.readDirection == "right2leftSinglePage")

        let page = try await client.getReaderPageImage(
            sessionId: session.sessionId,
            pageIndex: 3,
            preferSuperResolution: true,
            preferTranslation: true
        )
        #expect(page.isSuperResolved && page.isTranslated)
        #expect(try await client.prefetchReaderPages(sessionId: session.sessionId, pageIndices: [4, 5]).scheduled == 2)
        #expect(try await client.saveReaderProgress(sessionId: session.sessionId, pageIndex: 3).ok)
        #expect(try await client.toggleReaderBookmark(sessionId: session.sessionId, pageIndex: 3).bookmarked)
        #expect(try await client.closeReaderSession(sessionId: session.sessionId).closed)

        #expect(try await client.rateGallery(gid: 42, token: "tok42", rating: 4.5).hasRated)
        #expect(try await client.postComment(gid: 42, token: "tok42", content: "Great!").ok)
        #expect(try await client.voteComment(gid: 42, token: "tok42", commentId: 7, isVoteUp: true).votedUp)
        #expect(try await client.startGalleryDownload(gid: 42, token: "tok42").started)
        #expect(try await client.startArchiveDownload(gid: 42, token: "tok42").started)

        #expect(try await client.pauseGalleryDownload(gid: 42).ok)
        #expect(try await client.resumeGalleryDownload(gid: 42).ok)
        #expect(try await client.retryGalleryDownload(gid: 42).ok)
        #expect(try await client.reDownloadGallery(gid: 42).ok)
        #expect(try await client.changeGalleryGroup(gid: 42, group: "Fav").group == "Fav")
        #expect(try await client.getDownloadGroups().allGroups == ["Default", "Fav"])
        #expect(try await client.deleteGalleryDownload(gid: 42).ok)
        #expect(try await client.pauseArchiveDownload(gid: 42).ok)
        #expect(try await client.resumeArchiveDownload(gid: 42).ok)
        #expect(try await client.deleteArchiveDownload(gid: 42).ok)
        #expect(try await client.refreshLocalGalleries().count == 3)
        #expect(try await client.searchDownloads(query: "test").isEmpty)
    }
}

// MARK: - Phase 4 Bridge v3 RPC & Utility Tests

@Suite("Phase 4 Bridge v3 RPCs & Utilities")
struct BridgeV3RPCTests {
    @Test("Cookie header parser extracts valid pairs")
    @MainActor
    func cookieHeaderParser() {
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let parsed = AccountSettingsView.parseCookieHeader("ipb_member_id=12345; ipb_pass_hash=abcde; igneous=xyz")
        #expect(parsed.count == 3)
        #expect(parsed[0].name == "ipb_member_id")
        #expect(parsed[0].value == "12345")
    }

    @MainActor
    @Test("All v3 RPCs & app.openUrl deep-link event")
    func v3RPCsAndDeepLink() async throws {
        let transport = MockBridgeTransport()

        transport.register(method: "account.getStatus") { _ in
            ["hasLoggedIn": true, "userName": "alice", "site": "EX", "cookieCount": 3]
        }
        transport.register(method: "account.loginWithCookies") { _ in
            ["ok": true, "hasLoggedIn": true, "userName": "alice", "ipbMemberId": 1001]
        }
        transport.register(method: "account.getCookies") { _ in
            ["cookies": [["name": "ipb_member_id", "value": "1001", "domain": ".e-hentai.org", "path": "/"]]]
        }
        transport.register(method: "account.logout") { _ in ["ok": true] }

        transport.register(method: "eh.getTagSets") { _ in
            [
                "tagSetNo": 1,
                "tagSetNames": ["Default"],
                "enabled": true,
                "tags": [[
                    "tagId": 77,
                    "namespace": "artist",
                    "key": "demo",
                    "weight": 10,
                    "watched": true,
                    "hidden": false,
                ]],
            ]
        }
        transport.register(method: "eh.updateTagSet") { _ in ["ok": true] }
        transport.register(method: "eh.deleteTagSet") { _ in ["ok": true] }

        transport.register(method: "blocking.getRules") { _ in
            ["groups": [[
                "groupId": "grp-1",
                "rules": [[
                    "groupId": "grp-1",
                    "target": "gallery",
                    "attribute": "title",
                    "pattern": "like",
                    "expression": "spam",
                ]],
            ]]]
        }
        transport.register(method: "blocking.addRule") { _ in ["ok": true, "groupId": "grp-2"] }
        transport.register(method: "blocking.deleteRule") { _ in ["ok": true] }
        transport.register(method: "blocking.toggleRule") { _ in ["ok": true, "groupId": "grp-1", "enabled": false] }

        transport.register(method: "network.getProxyConfig") { _ in
            [
                "proxyType": "socks5",
                "proxyAddress": "127.0.0.1:7890",
                "hasProxyPassword": false,
                "enableDomainFronting": true,
                "connectTimeout": 6000,
                "receiveTimeout": 6000,
                "enableSmartCache": true,
                "smartCacheMaxSizeMB": 512,
            ]
        }
        transport.register(method: "network.saveProxyConfig") { _ in ["ok": true] }

        transport.register(method: "lan.getStatus") { _ in
            [
                "enabled": true,
                "serverRunning": true,
                "serverPort": 8989,
                "deviceName": "MacBook",
                "deviceId": "dev-1",
                "peers": [["peerId": "p1", "name": "iPhone Duo", "host": "192.168.1.5", "port": 8989, "trusted": true]],
                "trustedDevices": [["deviceId": "d1", "name": "iPhone Duo"]],
            ]
        }
        transport.register(method: "lan.setEnabled") { _ in ["ok": true, "enabled": true] }
        transport.register(method: "lan.fetchPeerGalleries") { _ in ["peerId": "p1", "galleries": []] }
        transport.register(method: "lan.trustPeer") { _ in ["ok": true] }
        transport.register(method: "lan.revokePeer") { _ in ["ok": true] }

        transport.register(method: "download.getExtraScanPaths") { _ in ["paths": ["/Volumes/Manga"]] }
        transport.register(method: "download.addExtraScanPath") { _ in ["ok": true, "paths": ["/Volumes/Manga", "/tmp/ext"]] }
        transport.register(method: "download.removeExtraScanPath") { _ in ["ok": true, "paths": ["/Volumes/Manga"]] }

        transport.register(method: "archiveBot.getStatus") { _ in
            ["botType": "custom", "apiAddress": "https://bot.example", "hasApiKey": true, "isReady": true, "useProxyServer": false, "supportsCheckIn": true]
        }
        transport.register(method: "archiveBot.saveConfig") { _ in ["ok": true, "isReady": true] }
        transport.register(method: "archiveBot.checkIn") { _ in ["ok": true, "getGP": 5000, "currentGP": 12000] }

        transport.register(method: "ai.getStatus") { _ in
            ["inference": ["backend": "CoreML"], "imageTranslation": ["enabled": true], "superResolution": ["enabled": false]]
        }
        transport.register(method: "ai.updateConfig") { _ in ["ok": true, "area": "superResolution"] }

        transport.register(method: "cloud.getStatus") { _ in ["hasLoggedIn": true, "configCount": 2] }
        transport.register(method: "cloud.listConfigs") { _ in
            ["configs": [["id": 1, "shareCode": "ABC123", "type": "settings", "version": "1", "ctime": "2026-11-30"]]]
        }
        transport.register(method: "cloud.uploadConfig") { _ in ["ok": true, "shareCode": "XYZ999"] }
        transport.register(method: "cloud.downloadConfig") { _ in ["ok": true] }

        transport.register(method: "logs.listFiles") { _ in
            ["files": [["name": "app.log", "path": "/tmp/app.log", "sizeBytes": 1024, "modifiedAt": "2026-11-30"]]]
        }
        transport.register(method: "logs.readFile") { _ in
            ["path": "/tmp/app.log", "content": "INFO booted", "truncated": false]
        }
        transport.register(method: "logs.clearAll") { _ in ["ok": true, "deletedCount": 1] }

        transport.register(method: "settings.getDetailedSection") { _ in
            ["section": "performance", "values": ["frameRate": 120]]
        }
        transport.register(method: "settings.updateDetailedSection") { _ in
            ["ok": true, "section": "performance", "updatedKeys": ["frameRate"]]
        }
        transport.register(method: "gallery.resolveImagePageUrl") { _ in
            ["gid": 888, "token": "tok888", "galleryUrl": "https://e-hentai.org/g/888/tok888/", "pageIndex": 4]
        }

        let client = JHenTaiBridgeClient(transport: transport)

        // Deep-link event parsing
        let event = NativeBridgeEvent.parse(from: BridgeBox(["type": "app.openUrl", "payload": ["url": "https://e-hentai.org/s/abc/888-5"]]))
        #expect(event == .appOpenUrl("https://e-hentai.org/s/abc/888-5"))
        if let event { client.handle(event: event) }
        #expect(client.pendingDeepLinkURL == "https://e-hentai.org/s/abc/888-5")

        #expect(try await client.getAccountStatus().userName == "alice")
        #expect(try await client.loginWithCookies([BridgeCookieDTO(name: "ipb_member_id", value: "1001")]).ok)
        #expect(try await client.getAccountCookies().count == 1)
        #expect(try await client.logoutAccount().ok)

        #expect(try await client.getTagSets().tags.first?.tagId == 77)
        #expect(try await client.updateTagSet(tagSetNo: 1, enable: true).ok)
        #expect(try await client.deleteTagSetEntry(tagSetNo: 1, watchedTagId: 77).ok)

        #expect(try await client.getBlockingRules().count == 1)
        #expect(try await client.addBlockingRule(target: "gallery", attribute: "title", pattern: "like", expression: "x").ok)
        #expect(try await client.toggleBlockingRule(groupId: "grp-1", enabled: false).ok)
        #expect(try await client.deleteBlockingRule(groupId: "grp-1").ok)

        #expect(try await client.getProxyConfig().proxyType == "socks5")
        #expect(try await client.saveProxyConfig(enableDomainFronting: true).ok)

        #expect(try await client.getLanStatus().peers.first?.name == "iPhone Duo")
        #expect(try await client.setLanEnabled(true).enabled)
        #expect(try await client.fetchLanPeerGalleries(peerId: "p1").peerId == "p1")
        #expect(try await client.trustLanPeer(peerId: "p1").ok)
        #expect(try await client.revokeLanPeer(deviceId: "d1").ok)

        #expect(try await client.getExtraScanPaths() == ["/Volumes/Manga"])
        #expect(try await client.addExtraScanPath("/tmp/ext").count == 2)
        #expect(try await client.removeExtraScanPath("/tmp/ext").count == 1)

        #expect(try await client.getArchiveBotStatus().isReady)
        #expect(try await client.saveArchiveBotConfig(useProxyServer: false).ok)
        #expect(try await client.checkInArchiveBot().getGP == 5000)

        #expect(try await client.getAIStatus().inference["backend"]?.stringValue == "CoreML")
        #expect(try await client.updateAIConfig(area: "superResolution", values: ["enabled": .bool(true)]).ok)

        #expect(try await client.getCloudStatus().configCount == 2)
        #expect(try await client.listCloudConfigs().first?.shareCode == "ABC123")
        #expect(try await client.uploadCloudConfig(type: "settings").shareCode == "XYZ999")
        #expect(try await client.downloadCloudConfig(shareCode: "ABC123").ok)

        #expect(try await client.listLogFiles().first?.name == "app.log")
        #expect(try await client.readLogFile(path: "/tmp/app.log").content == "INFO booted")
        #expect(try await client.clearAllLogs().deletedCount == 1)

        #expect(try await client.getDetailedSettingsSection("performance").values["frameRate"]?.intValue == 120)
        #expect(try await client.updateDetailedSettingsSection("performance", values: ["frameRate": .int(120)]).ok)
        #expect(try await client.resolveImagePageUrl("https://e-hentai.org/s/abc/888-5").pageIndex == 4)
    }
}

// MARK: - Content-Shift Drawer & Compact Navigation Tests

@Suite("Content-Shift Drawer & Compact Navigation")
struct ContentShiftDrawerTests {
    @Test("Drawer width, card-shift corner radius/scale, and gesture thresholds")
    func drawerMetrics() {
        let width = ContentShiftDrawerMetrics.drawerWidth(for: 393, isDuo: false)
        #expect(width >= 268 && width <= 300)

        let duoWidth = ContentShiftDrawerMetrics.drawerWidth(for: 780, isDuo: true)
        #expect(duoWidth >= 280 && duoWidth <= 312)

        #expect(ContentShiftDrawerMetrics.cardCornerRadius(for: 0) == 0)
        #expect(ContentShiftDrawerMetrics.cardCornerRadius(for: 1) == 36)
        #expect(ContentShiftDrawerMetrics.cardScale(for: 0) == 1.0)
        #expect(ContentShiftDrawerMetrics.cardScale(for: 1) == 1.0)

        // Small right drag does not open
        #expect(!ContentShiftDrawerMetrics.shouldFinishOpen(
            baseOpen: false,
            translationX: 40,
            predictedEndTranslationX: 60,
            drawerWidth: width
        ))

        // Drag past 35% threshold opens
        #expect(ContentShiftDrawerMetrics.shouldFinishOpen(
            baseOpen: false,
            translationX: width * 0.40,
            predictedEndTranslationX: width * 0.42,
            drawerWidth: width
        ))

        // Left swipe while open dismisses
        #expect(!ContentShiftDrawerMetrics.shouldFinishOpen(
            baseOpen: true,
            translationX: -width * 0.45,
            predictedEndTranslationX: -width * 0.60,
            drawerWidth: width
        ))
    }

    @MainActor
    @Test("Compact 3+1 tabs, drawer channels, and swipe-back guard")
    func compactTabsAndDrawerGuard() {
        let nav = JHenTaiNavigationModel()
        #expect(CompactRootTab.allCases.count == 4)
        #expect(nav.compactRootTab == .mainSite)
        #expect(nav.canSwipeCompactDrawer)

        // Selecting a channel from drawer updates activeBrowseChannel and closes drawer
        nav.isCompactDrawerOpen = true
        nav.selectBrowseChannel(.favorite)
        #expect(nav.activeBrowseChannel == .favorite)
        #expect(nav.selectedDestination == .favorite)
        #expect(!nav.isCompactDrawerOpen)
        #expect(nav.compactRootTab == .mainSite)

        // Switching to Downloads disables drawer swipe; returning to Main Site restores channel
        nav.selectCompactTab(.downloads)
        #expect(nav.compactRootTab == .downloads)
        #expect(!nav.canSwipeCompactDrawer)

        nav.selectCompactTab(.mainSite)
        #expect(nav.selectedDestination == .favorite)
        #expect(nav.canSwipeCompactDrawer)

        nav.openGallery(
            GalleryDTO(
                gid: 202,
                token: "def",
                galleryUrl: "https://e-hentai.org/g/202/def/",
                title: "Sidebar",
                category: "Misc",
                coverUrl: ""
            )
        )
        #expect(!nav.mainSitePath.isEmpty)
        nav.selectSidebarDestination(.settings)
        #expect(nav.selectedDestination == .settings)
        #expect(nav.mainSitePath.isEmpty)
        #expect(nav.settingsPath.isEmpty)
        nav.selectSidebarDestination(.favorite)

        // Pushing a gallery disables drawer swipe so NavigationStack swipe-back is never intercepted
        nav.openGallery(
            GalleryDTO(
                gid: 101,
                token: "abc",
                galleryUrl: "https://e-hentai.org/g/101/abc/",
                title: "Test",
                category: "Doujinshi",
                coverUrl: ""
            )
        )
        #expect(!nav.canSwipeCompactDrawer)
        nav.popGallery()
        #expect(nav.canSwipeCompactDrawer)

        // Opening user profile sheet closes drawer without switching to Settings tab
        nav.isCompactDrawerOpen = true
        nav.openUserProfileSheet()
        #expect(!nav.isCompactDrawerOpen)
        #expect(nav.isUserProfileSheetPresented)
        #expect(nav.compactRootTab == .mainSite)
    }
}

@Suite("Localization (JHL10n)")
struct JHL10nTests {
    @Test("Resolves Simplified Chinese, Traditional Chinese, English, and Dart overrides")
    func localeResolutionAndOverrides() {
        let zhHans = JHL10n(locale: "zh_CN")
        #expect(zhHans.language == .zhHans)
        #expect(zhHans.t("mainSite") == "主站")
        #expect(zhHans.t("download") == "下载")
        #expect(zhHans.t("setting") == "设置")
        #expect(zhHans.destinationTitle(.popular) == "热门")

        let zhHant = JHL10n(locale: "zh_TW")
        #expect(zhHant.language == .zhHant)
        #expect(zhHant.t("setting") == "設定")
        #expect(zhHant.destinationTitle(.history) == "歷史")

        let en = JHL10n(locale: "en_US", overrides: ["setting": "Preferences"])
        #expect(en.language == .en)
        #expect(en.t("setting") == "Preferences")
        #expect(en.t("mainSite") == "Main Site")
    }
}

@Suite("AI Models & LAN Handoff / Pairing")
struct AIModelsAndLanHandoffTests {
    @MainActor
    @Test("AI model RPCs, modelProgress event, LAN config/handoff/pairing RPCs & events")
    func aiModelsAndLanHandoff() async throws {
        let transport = MockBridgeTransport()

        transport.register(method: "ai.listModels") { _ in
            ["models": [[
                "id": "pp-ocr-v6",
                "area": "ocr",
                "name": "PP-OCRv6",
                "sizeLabel": "18 MB",
                "isInstalled": false,
                "isDownloading": false,
                "progress": 0.0,
            ]]]
        }
        transport.register(method: "ai.downloadModel") { _ in
            ["ok": true, "started": true, "id": "pp-ocr-v6", "area": "ocr"]
        }
        transport.register(method: "ai.deleteModel") { _ in
            ["ok": true, "id": "pp-ocr-v6", "area": "ocr"]
        }
        transport.register(method: "lan.updateConfig") { _ in
            ["ok": true]
        }
        transport.register(method: "lan.respondPairingRequest") { _ in
            ["ok": true, "approved": true]
        }
        transport.register(method: "lan.triggerHandoffSync") { _ in
            ["ok": true, "syncedCount": 2]
        }

        let client = JHenTaiBridgeClient(transport: transport)

        #expect(try await client.listAIModels().first?.id == "pp-ocr-v6")
        #expect(try await client.downloadAIModel(id: "pp-ocr-v6", area: "ocr").started)
        #expect(try await client.deleteAIModel(id: "pp-ocr-v6", area: "ocr").ok)
        #expect(try await client.updateLanConfig(hostRoleEnabled: true, shareImageCache: true, shareReadProgress: true).ok)
        #expect(try await client.respondLanPairingRequest(requestId: "req-1", approve: true, permissions: ["downloads", "readProgress"]).approved)
        #expect(try await client.triggerLanHandoffSync().syncedCount == 2)

        // Event parsing & client state update
        if let progressEvent = NativeBridgeEvent.parse(from: BridgeBox([
            "type": "ai.modelProgress",
            "payload": ["id": "pp-ocr-v6", "area": "ocr", "progress": 0.65, "status": "downloading"],
        ])) {
            client.handle(event: progressEvent)
        }
        #expect(client.aiModelProgress["ocr:pp-ocr-v6"]?.progress == 0.65)

        if let pairingEvent = NativeBridgeEvent.parse(from: BridgeBox([
            "type": "lan.pairingRequest",
            "payload": [
                "requestId": "req-9",
                "deviceId": "dev-9",
                "deviceName": "iPad Pro",
                "host": "192.168.1.9",
                "permissions": ["downloads", "readProgress"],
            ],
        ])) {
            client.handle(event: pairingEvent)
        }
        #expect(client.incomingPairingRequest?.deviceName == "iPad Pro")
    }

    @MainActor
    @Test("Search URL detection, filter config encoding, and history/quick-search RPCs")
    func searchRedesignHelpersAndRPCs() async throws {
        let match = SearchURLDetector.detectDirectGallery(in: "https://exhentai.org/g/314159/deadbeef01/")
        #expect(match?.gid == 314159)
        #expect(match?.token == "deadbeef01")
        #expect(SearchURLDetector.isImagePageURL("https://e-hentai.org/s/abc123/314159-5"))
        #expect(SearchURLDetector.detectDirectGallery(in: "touhou") == nil)

        var filter = SearchFilterState()
        #expect(!filter.hasActiveFilters)
        filter.searchType = "favorite"
        filter.minimumRating = 4
        filter.pageAtLeast = "20"
        filter.includedCategories.remove("includeWestern")
        #expect(filter.hasActiveFilters)
        let cfg = filter.toSearchConfig(keyword: "touhou")
        #expect(cfg["searchType"] == .string("favorite"))
        #expect(cfg["minimumRating"] == .int(4))
        #expect(cfg["pageAtLeast"] == .int(20))
        #expect(cfg["includeWestern"] == .bool(false))
        #expect(cfg["includeDoujinshi"] == .bool(true))

        let transport = MockBridgeTransport()
        transport.register(method: "gallery.clearSearchHistory") { _ in ["ok": true] }
        transport.register(method: "gallery.deleteSearchHistoryItem") { _ in ["ok": true] }
        transport.register(method: "gallery.saveQuickSearch") { _ in ["ok": true] }
        let client = JHenTaiBridgeClient(transport: transport)
        #expect(try await client.clearSearchHistory().ok)
        #expect(try await client.deleteSearchHistoryItem(rawKeyword: "touhou").ok)
        #expect(try await client.saveQuickSearch(name: "Fav 4+", searchConfig: cfg).ok)
    }
}

@Suite("QA P0+P1 Audit Fixes")
struct QAP0P1AuditFixTests {
    @Test("GalleryListResponse decodes totalCount as both Int and formatted String")
    func galleryListTotalCountFlexibleDecoding() throws {
        let stringJson = """
        {
            "source": "gallery",
            "galleries": [],
            "totalCount": "1,465,200+",
            "hasMore": true
        }
        """.data(using: .utf8)!
        let decodedFromString = try JSONDecoder().decode(GalleryListResponse.self, from: stringJson)
        #expect(decodedFromString.totalCount == 1_465_200)
        #expect(decodedFromString.totalCountDisplay == "1,465,200+")

        let intJson = """
        {
            "source": "gallery",
            "galleries": [],
            "totalCount": 50000,
            "totalCountDisplay": "50,000+",
            "hasMore": false
        }
        """.data(using: .utf8)!
        let decodedFromInt = try JSONDecoder().decode(GalleryListResponse.self, from: intJson)
        #expect(decodedFromInt.totalCount == 50_000)
        #expect(decodedFromInt.totalCountDisplay == "50,000+")
    }

    @MainActor
    @Test("Per-tab NavigationStack paths stay completely isolated")
    func perTabNavigationIsolation() {
        let nav = JHenTaiNavigationModel()
        let g1 = GalleryDTO(gid: 1, token: "t1", galleryUrl: "https://e-hentai.org/g/1/t1/", title: "G1", category: "Manga", coverUrl: "")
        let g2 = GalleryDTO(gid: 2, token: "t2", galleryUrl: "https://e-hentai.org/g/2/t2/", title: "G2", category: "Doujinshi", coverUrl: "")

        nav.selectCompactTab(.mainSite)
        nav.openGallery(g1)
        #expect(nav.mainSitePath.count == 1)
        #expect(nav.downloadsPath.isEmpty)
        #expect(nav.settingsPath.isEmpty)
        #expect(nav.searchPath.isEmpty)

        nav.selectCompactTab(.downloads)
        #expect(nav.detailPath.isEmpty)
        nav.openGallery(g2)
        #expect(nav.downloadsPath.count == 1)
        #expect(nav.mainSitePath.count == 1)
        #expect(nav.mainSitePath.first?.gid == 1)
        #expect(nav.downloadsPath.first?.gid == 2)
    }

    @Test("ReaderTapZone respects enableTappingToTurnPage and reverseTurnPageDirection")
    func readerTapZoneSettings() {
        #expect(ReaderTapZone.resolve(normalizedX: 0.1, mode: .horizontalLTR, enableTappingToTurnPage: false) == .toggleHUD)
        #expect(ReaderTapZone.resolve(normalizedX: 0.9, mode: .horizontalLTR, enableTappingToTurnPage: false) == .toggleHUD)
        #expect(ReaderTapZone.resolve(normalizedX: 0.1, mode: .horizontalLTR, reverseTurnPageDirection: true) == .next)
        #expect(ReaderTapZone.resolve(normalizedX: 0.9, mode: .horizontalLTR, reverseTurnPageDirection: true) == .previous)
    }

    @Test("SearchFilterState.apply restores full Quick Search config")
    func quickSearchConfigApply() {
        let config: [String: JSONValue] = [
            "keyword": .string("touhou"),
            "searchType": .string("favorite"),
            "minimumRating": .int(4),
            "pageAtLeast": .int(15),
            "pageAtMost": .int(120),
            "includeDoujinshi": .bool(true),
            "includeManga": .bool(false),
        ]
        var state = SearchFilterState()
        state.apply(searchConfig: config)
        #expect(state.searchType == "favorite")
        #expect(state.minimumRating == 4)
        #expect(state.pageAtLeast == "15")
        #expect(state.pageAtMost == "120")
        #expect(state.includedCategories.contains("includeDoujinshi"))
        #expect(!state.includedCategories.contains("includeManga"))
    }

    @MainActor
    @Test("New P0+P1 RPCs: deleteQuickSearch, pauseAllDownloads, resumeAllDownloads, translatedBlocks")
    func newP0P1RPCsAndTranslatedBlocks() async throws {
        let transport = MockBridgeTransport()
        transport.register(method: "gallery.deleteQuickSearch") { _ in ["ok": true] }
        transport.register(method: "download.pauseAll") { _ in ["ok": true] }
        transport.register(method: "download.resumeAll") { _ in ["ok": true] }
        transport.register(method: "reader.getPageImage") { _ in
            [
                "pageIndex": 0,
                "filePath": "/tmp/page0.jpg",
                "imageWidth": 1200,
                "imageHeight": 1800,
                "isSuperResolved": true,
                "isTranslated": true,
                "source": "online",
                "translatedBlocks": [[
                    "x": 0.1,
                    "y": 0.2,
                    "width": 0.3,
                    "height": 0.15,
                    "text": "你好",
                ]],
            ]
        }

        let client = JHenTaiBridgeClient(transport: transport)
        #expect(try await client.deleteQuickSearch(name: "Fav 4+"))
        #expect(try await client.pauseAllDownloads())
        #expect(try await client.resumeAllDownloads())

        let page = try await client.getReaderPageImage(
            sessionId: "s1",
            pageIndex: 0,
            preferSuperResolution: true,
            preferTranslation: true
        )
        #expect(page.isSuperResolved)
        #expect(page.isTranslated)
        #expect(page.translatedBlocks?.count == 1)
        #expect(page.translatedBlocks?.first?.text == "你好")
        #expect(page.resolvedAspectRatio != nil)
    }

    @MainActor
    @Test("ReaderLaunchRequest distinguishes nil (resume) vs explicit 0, carries sprite ThumbnailDTOs, and style.listMode updates immediately")
    func readerLaunchRequestInitialIndexAndThumbnails() async throws {
        let spriteThumb = ThumbnailDTO(
            href: "https://e-hentai.org/s/abc/10-1",
            thumbUrl: "https://example.com/sprite0.jpg",
            isLarge: false,
            thumbWidth: 100,
            thumbHeight: 144,
            offset: 200
        )
        let resumeReq = ReaderLaunchRequest(
            source: .online,
            gid: 10,
            token: "tok",
            title: "Resume",
            initialIndex: nil,
            thumbnails: [0: spriteThumb]
        )
        #expect(resumeReq.initialIndex == nil)
        #expect(resumeReq.thumbnails[0]?.offset == 200)
        #expect(resumeReq.thumbnails[0]?.isLarge == false)
        #expect((resumeReq.initialIndex ?? 7) == 7)

        let pageZeroReq = ReaderLaunchRequest(
            source: .online,
            gid: 10,
            token: "tok",
            title: "StartPage0",
            initialIndex: 0
        )
        #expect(pageZeroReq.initialIndex == 0)
        #expect((pageZeroReq.initialIndex ?? 7) == 0)

        let transport = MockBridgeTransport()
        transport.register(method: "settings.updateDetailedSection") { _ in
            ["ok": true, "section": "style", "updatedKeys": ["listMode"]]
        }
        let client = JHenTaiBridgeClient(transport: transport)
        _ = try await client.updateDetailedSettingsSection("style", values: ["listMode": .string("listWithTags")])
        #expect(client.bootstrapState.listMode == "listWithTags")
        #expect(JHL10n(locale: "zh_CN").t("noResults") == "未识别到文字")
    }

    @MainActor
    @Test("Filter-only QuickSearch preserves empty keyword and 8-capability LAN status decodes")
    func filterOnlyQuickSearchAndEightLanCapabilities() async throws {
        let item = QuickSearchItem(
            name: "High Rated Favs",
            searchConfig: [
                "searchType": .string("favorite"),
                "minimumRating": .int(5),
            ]
        )
        let keyword = item.searchConfig["keyword"]?.stringValue ?? ""
        #expect(keyword.isEmpty)

        let nav = JHenTaiNavigationModel()
        nav.navigateToSearch(keyword: keyword, searchConfig: item.searchConfig)
        #expect(nav.pendingSearchKeyword == "")
        #expect(nav.pendingQuickSearchConfig?["minimumRating"] == .int(5))

        let transport = MockBridgeTransport()
        transport.register(method: "lan.getStatus") { _ in
            [
                "enabled": true,
                "serverRunning": true,
                "serverPort": 8989,
                "deviceName": "iPhone Duo",
                "deviceId": "dev-duo",
                "shareDownloads": true,
                "shareImageCache": true,
                "shareTranslationResults": true,
                "shareTranslationCompute": false,
                "shareOcrCompute": true,
                "shareLoginState": false,
                "shareApplicationHistory": true,
                "shareApplicationSettings": true,
                "peers": [],
                "trustedDevices": [],
            ]
        }
        transport.register(method: "lan.updateConfig") { _ in ["ok": true] }
        let client = JHenTaiBridgeClient(transport: transport)
        let lan = try await client.getLanStatus()
        #expect(lan.shareTranslationResults == true)
        #expect(lan.shareOcrCompute == true)
        #expect(lan.shareApplicationHistory == true)
        #expect(lan.shareApplicationSettings == true)
        #expect(try await client.updateLanConfig(
            shareTranslationResults: true,
            shareTranslationCompute: false,
            shareOcrCompute: true,
            shareLoginState: false,
            shareApplicationHistory: true,
            shareApplicationSettings: true
        ).ok)
    }

    @MainActor
    @Test("Bridge gallery/detail/comment fetches forward useCacheIfAvailable flag")
    func bridgeCacheBypassFlagForwarding() async throws {
        let transport = MockBridgeTransport()
        let lock = NSLock()
        nonisolated(unsafe) var recorded: [(String, Bool?)] = []

        transport.register(method: "gallery.fetchList") { args in
            lock.withLock {
                recorded.append(("gallery.fetchList", args?["useCacheIfAvailable"] as? Bool))
            }
            return [
                "source": "gallery",
                "galleries": [],
                "hasMore": false,
            ]
        }
        transport.register(method: "details.fetch") { args in
            lock.withLock {
                recorded.append(("details.fetch", args?["useCacheIfAvailable"] as? Bool))
            }
            return [
                "gid": 123456,
                "token": "abcdef1234",
                "galleryUrl": "https://e-hentai.org/g/123456/abcdef1234/",
                "rawTitle": "Sample",
                "category": "Doujinshi",
                "coverUrl": "https://ehgt.org/cover.jpg",
                "pageCount": 10,
                "rating": 4.5,
                "realRating": 4.5,
                "hasRated": false,
                "ratingCount": 12,
                "isFavorite": false,
                "favoriteCount": 3,
                "language": "Japanese",
                "publishTime": "2026-12-05 12:00",
                "isExpunged": false,
                "size": "10 MiB",
                "torrentCount": "0",
                "thumbnailsPageCount": 1,
                "tags": [:],
                "thumbnails": [],
                "comments": [],
            ]
        }
        transport.register(method: "details.fetchComments") { args in
            lock.withLock {
                recorded.append(("details.fetchComments", args?["useCacheIfAvailable"] as? Bool))
            }
            return ["comments": []]
        }

        let client = JHenTaiBridgeClient(transport: transport)
        _ = try await client.fetchGalleryList(source: .gallery)
        _ = try await client.fetchGalleryList(source: .gallery, useCacheIfAvailable: false)
        _ = try await client.fetchGalleryDetail(gid: 123456, token: "abcdef1234")
        _ = try await client.fetchGalleryDetail(gid: 123456, token: "abcdef1234", useCacheIfAvailable: false)
        _ = try await client.fetchComments(gid: 123456, token: "abcdef1234")
        _ = try await client.fetchComments(gid: 123456, token: "abcdef1234", useCacheIfAvailable: false)

        let captured = lock.withLock { recorded }
        #expect(captured.count == 6)
        #expect(captured[0].0 == "gallery.fetchList" && captured[0].1 == true)
        #expect(captured[1].0 == "gallery.fetchList" && captured[1].1 == false)
        #expect(captured[2].0 == "details.fetch" && captured[2].1 == true)
        #expect(captured[3].0 == "details.fetch" && captured[3].1 == false)
        #expect(captured[4].0 == "details.fetchComments" && captured[4].1 == true)
        #expect(captured[5].0 == "details.fetchComments" && captured[5].1 == false)
        #expect(JHL10n(locale: "zh_CN").t("refresh") == "刷新")
        #expect(JHL10n(locale: "zh_CN").t("checkUpdate") == "检查更新")
        #expect(JHL10n(locale: "zh_CN").t("lockNow") == "立即锁定")
    }

    @Test
    @MainActor
    func securitySettingsSyncLockIfEnabledAndCheckAppUpdate() async throws {
        let transport = MockBridgeTransport()
        transport.register(method: "app.checkUpdate") { args in
            #expect((args?["ignoreDismiss"] as? Bool) == true)
            return [
                "ok": true,
                "currentVersion": "v1.2.2",
                "latestVersion": "v1.2.3",
                "hasUpdate": true,
                "releasesUrl": "https://github.com/NeuronCState/JHenTai-Next/releases",
            ]
        }

        let client = JHenTaiBridgeClient(
            transport: transport,
            initialBootstrap: NativeBootstrapState(
                ready: true,
                lockEnabled: false,
                enableAuthOnResume: false
            )
        )

        client.lockNow()
        #expect(!client.isLocked)

        client.applyLocalSecuritySettings(lockEnabled: true, enableAuthOnResume: false)
        client.lockIfEnabled()
        #expect(!client.isLocked)

        client.applyLocalSecuritySettings(enableAuthOnResume: true)
        client.handle(event: .lanSilentModeChanged(true))
        client.lockIfEnabled()
        #expect(!client.isLocked)

        client.handle(event: .lanSilentModeChanged(false))
        client.lockIfEnabled()
        #expect(client.isLocked)

        client.unlock()
        #expect(!client.isLocked)

        client.lockNow()
        #expect(client.isLocked)
        client.unlock()

        let updatedBootstrap = NativeBootstrapState(
            ready: true,
            lockEnabled: true,
            enableAuthOnResume: false
        )
        client.handle(
            event: .settingsChanged(
                SettingsChangedEvent(
                    section: "security",
                    key: "enableAuthOnResume",
                    value: .bool(false),
                    bootstrapState: updatedBootstrap
                )
            )
        )
        client.lockIfEnabled()
        #expect(!client.isLocked)

        let updateResult = try await client.checkAppUpdate()
        #expect(updateResult.ok)
        #expect(updateResult.hasUpdate)
        #expect(updateResult.currentVersion == "v1.2.2")
        #expect(updateResult.latestVersion == "v1.2.3")
    }

    @Test
    @MainActor
    func toggleFavoriteForwardsGalleryUrlAndIncrementsFavoriteRevisionOnSuccess() async throws {
        let transport = MockBridgeTransport()
        let lock = NSLock()
        nonisolated(unsafe) var shouldFail = false
        nonisolated(unsafe) var capturedArgs: [String: Any] = [:]

        transport.register(method: "details.toggleFavorite") { args in
            let fail = lock.withLock {
                capturedArgs = args ?? [:]
                return shouldFail
            }
            if fail {
                throw NSError(domain: "TestFavorite", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "favorite toggle failed",
                ])
            }
            let favIndex = args?["favIndex"] as? Int
            return [
                "gid": 123456,
                "isFavorite": favIndex != nil,
                "favoriteTagIndex": favIndex as Any,
                "favoriteTagName": favIndex.map { "Favorite \($0)" } as Any,
            ]
        }

        let client = JHenTaiBridgeClient(transport: transport)
        #expect(client.favoriteRevision == 0)

        let added = try await client.toggleFavorite(
            gid: 123456,
            token: "abcdef1234",
            favIndex: 1,
            note: "note-1",
            galleryUrl: "https://e-hentai.org/g/123456/abcdef1234/"
        )
        #expect(added.isFavorite)
        #expect(added.favoriteTagIndex == 1)
        #expect(client.favoriteRevision == 1)
        let argsOnAdd = lock.withLock { capturedArgs }
        #expect((argsOnAdd["galleryUrl"] as? String) == "https://e-hentai.org/g/123456/abcdef1234/")
        #expect((argsOnAdd["favIndex"] as? Int) == 1)

        lock.withLock { shouldFail = true }
        do {
            _ = try await client.toggleFavorite(
                gid: 123456,
                token: "abcdef1234",
                favIndex: nil,
                galleryUrl: "https://e-hentai.org/g/123456/abcdef1234/"
            )
            Issue.record("Expected toggleFavorite failure to throw")
        } catch {
            #expect(client.favoriteRevision == 1)
        }
    }
}
