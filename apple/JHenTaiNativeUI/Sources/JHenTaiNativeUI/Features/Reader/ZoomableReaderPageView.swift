import CoreGraphics
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// Zoomable single page surface supporting pinch zoom, double-tap zoom, pan when zoomed,
/// translated text bubble overlays, AI processing progress pill, natural-aspect vertical mode,
/// long-press share/save, and tap-zone navigation without ever using raw `AsyncImage(url:)`.
@available(iOS 26.0, macOS 26.0, *)
public struct ZoomableReaderPageView: View {
    public let pageIndex: Int
    public let pageState: ReaderPageLoadState
    public let mode: ReaderMode
    public let doubleTapZoomEnabled: Bool
    public let enableTappingToTurnPage: Bool
    public let reverseTurnPageDirection: Bool
    public let isVerticalFit: Bool
    public let showTranslationOverlay: Bool
    public let retryLabel: String
    public let aiProcessingLabel: String?
    public let shareLabel: String
    public let saveLabel: String
    public let onRetry: () -> Void
    public let onTapZone: ((ReaderTapZone) -> Void)?
    public let onSaveImage: ((String) -> Void)?

    @Environment(\.nativeImageLoader) private var imageLoader
    @State private var cgImage: CGImage?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    public init(
        pageIndex: Int,
        pageState: ReaderPageLoadState,
        mode: ReaderMode,
        doubleTapZoomEnabled: Bool = true,
        enableTappingToTurnPage: Bool = true,
        reverseTurnPageDirection: Bool = false,
        isVerticalFit: Bool = false,
        showTranslationOverlay: Bool = true,
        retryLabel: String? = nil,
        aiProcessingLabel: String? = nil,
        shareLabel: String? = nil,
        saveLabel: String? = nil,
        onRetry: @escaping () -> Void,
        onTapZone: ((ReaderTapZone) -> Void)? = nil,
        onSaveImage: ((String) -> Void)? = nil
    ) {
        let fallback = JHL10n()
        self.pageIndex = pageIndex
        self.pageState = pageState
        self.mode = mode
        self.doubleTapZoomEnabled = doubleTapZoomEnabled
        self.enableTappingToTurnPage = enableTappingToTurnPage
        self.reverseTurnPageDirection = reverseTurnPageDirection
        self.isVerticalFit = isVerticalFit
        self.showTranslationOverlay = showTranslationOverlay
        self.retryLabel = retryLabel ?? fallback.t("retry")
        self.aiProcessingLabel = aiProcessingLabel
        self.shareLabel = shareLabel ?? fallback.t("shareCurrentPage")
        self.saveLabel = saveLabel ?? fallback.t("saveImageToPhotos")
        self.onRetry = onRetry
        self.onTapZone = onTapZone
        self.onSaveImage = onSaveImage
    }

    public var body: some View {
        Group {
            if isVerticalFit {
                verticalFitBody
            } else {
                pagedFitBody
            }
        }
        .task(id: decodeKey) {
            guard case .loaded(let dto) = pageState, let imageLoader else {
                cgImage = nil
                return
            }
            let decoded = await imageLoader.loadImage(
                url: dto.imageUrl,
                localPath: dto.filePath,
                maxPixelSize: 2800
            )
            if !Task.isCancelled {
                cgImage = decoded
            }
        }
    }

    // MARK: - Paged (Single / Double) Surface

    private var pagedFitBody: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black

                switch pageState {
                case .idle, .loading:
                    loadingPlaceholder

                case .failed(let message):
                    errorPlaceholder(message: message)

                case .loaded(let dto):
                    if let cgImage {
                        let fittedRect = aspectFitRect(
                            imageSize: CGSize(width: cgImage.width, height: cgImage.height),
                            in: proxy.size
                        )
                        ZStack(alignment: .topLeading) {
                            Image(decorative: cgImage, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: proxy.size.width, height: proxy.size.height)

                            if showTranslationOverlay, let blocks = dto.translatedBlocks, !blocks.isEmpty {
                                translatedBlocksOverlay(blocks: blocks, imageRect: fittedRect)
                            }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .scaleEffect(scale)
                        .offset(offset)
                        .gesture(magnifyGesture)
                        .simultaneousGesture(scale > 1.01 ? dragGesture(in: proxy.size) : nil)
                        .overlay(alignment: .bottomTrailing) {
                            aiStatusBadges(for: dto)
                        }
                        .contextMenu {
                            imageContextMenu(filePath: dto.filePath)
                        }
                    } else {
                        loadingPlaceholder
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard doubleTapZoomEnabled else { return }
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
            .gesture(
                SpatialTapGesture(count: 1)
                    .onEnded { value in
                        guard let onTapZone else { return }
                        let width = max(1, proxy.size.width)
                        let zone = ReaderTapZone.resolve(
                            normalizedX: value.location.x / width,
                            mode: mode,
                            enableTappingToTurnPage: enableTappingToTurnPage,
                            reverseTurnPageDirection: reverseTurnPageDirection
                        )
                        onTapZone(zone)
                    },
                including: onTapZone != nil ? .all : .subviews
            )
        }
    }

    // MARK: - Vertical Webtoon Surface (Natural Aspect Ratio)

    private var verticalFitBody: some View {
        ZStack {
            Color.black

            switch pageState {
            case .idle, .loading:
                loadingPlaceholder
                    .frame(maxWidth: .infinity)
                    .aspectRatio(0.71, contentMode: .fit)

            case .failed(let message):
                errorPlaceholder(message: message)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 280)

            case .loaded(let dto):
                if let cgImage {
                    let ratio = CGFloat(cgImage.width) / max(1, CGFloat(cgImage.height))
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .overlay {
                            if showTranslationOverlay, let blocks = dto.translatedBlocks, !blocks.isEmpty {
                                GeometryReader { imgProxy in
                                    let rect = CGRect(origin: .zero, size: imgProxy.size)
                                    translatedBlocksOverlay(blocks: blocks, imageRect: rect)
                                }
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            aiStatusBadges(for: dto)
                        }
                        .aspectRatio(ratio, contentMode: .fit)
                        .contextMenu {
                            imageContextMenu(filePath: dto.filePath)
                        }
                } else {
                    loadingPlaceholder
                        .frame(maxWidth: .infinity)
                        .aspectRatio(dto.resolvedAspectRatio ?? 0.71, contentMode: .fit)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onTapZone?(.toggleHUD)
        }
    }

    // MARK: - Subviews

    private var loadingPlaceholder: some View {
        VStack(spacing: 10) {
            if let aiProcessingLabel {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text(aiProcessingLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .jhGlassCapsule()
            } else {
                ProgressView()
                    .tint(.white)
            }
            Text("\(pageIndex + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.65))
        }
    }

    private func errorPlaceholder(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            Button(retryLabel, action: onRetry)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private func aiStatusBadges(for dto: ReaderPageImageDTO) -> some View {
        let showAIBadge = showTranslationOverlay && dto.isTranslated
        if dto.isSuperResolved || showAIBadge {
            HStack(spacing: 6) {
                if dto.isSuperResolved {
                    Text("SR")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .jhGlassCapsule()
                }
                if showAIBadge {
                    Text("AI")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .jhGlassCapsule()
                }
            }
            .padding(10)
        }
    }

    @ViewBuilder
    private func translatedBlocksOverlay(blocks: [TranslatedTextBlockDTO], imageRect: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(blocks) { block in
                let bx = imageRect.minX + CGFloat(block.x) * imageRect.width
                let by = imageRect.minY + CGFloat(block.y) * imageRect.height
                let bw = max(28, CGFloat(block.width) * imageRect.width)
                let bh = max(20, CGFloat(block.height) * imageRect.height)

                Text(block.text)
                    .font(.system(size: max(10, min(16, bh * 0.28)), weight: .medium))
                    .foregroundStyle(.black)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.45)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .frame(width: bw, height: bh)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.92))
                    )
                    .position(x: bx + bw / 2, y: by + bh / 2)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func imageContextMenu(filePath: String) -> some View {
        let fileURL = URL(fileURLWithPath: filePath)
        ShareLink(item: fileURL) {
            Label(shareLabel, systemImage: "square.and.arrow.up")
        }
        if let onSaveImage {
            Button {
                onSaveImage(filePath)
            } label: {
                Label(saveLabel, systemImage: "square.and.arrow.down")
            }
        }
    }

    private func aspectFitRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scaleFactor = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let width = imageSize.width * scaleFactor
        let height = imageSize.height * scaleFactor
        let x = (containerSize.width - width) / 2
        let y = (containerSize.height - height) / 2
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private var decodeKey: String {
        if case .loaded(let dto) = pageState {
            // Only re-decode when the underlying file path actually changes so adding
            // translatedBlocks in-place never flickers or reloads the displayed image.
            return dto.filePath
        }
        return "none-\(pageIndex)"
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let next = lastScale * value.magnification
                scale = min(5.0, max(1.0, next))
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
    }

    private func dragGesture(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let maxX = max(0, (size.width * (scale - 1)) / 2)
                let maxY = max(0, (size.height * (scale - 1)) / 2)
                let proposedX = lastOffset.width + value.translation.width
                let proposedY = lastOffset.height + value.translation.height
                offset = CGSize(
                    width: min(maxX, max(-maxX, proposedX)),
                    height: min(maxY, max(-maxY, proposedY))
                )
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }
}

public enum ReaderPageLoadState: Sendable, Equatable {
    case idle
    case loading
    case loaded(ReaderPageImageDTO)
    case failed(String)

    public var loadedFilePath: String? {
        if case .loaded(let dto) = self { return dto.filePath }
        return nil
    }
}
