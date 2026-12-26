import CoreGraphics
import SwiftUI

/// Full-screen zoomable single-image viewer (used for gallery covers and standalone images)
/// with Liquid Glass controls and native share support.
@available(iOS 26.0, macOS 26.0, *)
public struct SingleImageView: View {
    public let title: String
    public let url: String?
    public let localPath: String?
    public let galleryId: Int?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.nativeImageLoader) private var imageLoader
    @Environment(\.duoLayoutMetrics) private var duo
    @Environment(\.nativeBridgeClient) private var bridgeClient

    /// Use the app's selected language (not just the system locale) for error text.
    private var l10n: JHL10n { bridgeClient?.l10n ?? JHL10n() }

    @State private var cgImage: CGImage?
    @State private var resolvedURL: URL?
    @State private var loadFailed = false
    @State private var loadAttempt = 0
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    public init(
        title: String,
        url: String?,
        localPath: String? = nil,
        galleryId: Int? = nil
    ) {
        self.title = title
        self.url = url
        self.localPath = localPath
        self.galleryId = galleryId
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { proxy in
                ZStack {
                    if let cgImage {
                        Image(decorative: cgImage, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .scaleEffect(scale)
                            .offset(offset)
                            .gesture(
                                MagnifyGesture()
                                    .onChanged { value in
                                        let next = min(5.0, max(1.0, lastScale * value.magnification))
                                        scale = next
                                        offset = clampedOffset(offset, in: proxy.size, scale: next)
                                    }
                                    .onEnded { _ in
                                        if scale < 1.05 {
                                            withAnimation(.spring(duration: 0.2)) {
                                                scale = 1.0
                                                offset = .zero
                                                lastOffset = .zero
                                            }
                                        } else {
                                            let clamped = clampedOffset(offset, in: proxy.size, scale: scale)
                                            offset = clamped
                                            lastOffset = clamped
                                        }
                                        lastScale = scale
                                    }
                            )
                            .simultaneousGesture(
                                scale > 1.05
                                    ? DragGesture()
                                        .onChanged { value in
                                            offset = clampedOffset(
                                                CGSize(
                                                    width: lastOffset.width + value.translation.width,
                                                    height: lastOffset.height + value.translation.height
                                                ),
                                                in: proxy.size,
                                                scale: scale
                                            )
                                        }
                                        .onEnded { _ in
                                            lastOffset = clampedOffset(offset, in: proxy.size, scale: scale)
                                            offset = lastOffset
                                        }
                                    : nil
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(.spring(duration: 0.25)) {
                                    if scale > 1.05 {
                                        scale = 1.0
                                        lastScale = 1.0
                                        offset = .zero
                                        lastOffset = .zero
                                    } else {
                                        scale = 2.4
                                        lastScale = 2.4
                                    }
                                }
                            }
                    } else if loadFailed {
                        VStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.title2)
                                .foregroundStyle(.orange)
                            Text(l10n.t("statusFailed"))
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.8))
                            Button(l10n.t("retry")) {
                                loadAttempt += 1
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    } else {
                        ProgressView()
                            .tint(.white)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .ignoresSafeArea()

            VStack {
                HStack(spacing: 12) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .padding(10)
                            .jhTouchTarget(outset: 4)
                    }
                    .jhGlassCapsule(interactive: true)
                    .accessibilityLabel(l10n.t("close"))

                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .jhGlassCapsule()

                    Spacer()

                    if let resolvedURL {
                        ShareLink(item: resolvedURL) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .padding(10)
                        }
                        .jhGlassCapsule(interactive: true)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()
            }
        }
        #if os(macOS)
        // A sheet has no size of its own and would collapse around GeometryReader.
        .frame(minWidth: 560, idealWidth: 900, minHeight: 480, idealHeight: 720)
        #endif
        .task(id: loadAttempt) {
            loadFailed = false
            cgImage = nil
            if let localPath, FileManager.default.fileExists(atPath: localPath) {
                resolvedURL = URL(fileURLWithPath: localPath)
            }
            let decoded = await imageLoader?.loadImage(
                url: url,
                localPath: localPath,
                galleryId: galleryId,
                maxPixelSize: 2800
            )
            if !Task.isCancelled {
                cgImage = decoded
                loadFailed = decoded == nil
            }
        }
    }

    private func clampedOffset(_ proposed: CGSize, in size: CGSize, scale: CGFloat) -> CGSize {
        let maxX = max(0, size.width * (scale - 1) / 2)
        let maxY = max(0, size.height * (scale - 1) / 2)
        return CGSize(
            width: min(maxX, max(-maxX, proposed.width)),
            height: min(maxY, max(-maxY, proposed.height))
        )
    }
}
