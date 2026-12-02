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
}

/// Asynchronous image resolver and off-main-thread `ImageIO` decoder backed by `NSCache`.
///
/// SwiftUI never hits E-Hentai/ExHentai directly with `AsyncImage(url:)`; every remote URL
/// is resolved through Dart's `image.resolveImagePath` RPC (preserving cookies, proxy,
/// domain fronting, and disk cache) and decoded off the main thread via `ImageIO`.
public actor NativeImageLoader {
    private let transport: any NativeBridgeTransport
    private nonisolated let memoryCache = ImageMemoryCache()
    private var cache: NSCache<NSString, CachedCGImage> { memoryCache.images }
    private var thumbnailWrites = 0
    private var cacheEpoch = 0
    private let thumbnailDirectory: URL?
    private var sheetTasks: [String: Task<CGImage?, Never>] = [:]
    private let spriteSheets = NSCache<NSString, CachedCGImage>()
    private var resolvedPaths: [String: String] = [:]
    private var resolving: [String: Task<String?, Never>] = [:]
    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    public init(
        transport: any NativeBridgeTransport,
        countLimit: Int = 250,
        totalCostLimit: Int = 128 * 1024 * 1024,
        thumbnailDirectory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("JHenTaiNativeThumbnails", isDirectory: true)
    ) {
        self.transport = transport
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
        if let thumbnailDirectory { try? FileManager.default.removeItem(at: thumbnailDirectory) }
        cache.removeAllObjects()
        memoryCache.thumbnails.removeAllObjects()
        spriteSheets.removeAllObjects()
        resolvedPaths.removeAll()
    }

    /// Loads and decodes a `CGImage` from either a known local file path or via
    /// `image.resolveImagePath` over the bridge.
    public func loadImage(
        url: String?,
        localPath: String? = nil,
        galleryId: Int? = nil,
        pageIndex: Int? = nil,
        maxPixelSize: Int = 1200,
        spriteCropRect: CGRect? = nil
    ) async -> CGImage? {
        guard localPath?.isEmpty == false || url?.isEmpty == false else { return nil }
        let lookup = Self.lookupKey(url: url, localPath: localPath, galleryId: galleryId,
                                    pageIndex: pageIndex, urlOnly: spriteCropRect != nil)
        let epoch = cacheEpoch

        let cache = maxPixelSize <= 220 ? memoryCache.thumbnails : self.cache
        let cacheKey = Self.cacheKey(source: lookup, spriteRect: spriteCropRect, maxPixelSize: maxPixelSize)

        if let cached = cache.object(forKey: cacheKey as NSString) {
            return cached.cgImage
        }

        if let existingTask = inFlight[cacheKey] {
            let value = await existingTask.value
            return epoch == cacheEpoch ? value : nil
        }

        let task = Task<CGImage?, Never> {
            guard let filePath = await self.resolvePath(
                url: url, localPath: localPath, galleryId: spriteCropRect == nil ? galleryId : nil,
                pageIndex: spriteCropRect == nil ? pageIndex : nil
            ), epoch == self.cacheEpoch else { return nil }
            // Dart already maintains the original-file disk cache. Persist only small
            // decoded/cropped derivatives here, keyed by source + crop + resolution.
            let isTransientLanPage = URL(fileURLWithPath: filePath).lastPathComponent.hasPrefix("lan-reader-")
            let diskURL = maxPixelSize <= 220 && !isTransientLanPage
                ? self.thumbnailDiskURL(key: cacheKey, sourcePath: filePath) : nil
            if let diskURL, FileManager.default.fileExists(atPath: diskURL.path), let cached = await Task.detached(operation: {
                Self.decodeImage(atPath: diskURL.path, maxPixelSize: maxPixelSize)
            }).value { return cached }

            let decoded: CGImage?
            if let spriteCropRect {
                let full: CGImage?
                if let cached = self.spriteSheets.object(forKey: filePath as NSString) {
                    full = cached.cgImage
                } else {
                    if let pending = self.sheetTasks[filePath] {
                        full = await pending.value
                    } else {
                        let task = Task.detached { Self.decodeFullImage(atPath: filePath) }
                        self.sheetTasks[filePath] = task
                        full = await task.value
                        if epoch == self.cacheEpoch { self.sheetTasks[filePath] = nil }
                    }
                    if let full, epoch == self.cacheEpoch {
                        let entry = CachedCGImage(cgImage: full)
                        self.spriteSheets.setObject(entry, forKey: filePath as NSString, cost: entry.cost)
                    }
                }
                decoded = await Task.detached { full.flatMap { Self.cropThumbnail($0, rect: spriteCropRect, maxPixelSize: maxPixelSize) } }.value
            } else {
                decoded = await Task.detached { Self.decodeImage(atPath: filePath, maxPixelSize: maxPixelSize) }.value
            }
            if let decoded, let diskURL, epoch == self.cacheEpoch {
                let png = await Task.detached { Self.encodePNG(decoded) }.value
                if let png, epoch == self.cacheEpoch {
                    self.storeThumbnail(png, at: diskURL)
                }
            }
            return decoded
        }

        inFlight[cacheKey] = task
        let decoded = await task.value
        guard epoch == cacheEpoch else { return nil }
        inFlight[cacheKey] = nil

        if let decoded {
            let entry = CachedCGImage(cgImage: decoded)
            cache.setObject(entry, forKey: cacheKey as NSString, cost: entry.cost)
        }
        return decoded
    }

    public nonisolated func cachedImage(url: String?, localPath: String?, galleryId: Int? = nil, pageIndex: Int? = nil, maxPixelSize: Int, spriteCropRect: CGRect?) -> CGImage? {
        let lookup = Self.lookupKey(url: url, localPath: localPath, galleryId: galleryId,
                                    pageIndex: pageIndex, urlOnly: spriteCropRect != nil)
        let key = Self.cacheKey(source: lookup, spriteRect: spriteCropRect, maxPixelSize: maxPixelSize)
        let images = maxPixelSize <= 220 ? memoryCache.thumbnails : memoryCache.images
        return images.object(forKey: key as NSString)?.cgImage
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

    private func resolvePath(url: String?, localPath: String?, galleryId: Int?, pageIndex: Int?) async -> String? {
        if let localPath, !localPath.isEmpty, FileManager.default.fileExists(atPath: localPath) { return localPath }
        guard let url, !url.isEmpty else { return nil }
        let key = Self.lookupKey(url: url, localPath: nil, galleryId: galleryId,
                                 pageIndex: pageIndex, urlOnly: false)
        let epoch = cacheEpoch
        if let path = resolvedPaths[key], FileManager.default.fileExists(atPath: path) { return path }
        if let pending = resolving[key] { return await pending.value }
        let transport = transport
        let task = Task<String?, Never> {
            var args: [String: any Sendable] = ["url": url]
            if let galleryId { args["galleryId"] = galleryId }
            if let pageIndex { args["pageIndex"] = pageIndex }
            guard let box = try? await transport.invoke(method: "image.resolveImagePath", arguments: args),
                  let result = try? box.decode(ResolvedImageResult.self), !result.filePath.isEmpty else { return nil }
            return result.filePath
        }
        resolving[key] = task
        let path = await task.value
        guard epoch == cacheEpoch else { return nil }
        resolving[key] = nil
        if let path { resolvedPaths[key] = path }
        return path
    }

    private func thumbnailDiskURL(key: String, sourcePath: String) -> URL? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: sourcePath)
        let stamp = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let hash = SHA256.hash(data: Data("\(key)|\(sourcePath)|\(stamp)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        return thumbnailDirectory?.appendingPathComponent(hash + ".png")
    }

    private nonisolated static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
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
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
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
    @State private var cgImage: CGImage?
    @State private var isLoading = false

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
        Color.clear
            .overlay {
                if let cgImage = imageLoader?.cachedImage(url: url, localPath: localPath, galleryId: galleryId, pageIndex: pageIndex, maxPixelSize: maxPixelSize, spriteCropRect: spriteCropRect) ?? cgImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                } else {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.12))
                        .overlay {
                            if isLoading {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "photo")
                                    .foregroundStyle(.tertiary)
                            }
                        }
                }
            }
            .clipped()
            .task(id: taskKey) {
            guard let imageLoader else { return }
            cgImage = imageLoader.cachedImage(url: url, localPath: localPath, galleryId: galleryId, pageIndex: pageIndex, maxPixelSize: maxPixelSize, spriteCropRect: spriteCropRect)
            isLoading = cgImage == nil
            let loaded = await imageLoader.loadImage(
                url: url,
                localPath: localPath,
                galleryId: galleryId,
                pageIndex: pageIndex,
                maxPixelSize: maxPixelSize,
                spriteCropRect: spriteCropRect
            )
            if !Task.isCancelled {
                cgImage = loaded
                isLoading = false
            }
        }
    }

    private var taskKey: String {
        let crop = spriteCropRect.map { "\($0.origin.x),\($0.origin.y),\($0.width),\($0.height)" } ?? ""
        return NativeImageLoader.lookupKey(url: url, localPath: localPath, galleryId: galleryId, pageIndex: pageIndex, urlOnly: spriteCropRect != nil) + "|\(crop)|\(maxPixelSize)"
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
