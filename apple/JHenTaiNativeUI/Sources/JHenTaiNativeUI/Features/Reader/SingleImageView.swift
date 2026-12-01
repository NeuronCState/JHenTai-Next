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

    @State private var cgImage: CGImage?
    @State private var resolvedURL: URL?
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
                                        scale = min(5.0, max(1.0, lastScale * value.magnification))
                                    }
                                    .onEnded { _ in
                                        if scale < 1.05 {
                                            withAnimation(.spring(duration: 0.2)) {
                                                scale = 1.0
                                                offset = .zero
                                                lastOffset = .zero
                                            }
                                        }
                                        lastScale = scale
                                    }
                            )
                            .simultaneousGesture(
                                scale > 1.05
                                    ? DragGesture()
                                        .onChanged { value in
                                            offset = CGSize(
                                                width: lastOffset.width + value.translation.width,
                                                height: lastOffset.height + value.translation.height
                                            )
                                        }
                                        .onEnded { _ in lastOffset = offset }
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
                    }
                    .jhGlassCapsule(interactive: true)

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
        .task {
            if let localPath, FileManager.default.fileExists(atPath: localPath) {
                resolvedURL = URL(fileURLWithPath: localPath)
            }
            if let imageLoader {
                cgImage = await imageLoader.loadImage(
                    url: url,
                    localPath: localPath,
                    galleryId: galleryId,
                    maxPixelSize: 2800
                )
            }
        }
    }
}
