import CryptoKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

#if canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
public typealias PlatformImage = NSImage
#endif

/// Observable cache epoch. `EHNativeImage` includes this in its load identity so a
/// cleared cache cannot keep showing the previous `@State` image.
public final class NativeImageCacheGeneration: ObservableObject, @unchecked Sendable {
    public private(set) var value: Int = 0

    public func bump() {
        if Thread.isMainThread {
            objectWillChange.send()
            value &+= 1
        } else {
            DispatchQueue.main.async { [self] in
                self.objectWillChange.send()
                self.value &+= 1
            }
        }
    }
}

/// Wrapper box around `CGImage` for `NSCache` storage.
private final class CachedCGImage: NSObject {
    let cgImage: CGImage
    let cost: Int

    init(cgImage: CGImage) {
        self.cgImage = cgImage
        self.cost = cgImage.bytesPerRow * cgImage.height
    }
}

// NSCache is thread-safe. SwiftUI can synchronously display a warm entry on the
// first render instead of briefly showing a placeholder while awaiting the actor.
private final class ImageMemoryCache: @unchecked Sendable {
    let images = NSCache<NSString, CachedCGImage>()
    let thumbnails = NSCache<NSString, CachedCGImage>()

    func cache(maxPixelSize: Int) -> NSCache<NSString, CachedCGImage> {
        maxPixelSize <= 220 ? thumbnails : images
    }
}

/// Asynchronous image resolver and off-main-thread `ImageIO` decoder backed by `NSCache`.
///
/// SwiftUI never hits E-Hentai/ExHentai directly with `AsyncImage(url:)`; every remote URL
/// is resolved through Dart's `image.resolveImagePath` RPC (preserving cookies, proxy,
/// domain fronting, and disk cache) and decoded off the main thread via `ImageIO`.
public actor NativeImageLoader {
    private let transport: any NativeBridgeTransport
    private let retryDelayNanoseconds: UInt64
    private nonisolated let memoryCache = ImageMemoryCache()
    private var thumbnailWrites = 0
    private var pendingThumbnailWrites = 0
    private var cacheEpoch = 0
    private let thumbnailDirectory: URL?
    private var sheetTasks: [String: Task<CGImage?, Never>] = [:]
    private let spriteSheets = NSCache<NSString, CachedCGImage>()
    private var resolvedPaths: [String: String] = [:]
    private var memoryImageStore: [String: Data] = [:]
    private var memoryImageOrder: [String] = []
    /// Small previews live apart from the few full pages above, and only until
    /// their reader session closes. A cache purge cannot reload them.
    private var memoryThumbnailStore: [String: Data] = [:]
    private var memoryImageTotalBytes: Int = 0
    private let maxMemoryImageEntries = 16
    private let maxMemoryImageBytes = 64 * 1024 * 1024
    /// Bumped by `clearCache` so `EHNativeImage` drops a stale `@State` image.
    public nonisolated let cacheGeneration = NativeImageCacheGeneration()
    private var resolving: [String: (task: Task<ResolvedImageSource?, Never>, forceRefresh: Bool)] = [:]
    private var inFlight: [String: (task: Task<CGImage?, Never>, forceRefresh: Bool)] = [:]
    private var failedUrlCooldowns: [String: Date] = [:]

    private func isUrlInCooldown(_ url: String) -> Bool {
        guard let until = failedUrlCooldowns[url] else { return false }
        if until > Date() {
            return true
        }
        failedUrlCooldowns.removeValue(forKey: url)
        return false
    }

    private static let maxConcurrentBridgeResolves = 6
    private var activeBridgeResolves = 0
    private var bridgeResolveWaiters: [CheckedContinuation<Void, Never>] = []

    private static let maxConcurrentDecodes = 4
    private var activeDecodes = 0
    private var decodeWaiters: [CheckedContinuation<Void, Never>] = []

    private func recordUrlCooldown(_ url: String, duration: TimeInterval) {
        failedUrlCooldowns[url] = Date().addingTimeInterval(duration)
    }

    private func acquireBridgeResolveSlot() async {
        if activeBridgeResolves < Self.maxConcurrentBridgeResolves {
            activeBridgeResolves += 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            bridgeResolveWaiters.append(continuation)
        }
    }

    private func releaseBridgeResolveSlot() {
        if let next = bridgeResolveWaiters.first {
            bridgeResolveWaiters.removeFirst()
            next.resume()
        } else if activeBridgeResolves > 0 {
            activeBridgeResolves -= 1
        }
    }

    private func acquireDecodeSlot() async {
        if activeDecodes < Self.maxConcurrentDecodes {
            activeDecodes += 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            decodeWaiters.append(continuation)
        }
    }

    private func releaseDecodeSlot() {
        if let next = decodeWaiters.first {
            decodeWaiters.removeFirst()
            next.resume()
        } else if activeDecodes > 0 {
            activeDecodes -= 1
        }
    }

    private enum ResolvedImageSource: Sendable {
        case filePath(String)
        case memoryData(Data, identity: String)
    }

    #if os(macOS)
    public static let defaultTotalCostLimit = 256 * 1024 * 1024
    #else
    public static let defaultTotalCostLimit = 128 * 1024 * 1024
    #endif

    public init(
        transport: any NativeBridgeTransport,
        countLimit: Int = 250,
        totalCostLimit: Int = NativeImageLoader.defaultTotalCostLimit,
        thumbnailDirectory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("JHenTaiNativeThumbnails", isDirectory: true),
        retryDelayNanoseconds: UInt64 = 250_000_000
    ) {
        self.transport = transport
        self.retryDelayNanoseconds = retryDelayNanoseconds
        self.thumbnailDirectory = thumbnailDirectory
        self.spriteSheets.totalCostLimit = 32 * 1024 * 1024
        self.spriteSheets.countLimit = 8
        // Large reader pages must not evict the small, frequently reused strip.
        self.memoryCache.thumbnails.countLimit = max(1000, countLimit)
        self.memoryCache.thumbnails.totalCostLimit = max(8 * 1024 * 1024, totalCostLimit / 2)
        self.memoryCache.images.countLimit = countLimit
        self.memoryCache.images.totalCostLimit = totalCostLimit
    }

    func invalidatePendingLoads() {
        cacheEpoch += 1
        inFlight.removeAll()
        resolving.removeAll()
        sheetTasks.removeAll()
    }

    public func clearCache() {
        invalidatePendingLoads()
        thumbnailWrites = 0
        memoryCache.images.removeAllObjects()
        memoryCache.thumbnails.removeAllObjects()
        spriteSheets.removeAllObjects()
        resolvedPaths.removeAll()
        failedUrlCooldowns.removeAll()
        memoryImageStore.removeAll()
        memoryImageOrder.removeAll()
        memoryImageTotalBytes = 0
        cacheGeneration.bump()
        if let thumbnailDirectory { try? FileManager.default.removeItem(at: thumbnailDirectory) }
    }

    public func purgeDiskThumbnails() {
        thumbnailWrites = 0
        if let thumbnailDirectory {
            try? FileManager.default.removeItem(at: thumbnailDirectory)
        }
    }

    public func storeMemoryImageBytes(_ data: Data, forKey key: String) {
        if let existing = memoryImageStore.removeValue(forKey: key) {
            memoryImageTotalBytes -= existing.count
            memoryImageOrder.removeAll { $0 == key }
        }
        memoryImageStore[key] = data
        memoryImageOrder.append(key)
        memoryImageTotalBytes += data.count
        while memoryImageOrder.count > maxMemoryImageEntries || memoryImageTotalBytes > maxMemoryImageBytes {
            guard let oldest = memoryImageOrder.first else { break }
            memoryImageOrder.removeFirst()
            if let removed = memoryImageStore.removeValue(forKey: oldest) {
                memoryImageTotalBytes -= removed.count
            }
        }
    }

    public func storeMemoryThumbnail(_ data: Data, forKey key: String) {
        memoryThumbnailStore[key] = data
    }

    public func memoryImageBytes(forKey key: String) -> Data? {
        memoryImageStore[key]
    }

    public func hasMemoryImage(forKey key: String) -> Bool {
        memoryImageStore[key] != nil
    }

    public func removeMemoryImageBytes(prefix: String) {
        let keys = memoryImageOrder.filter { $0.hasPrefix(prefix) }
        for key in keys {
            if let removed = memoryImageStore.removeValue(forKey: key) {
                memoryImageTotalBytes -= removed.count
            }
        }
        memoryImageOrder.removeAll { $0.hasPrefix(prefix) }
        memoryThumbnailStore = memoryThumbnailStore.filter { !$0.key.hasPrefix(prefix) }
    }

    /// Loads and decodes a `CGImage` from either a known local file path or via
    /// `image.resolveImagePath` over the bridge.
    public func loadImage(
        url: String?,
        localPath: String? = nil,
        galleryId: Int? = nil,
        pageIndex: Int? = nil,
        maxPixelSize: Int = 1200,
        spriteCropRect: CGRect? = nil,
        forceRefresh: Bool = false
    ) async -> CGImage? {
        guard !Task.isCancelled, localPath?.isEmpty == false || url?.isEmpty == false else { return nil }
        let cacheKey = Self.imageKey(url: url, localPath: localPath, galleryId: galleryId,
                                     pageIndex: pageIndex, maxPixelSize: maxPixelSize, spriteCropRect: spriteCropRect)
        let epoch = cacheEpoch
        let decoded = await loadAttempt(url: url, localPath: localPath, galleryId: galleryId, pageIndex: pageIndex,
                                        maxPixelSize: maxPixelSize, spriteCropRect: spriteCropRect,
                                        cacheKey: cacheKey, epoch: epoch, forceRefresh: forceRefresh)
        guard !Task.isCancelled, epoch == cacheEpoch else { return nil }
        guard decoded == nil, let url, !url.isEmpty, !isUrlInCooldown(url) else { return decoded }
        if retryDelayNanoseconds > 0 {
            do {
                try await Task.sleep(nanoseconds: retryDelayNanoseconds)
            } catch {
                return nil
            }
        }
        guard !Task.isCancelled, epoch == cacheEpoch else { return nil }
        let retried = await loadAttempt(url: url, localPath: localPath, galleryId: galleryId, pageIndex: pageIndex,
                                         maxPixelSize: maxPixelSize, spriteCropRect: spriteCropRect,
                                         cacheKey: cacheKey, epoch: epoch, forceRefresh: true)
        return Task.isCancelled ? nil : retried
    }

    private func loadAttempt(
        url: String?, localPath: String?, galleryId: Int?, pageIndex: Int?, maxPixelSize: Int,
        spriteCropRect: CGRect?, cacheKey: String, epoch: Int, forceRefresh: Bool
    ) async -> CGImage? {
        let cache = memoryCache.cache(maxPixelSize: maxPixelSize)

        if !forceRefresh, let cached = cache.object(forKey: cacheKey as NSString) {
            return cached.cgImage
        }

        let pending = inFlight[cacheKey]
        if let pending, !forceRefresh || pending.forceRefresh {
            let value = await pending.task.value
            return epoch == cacheEpoch ? value : nil
        }

        let task = Task<CGImage?, Never> {
            // Let an older load finish before refreshing the same source.
            if let pending { _ = await pending.task.value }
            var decoded: CGImage?
            defer {
                if epoch == self.cacheEpoch {
                    if let decoded {
                        let entry = CachedCGImage(cgImage: decoded)
                        cache.setObject(entry, forKey: cacheKey as NSString, cost: entry.cost)
                    }
                    if self.inFlight[cacheKey]?.forceRefresh == forceRefresh {
                        self.inFlight[cacheKey] = nil
                    }
                }
            }
            guard epoch == self.cacheEpoch, let source = await self.resolveSource(
                url: url, localPath: localPath, galleryId: spriteCropRect == nil ? galleryId : nil,
                pageIndex: spriteCropRect == nil ? pageIndex : nil, forceRefresh: forceRefresh
            ), epoch == self.cacheEpoch else { return nil }
            // Dart already maintains the original-file disk cache. Persist only small
            // decoded/cropped derivatives here, keyed by source + crop + resolution.
            // In mobile zero-storage mode (`memoryData`), NEVER write anything to disk.
            let diskURL: URL?
            switch source {
            case .memoryData:
                diskURL = nil
            case .filePath(let filePath):
                let isTransientLanPage = URL(fileURLWithPath: filePath).lastPathComponent.hasPrefix("lan-reader-")
                let shouldStoreDerivative = maxPixelSize <= 220 || (spriteCropRect != nil && maxPixelSize <= 360)
                diskURL = shouldStoreDerivative && !isTransientLanPage
                    ? self.thumbnailDiskURL(key: cacheKey, sourcePath: filePath) : nil
            }
            if !forceRefresh, let diskURL, FileManager.default.fileExists(atPath: diskURL.path) {
                await self.acquireDecodeSlot()
                let cached = await Task.detached(operation: {
                    Self.decodeFullImage(atPath: diskURL.path)
                }).value
                self.releaseDecodeSlot()
                if let cached {
                    decoded = cached
                    return decoded
                }
            }

            if let spriteCropRect {
                let sheetKey: String
                switch source {
                case .filePath(let p): sheetKey = p
                case .memoryData(_, let id): sheetKey = id
                }
                let full: CGImage?
                if forceRefresh {
                    if let pending = self.sheetTasks[sheetKey] { _ = await pending.value }
                    await self.acquireDecodeSlot()
                    full = await Task.detached {
                        switch source {
                        case .filePath(let p): return Self.decodeFullImage(atPath: p)
                        case .memoryData(let d, _): return Self.decodeFullImage(data: d)
                        }
                    }.value
                    self.releaseDecodeSlot()
                    if let full, epoch == self.cacheEpoch {
                        let entry = CachedCGImage(cgImage: full)
                        self.spriteSheets.setObject(entry, forKey: sheetKey as NSString, cost: entry.cost)
                    }
                } else if let cached = self.spriteSheets.object(forKey: sheetKey as NSString) {
                    full = cached.cgImage
                } else {
                    if let pending = self.sheetTasks[sheetKey] {
                        full = await pending.value
                    } else {
                        let task = Task<CGImage?, Never> {
                            await self.acquireDecodeSlot()
                            defer { self.releaseDecodeSlot() }
                            return await Task.detached {
                                switch source {
                                case .filePath(let p): return Self.decodeFullImage(atPath: p)
                                case .memoryData(let d, _): return Self.decodeFullImage(data: d)
                                }
                            }.value
                        }
                        self.sheetTasks[sheetKey] = task
                        full = await task.value
                        if epoch == self.cacheEpoch { self.sheetTasks[sheetKey] = nil }
                    }
                    if let full, epoch == self.cacheEpoch {
                        let entry = CachedCGImage(cgImage: full)
                        self.spriteSheets.setObject(entry, forKey: sheetKey as NSString, cost: entry.cost)
                    }
                }
                decoded = await Task.detached { full.flatMap { Self.cropThumbnail($0, rect: spriteCropRect, maxPixelSize: maxPixelSize) } }.value
            } else {
                await self.acquireDecodeSlot()
                decoded = await Task.detached {
                    switch source {
                    case .filePath(let p): return Self.decodeImage(atPath: p, maxPixelSize: maxPixelSize)
                    case .memoryData(let d, _): return Self.decodeImage(data: d, maxPixelSize: maxPixelSize)
                    }
                }.value
                self.releaseDecodeSlot()
            }
            if let decoded, let diskURL, epoch == self.cacheEpoch {
                self.scheduleThumbnailWrite(decoded, to: diskURL, epoch: epoch)
            }
            return decoded
        }

        inFlight[cacheKey] = (task, forceRefresh)
        let decoded = await task.value
        return epoch == cacheEpoch ? decoded : nil
    }

    /// Returns only decoded memory entries. Clearing evicts them synchronously
    /// on the actor, and older loads cannot publish after the epoch changes.
    public nonisolated func cachedImage(
        url: String?, localPath: String? = nil, galleryId: Int? = nil, pageIndex: Int? = nil,
        maxPixelSize: Int = 1200, spriteCropRect: CGRect? = nil
    ) -> CGImage? {
        let key = Self.imageKey(url: url, localPath: localPath, galleryId: galleryId,
                                pageIndex: pageIndex, maxPixelSize: maxPixelSize, spriteCropRect: spriteCropRect)
        return memoryCache.cache(maxPixelSize: maxPixelSize).object(forKey: key as NSString)?.cgImage
    }

    fileprivate nonisolated static func imageKey(
        url: String?, localPath: String?, galleryId: Int?, pageIndex: Int?,
        maxPixelSize: Int, spriteCropRect: CGRect?
    ) -> String {
        let source = lookupKey(url: url, localPath: localPath, galleryId: galleryId,
                               pageIndex: pageIndex, urlOnly: spriteCropRect != nil)
        return cacheKey(source: source, spriteRect: spriteCropRect, maxPixelSize: maxPixelSize)
    }

    internal nonisolated static func cacheKey(source: String, spriteRect: CGRect?, maxPixelSize: Int) -> String {
        let crop = spriteRect.map { "\($0.origin.x),\($0.origin.y),\($0.width),\($0.height)" } ?? "none"
        return "\(source)|crop:\(crop)|max:\(maxPixelSize)"
    }

    internal nonisolated static func lookupKey(
        url: String?, localPath: String?, galleryId: Int?, pageIndex: Int?, urlOnly: Bool
    ) -> String {
        let local = localPath ?? ""
        let remote = url ?? ""
        let gallery = urlOnly ? nil : galleryId
        let page = urlOnly ? nil : pageIndex
        return "\(local.utf8.count):\(local)\(remote.utf8.count):\(remote)|gid:\(gallery.map(String.init) ?? "-")|page:\(page.map(String.init) ?? "-")"
    }

    private func resolveSource(
        url: String?, localPath: String?, galleryId: Int?, pageIndex: Int?, forceRefresh: Bool = false
    ) async -> ResolvedImageSource? {
        if let localPath, localPath.hasPrefix("mem://"),
           let data = memoryImageStore[localPath] ?? memoryThumbnailStore[localPath] {
            return .memoryData(data, identity: localPath)
        }
        if !forceRefresh || url?.isEmpty != false {
            if let localPath, !localPath.isEmpty, FileManager.default.fileExists(atPath: localPath) {
                return .filePath(localPath)
            }
        }
        guard let url, !url.isEmpty else { return nil }
        if !forceRefresh, isUrlInCooldown(url) { return nil }
        let key = Self.lookupKey(url: url, localPath: nil, galleryId: galleryId,
                                 pageIndex: pageIndex, urlOnly: false)
        let epoch = cacheEpoch
        if !forceRefresh, let path = resolvedPaths[key], FileManager.default.fileExists(atPath: path) {
            return .filePath(path)
        }
        let pending = resolving[key]
        if let pending, !forceRefresh || pending.forceRefresh { return await pending.task.value }
        let transport = transport
        let task = Task<ResolvedImageSource?, Never> {
            if let pending { _ = await pending.task.value }
            guard epoch == self.cacheEpoch, !Task.isCancelled else { return nil }
            await self.acquireBridgeResolveSlot()
            defer { self.releaseBridgeResolveSlot() }
            guard epoch == self.cacheEpoch, !Task.isCancelled else { return nil }
            var args: [String: any Sendable] = ["url": url]
            if let galleryId { args["galleryId"] = galleryId }
            if let pageIndex { args["pageIndex"] = pageIndex }
            if forceRefresh { args["forceRefresh"] = true }
            let box: BridgeBox
            do {
                box = try await transport.invoke(method: "image.resolveImagePath", arguments: args)
            } catch {
                let desc = error.localizedDescription
                if desc.contains("status code of 404") || desc.contains("404") {
                    await self.recordUrlCooldown(url, duration: 300)
                }
                return nil
            }
            guard let result = try? box.decode(ResolvedImageResult.self) else { return nil }
            if let b64 = result.imageBase64, !b64.isEmpty, let data = Data(base64Encoded: b64) {
                return .memoryData(data, identity: "mem://url/\(key)")
            }
            guard !result.filePath.isEmpty else { return nil }
            return .filePath(result.filePath)
        }
        resolving[key] = (task, forceRefresh)
        let resolved = await task.value
        guard epoch == cacheEpoch else { return nil }
        if resolving[key]?.forceRefresh == forceRefresh {
            resolving[key] = nil
            if case .filePath(let path) = resolved {
                if resolvedPaths.count >= 512 {
                    resolvedPaths.removeAll(keepingCapacity: false)
                }
                resolvedPaths[key] = path
            }
        }
        return resolved
    }

    /// iOS moves the app container on update; a name built from the full path
    /// would orphan every saved thumbnail.
    nonisolated static func withoutContainerPath(_ text: String, home: String = NSHomeDirectory()) -> String {
        #if os(iOS)
        let strip = true
        #else
        let strip = home != NSHomeDirectory()
        #endif
        return strip && !home.isEmpty ? text.replacingOccurrences(of: home, with: "~") : text
    }

    private func thumbnailDiskURL(key: String, sourcePath: String) -> URL? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: sourcePath)
        let stamp = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let identity = Self.withoutContainerPath("\(key)|\(sourcePath)|\(stamp)")
        let hash = SHA256.hash(data: Data(identity.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return thumbnailDirectory?.appendingPathComponent(hash + ".png")
    }

    private nonisolated static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private func scheduleThumbnailWrite(_ image: CGImage, to url: URL, epoch: Int) {
        guard pendingThumbnailWrites < 4 else { return }
        pendingThumbnailWrites += 1
        Task(priority: .utility) {
            defer { pendingThumbnailWrites -= 1 }
            guard epoch == cacheEpoch else { return }
            let png = await Task.detached(priority: .utility) { Self.encodePNG(image) }.value
            if let png, epoch == cacheEpoch { storeThumbnail(png, at: url) }
        }
    }

    private func storeThumbnail(_ png: Data, at url: URL) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: url, options: .atomic)
        if thumbnailWrites.isMultiple(of: 32) { Self.pruneThumbnails(in: directory) }
        thumbnailWrites += 1
    }

    internal nonisolated static func pruneThumbnails(
        in directory: URL, now: Date = Date(), byteLimit: Int = 64 * 1024 * 1024
    ) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys)
        ) else { return }
        let entries = files.filter { $0.pathExtension == "png" }.compactMap { url -> (URL, Date, Int)? in
            guard let values = try? url.resourceValues(forKeys: keys),
                  let size = values.fileSize, let date = values.contentModificationDate else { return nil }
            return (url, date, size)
        }.sorted { $0.1 > $1.1 }
        let oldestAllowed = now.addingTimeInterval(-30 * 24 * 60 * 60)
        var size = 0
        for (url, date, bytes) in entries {
            if date < oldestAllowed || size + bytes > byteLimit {
                try? FileManager.default.removeItem(at: url)
            } else {
                size += bytes
            }
        }
    }

    private nonisolated static func decodeFullImage(atPath path: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private nonisolated static func decodeFullImage(data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    internal nonisolated static func decodeImage(
        data: Data,
        maxPixelSize: Int = 1200,
        cropRect: CGRect? = nil
    ) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        if let cropRect {
            guard let full = decodeFullImage(data: data) else { return nil }
            return cropThumbnail(full, rect: cropRect, maxPixelSize: maxPixelSize)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
        ]
        if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return thumbnail
        }
        return CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        )
    }

    private nonisolated static func cropThumbnail(_ full: CGImage, rect: CGRect, maxPixelSize: Int) -> CGImage? {
        let clamped = rect.intersection(CGRect(x: 0, y: 0, width: full.width, height: full.height))
        guard !clamped.isEmpty, let cropped = full.cropping(to: clamped) else { return nil }
        let scale = min(1, CGFloat(max(1, maxPixelSize)) / max(clamped.width, clamped.height))
        guard let context = CGContext(data: nil, width: max(1, Int((clamped.width * scale).rounded())), height: max(1, Int((clamped.height * scale).rounded())), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage()
    }

    /// Pure off-main-thread `ImageIO` decoder, exposed `internal` for unit tests.
    internal nonisolated static func decodeImage(
        atPath path: String,
        maxPixelSize: Int = 1200,
        cropRect: CGRect? = nil
    ) -> CGImage? {
        let fileURL = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else {
            return nil
        }

        // If cropping a sprite sheet, decode full resolution first so coordinates match.
        if let cropRect {
            guard let full = decodeFullImage(atPath: path) else { return nil }
            return cropThumbnail(full, rect: cropRect, maxPixelSize: maxPixelSize)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
        ]
        if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return thumbnail
        }
        return CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        )
    }
}

/// SwiftUI view that displays an E-Hentai/ExHentai/local image through `NativeImageLoader`.
public struct EHNativeImage: View {
    public let url: String?
    public let localPath: String?
    public let galleryId: Int?
    public let pageIndex: Int?
    public let maxPixelSize: Int
    public let spriteCropRect: CGRect?
    public let contentMode: ContentMode

    @Environment(\.nativeImageLoader) private var imageLoader

    public init(
        url: String?,
        localPath: String? = nil,
        galleryId: Int? = nil,
        pageIndex: Int? = nil,
        maxPixelSize: Int = 900,
        spriteCropRect: CGRect? = nil,
        contentMode: ContentMode = .fill
    ) {
        self.url = url
        self.localPath = localPath
        self.galleryId = galleryId
        self.pageIndex = pageIndex
        self.maxPixelSize = maxPixelSize
        self.spriteCropRect = spriteCropRect
        self.contentMode = contentMode
    }

    public var body: some View {
        if let imageLoader {
            EHNativeImageContent(
                url: url,
                localPath: localPath,
                galleryId: galleryId,
                pageIndex: pageIndex,
                maxPixelSize: maxPixelSize,
                spriteCropRect: spriteCropRect,
                contentMode: contentMode,
                imageLoader: imageLoader,
                cacheGeneration: imageLoader.cacheGeneration
            )
        } else {
            Image(systemName: "photo")
                .foregroundStyle(.tertiary)
        }
    }
}

private struct EHNativeImageContent: View {
    let url: String?
    let localPath: String?
    let galleryId: Int?
    let pageIndex: Int?
    let maxPixelSize: Int
    let spriteCropRect: CGRect?
    let contentMode: ContentMode
    let imageLoader: NativeImageLoader
    @ObservedObject var cacheGeneration: NativeImageCacheGeneration

    @Environment(\.locale) private var locale
    @State private var result: (request: RequestID, image: CGImage?)?
    @State private var loadingRequest: RequestID?
    @State private var retryNonce: Int = 0

    private struct RequestID: Equatable {
        let loader: ObjectIdentifier
        let key: String
        let retryNonce: Int
        let cacheGeneration: Int
    }

    var body: some View {
        let request = RequestID(
            loader: ObjectIdentifier(imageLoader),
            key: NativeImageLoader.imageKey(url: url, localPath: localPath, galleryId: galleryId,
                                            pageIndex: pageIndex, maxPixelSize: maxPixelSize,
                                            spriteCropRect: spriteCropRect),
            retryNonce: retryNonce,
            cacheGeneration: cacheGeneration.value
        )
        let cached = cachedImage
        let displayed = cached ?? (result?.request == request ? result?.image : nil)
        Color.clear
            .overlay {
                if let cgImage = displayed {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                } else {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.12))
                        .overlay {
                            if loadingRequest == request {
                                ProgressView()
                                    .controlSize(.small)
                            } else if result?.request == request, url?.isEmpty == false {
                                Button {
                                    retryNonce += 1
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                        .foregroundStyle(.secondary)
                                        .padding(8)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(JHL10n(locale: locale.identifier).t("retry"))
                            } else {
                                Image(systemName: "photo")
                                    .foregroundStyle(.tertiary)
                            }
                        }
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: request) {
                guard !Task.isCancelled else { return }
                if request.retryNonce == 0, let cached = cachedImage {
                    result = (request, cached)
                    loadingRequest = nil
                    return
                }
                loadingRequest = request
                let loaded = await imageLoader.loadImage(
                    url: url,
                    localPath: localPath,
                    galleryId: galleryId,
                    pageIndex: pageIndex,
                    maxPixelSize: maxPixelSize,
                    spriteCropRect: spriteCropRect,
                    forceRefresh: request.retryNonce > 0
                )
                guard !Task.isCancelled else { return }
                result = (request, loaded)
                loadingRequest = nil
            }
    }

    private var cachedImage: CGImage? {
        imageLoader.cachedImage(url: url, localPath: localPath, galleryId: galleryId,
                                pageIndex: pageIndex, maxPixelSize: maxPixelSize, spriteCropRect: spriteCropRect)
    }
}

private struct NativeImageLoaderKey: EnvironmentKey {
    static let defaultValue: NativeImageLoader? = nil
}

public extension EnvironmentValues {
    var nativeImageLoader: NativeImageLoader? {
        get { self[NativeImageLoaderKey.self] }
        set { self[NativeImageLoaderKey.self] = newValue }
    }
}
