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

/// Asynchronous image resolver and off-main-thread `ImageIO` decoder backed by `NSCache`.
///
/// SwiftUI never hits E-Hentai/ExHentai directly with `AsyncImage(url:)`; every remote URL
/// is resolved through Dart's `image.resolveImagePath` RPC (preserving cookies, proxy,
/// domain fronting, and disk cache) and decoded off the main thread via `ImageIO`.
public actor NativeImageLoader {
    private let transport: any NativeBridgeTransport
    private let cache = NSCache<NSString, CachedCGImage>()
    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    public init(
        transport: any NativeBridgeTransport,
        countLimit: Int = 250,
        totalCostLimit: Int = 128 * 1024 * 1024
    ) {
        self.transport = transport
        self.cache.countLimit = countLimit
        self.cache.totalCostLimit = totalCostLimit
    }

    public func clearCache() {
        cache.removeAllObjects()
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
        let baseKey = localPath ?? url ?? ""
        guard !baseKey.isEmpty else { return nil }

        let cropSuffix: String
        if let rect = spriteCropRect {
            cropSuffix = "|crop:\(Int(rect.origin.x)),\(Int(rect.origin.y)),\(Int(rect.width)),\(Int(rect.height))"
        } else {
            cropSuffix = "|max:\(maxPixelSize)"
        }
        let cacheKey = baseKey + cropSuffix

        if let cached = cache.object(forKey: cacheKey as NSString) {
            return cached.cgImage
        }

        if let existingTask = inFlight[cacheKey] {
            return await existingTask.value
        }

        let transport = self.transport
        let task = Task<CGImage?, Never> {
            let resolvedPath: String?
            if let localPath, !localPath.isEmpty, FileManager.default.fileExists(atPath: localPath) {
                resolvedPath = localPath
            } else if let url, !url.isEmpty {
                var args: [String: any Sendable] = ["url": url]
                if let galleryId { args["galleryId"] = galleryId }
                if let pageIndex { args["pageIndex"] = pageIndex }
                if let box = try? await transport.invoke(method: "image.resolveImagePath", arguments: args),
                   let result = try? box.decode(ResolvedImageResult.self),
                   !result.filePath.isEmpty {
                    resolvedPath = result.filePath
                } else {
                    resolvedPath = nil
                }
            } else {
                resolvedPath = nil
            }

            guard let filePath = resolvedPath else { return nil }
            return Self.decodeImage(atPath: filePath, maxPixelSize: maxPixelSize, cropRect: spriteCropRect)
        }

        inFlight[cacheKey] = task
        let decoded = await task.value
        inFlight[cacheKey] = nil

        if let decoded {
            let entry = CachedCGImage(cgImage: decoded)
            cache.setObject(entry, forKey: cacheKey as NSString, cost: entry.cost)
        }
        return decoded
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
            let options: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceShouldCache: false,
            ]
            guard let fullImage = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            let clamped = cropRect.intersection(
                CGRect(x: 0, y: 0, width: fullImage.width, height: fullImage.height)
            )
            guard !clamped.isEmpty else { return fullImage }
            return fullImage.cropping(to: clamped) ?? fullImage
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
                if let cgImage {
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
            isLoading = true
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
        return "\(localPath ?? "")|\(url ?? "")|\(pageIndex ?? -1)|\(crop)"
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
