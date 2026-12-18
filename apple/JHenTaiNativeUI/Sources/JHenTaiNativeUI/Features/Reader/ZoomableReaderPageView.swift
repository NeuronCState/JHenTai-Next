import CoreGraphics
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

public struct ReaderPageTransform: Equatable {
    var scale: CGFloat = 1
    var offset: CGSize = .zero
}

public enum ReaderPageFitMode: Equatable {
    case paged(horizontalAlignment: HorizontalAlignment = .center)
    case verticalContinuous
    case horizontalContinuous(viewportHeight: CGFloat)
}

/// Zoomable single page surface supporting pinch zoom, double-tap zoom, pan when zoomed,
/// translated text bubble overlays, AI processing progress pill, natural-aspect vertical/horizontal
/// continuous modes, long-press share/save, and tap-zone navigation without ever using raw `AsyncImage(url:)`.
@available(iOS 26.0, macOS 26.0, *)
public struct ZoomableReaderPageView: View {
    static let decodePixelLimit = 2800
    public let pageIndex: Int
    public let pageState: ReaderPageLoadState
    public let mode: ReaderMode
    public let doubleTapZoomEnabled: Bool
    public let doubleTapZoomScale: CGFloat
    public let readerBackground: Color
    public let enableTappingToTurnPage: Bool
    public let reverseTurnPageDirection: Bool
    public let fitMode: ReaderPageFitMode
    public let showTranslationOverlay: Bool
    public let cachedPreview: CGImage?
    public let retryLabel: String
    public let aiProcessingLabel: String?
    public let shareLabel: String
    public let saveLabel: String
    public let recognizesTaps: Bool
    public let imageLoadFailedLabel: String
    public let onRetry: () -> Void
    public let onTapZone: ((ReaderTapZone) -> Void)?
    public let onSaveImage: ((String) -> Void)?

    @Environment(\.nativeImageLoader) private var imageLoader
    @State private var cgImage: CGImage?
    @State private var decodedPath: String?
    @State private var decodeFailed = false
    @State private var decodeAttempt = 0
    @Binding private var transform: ReaderPageTransform
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var dragTranslation: CGSize = .zero
    private var readerForeground: Color { readerBackground == .white ? .black : .white }

    private var scale: CGFloat { min(5, max(1, transform.scale * magnification)) }

    private func offset(in size: CGSize, translation: CGSize) -> CGSize {
        let maxX = size.width * (scale - 1) / 2
        let maxY = size.height * (scale - 1) / 2
        return CGSize(
            width: min(maxX, max(-maxX, transform.offset.width + translation.width)),
            height: min(maxY, max(-maxY, transform.offset.height + translation.height))
        )
    }

    public init(
        pageIndex: Int,
        pageState: ReaderPageLoadState,
        transform: Binding<ReaderPageTransform>,
        mode: ReaderMode,
        doubleTapZoomEnabled: Bool = true,
        doubleTapZoomScale: CGFloat = 2.5,
        readerBackground: Color = .black,
        enableTappingToTurnPage: Bool = true,
        reverseTurnPageDirection: Bool = false,
        fitMode: ReaderPageFitMode? = nil,
        isVerticalFit: Bool = false,
        showTranslationOverlay: Bool = true,
        cachedPreview: CGImage? = nil,
        retryLabel: String? = nil,
        aiProcessingLabel: String? = nil,
        shareLabel: String? = nil,
        saveLabel: String? = nil,
        recognizesTaps: Bool = true,
        imageLoadFailedLabel: String? = nil,
        onRetry: @escaping () -> Void,
        onTapZone: ((ReaderTapZone) -> Void)? = nil,
        onSaveImage: ((String) -> Void)? = nil
    ) {
        let fallback = JHL10n()
        self.pageIndex = pageIndex
        self.pageState = pageState
        self._transform = transform
        self.mode = mode
        self.doubleTapZoomEnabled = doubleTapZoomEnabled
        self.doubleTapZoomScale = doubleTapZoomScale
        self.readerBackground = readerBackground
        self.enableTappingToTurnPage = enableTappingToTurnPage
        self.reverseTurnPageDirection = reverseTurnPageDirection
        self.fitMode = fitMode ?? (isVerticalFit ? .verticalContinuous : .paged())
        self.showTranslationOverlay = showTranslationOverlay
        self.cachedPreview = cachedPreview
        self.retryLabel = retryLabel ?? fallback.t("retry")
        self.aiProcessingLabel = aiProcessingLabel
        self.shareLabel = shareLabel ?? fallback.t("shareCurrentPage")
        self.saveLabel = saveLabel ?? fallback.t("saveImageToPhotos")
        self.recognizesTaps = recognizesTaps
        self.imageLoadFailedLabel = imageLoadFailedLabel ?? fallback.t("statusFailed")
        self.onRetry = onRetry
        self.onTapZone = onTapZone
        self.onSaveImage = onSaveImage
    }

    public var body: some View {
        Group {
            switch fitMode {
            case .verticalContinuous:
                verticalFitBody
            case .horizontalContinuous(let viewportHeight):
                horizontalContinuousFitBody(viewportHeight: viewportHeight)
            case .paged(let horizontalAlignment):
                pagedFitBody(horizontalAlignment: horizontalAlignment)
            }
        }
        .task(id: decodeKey) {
            decodeFailed = false
            guard case .loaded(let dto) = pageState, let imageLoader else {
                cgImage = nil
                decodedPath = nil
                return
            }
            var path = dto.displayPath(showTranslation: showTranslationOverlay)
            let fallbackURL = dto.imageUrl
            if path.isEmpty, fallbackURL?.isEmpty != false {
                cgImage = nil
                decodedPath = nil
                decodeFailed = true
                return
            }
            var decoded = path.isEmpty
                ? nil
                : await imageLoader.loadImage(url: nil, localPath: path, maxPixelSize: Self.decodePixelLimit)
            if decoded == nil, !Task.isCancelled {
                path = dto.filePath
                decoded = await imageLoader.loadImage(url: fallbackURL, localPath: path, maxPixelSize: Self.decodePixelLimit)
            }
            if !Task.isCancelled {
                cgImage = decoded
                decodedPath = decoded == nil ? nil : path
                decodeFailed = decoded == nil
            }
        }
    }

    // MARK: - Paged (Single / Double) Surface

    private func pagedFitBody(horizontalAlignment: HorizontalAlignment) -> some View {
        GeometryReader { proxy in
            ZStack {
                readerBackground

                switch pageState {
                case .idle, .loading:
                    loadingPlaceholder

                case .failed(let message):
                    errorPlaceholder(message: message)

                case .loaded(let dto):
                    if decodeFailed {
                        errorPlaceholder(message: imageLoadFailedLabel)
                    } else if let cgImage, showsDecodedImage(for: dto) {
                        let fittedRect = Self.aspectFitRect(
                            imageSize: CGSize(width: cgImage.width, height: cgImage.height),
                            in: proxy.size,
                            horizontalAlignment: horizontalAlignment
                        )
                        ZStack(alignment: .topLeading) {
                            Image(decorative: cgImage, scale: 1.0)
                                .resizable()
                                .frame(width: fittedRect.width, height: fittedRect.height)
                                .position(x: fittedRect.midX, y: fittedRect.midY)

                            if dto.showsTranslationBlocks(showTranslation: showTranslationOverlay, decodedPath: decodedPath), let blocks = dto.translatedBlocks, !blocks.isEmpty {
                                translatedBlocksOverlay(blocks: blocks, imageRect: fittedRect)
                            }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .scaleEffect(scale)
                        .offset(offset(in: proxy.size, translation: dragTranslation))
                        .gesture(magnifyGesture)
                        .highPriorityGesture(scale > 1.01 ? dragGesture(in: proxy.size) : nil)
                        .overlay(alignment: .bottomTrailing) {
                            aiStatusBadges(for: dto)
                        }
                        .contextMenu {
                            imageContextMenu(filePath: dto.translationImageEmbedded == true ? decodedPath ?? dto.filePath : dto.filePath)
                        }
                    } else {
                        loadingPlaceholder
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .modifier(pageTapModifier(single: { location in
                guard let onTapZone else { return }
                let zone = ReaderTapZone.resolve(
                    normalizedX: location.x / max(1, proxy.size.width),
                    mode: mode,
                    enableTappingToTurnPage: enableTappingToTurnPage,
                    reverseTurnPageDirection: reverseTurnPageDirection
                )
                onTapZone(zone)
            }))
        }
    }

    // MARK: - Vertical Webtoon Surface (Natural Aspect Ratio)

    private var verticalFitBody: some View {
        ZStack {
            readerBackground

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
                if decodeFailed {
                    errorPlaceholder(message: imageLoadFailedLabel)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 280)
                } else if let cgImage, showsDecodedImage(for: dto) {
                    let ratio = CGFloat(cgImage.width) / max(1, CGFloat(cgImage.height))
                    GeometryReader { proxy in
                        continuousImage(cgImage, dto: dto, size: proxy.size)
                    }
                    .aspectRatio(ratio, contentMode: .fit)
                } else {
                    loadingPlaceholder
                        .frame(maxWidth: .infinity)
                        .aspectRatio(dto.resolvedAspectRatio ?? 0.71, contentMode: .fit)
                }
            }
        }
        .contentShape(Rectangle())
        .modifier(pageTapModifier { _ in onTapZone?(.toggleHUD) })
    }

    // MARK: - Horizontal Continuous Surface (Viewport Height + Natural Aspect Width)

    private func horizontalContinuousFitBody(viewportHeight: CGFloat) -> some View {
        let safeHeight = max(1, viewportHeight)
        return ZStack {
            readerBackground

            switch pageState {
            case .idle, .loading:
                loadingPlaceholder
                    .frame(width: max(120, safeHeight * 0.71), height: safeHeight)

            case .failed(let message):
                errorPlaceholder(message: message)
                    .frame(width: max(220, safeHeight * 0.71), height: safeHeight)

            case .loaded(let dto):
                if decodeFailed {
                    errorPlaceholder(message: imageLoadFailedLabel)
                        .frame(width: max(220, safeHeight * 0.71), height: safeHeight)
                } else if let cgImage, showsDecodedImage(for: dto) {
                    let ratio = CGFloat(cgImage.width) / max(1, CGFloat(cgImage.height))
                    let targetWidth = max(1, safeHeight * ratio)
                    continuousImage(cgImage, dto: dto, size: CGSize(width: targetWidth, height: safeHeight))
                } else {
                    loadingPlaceholder
                        .frame(width: max(120, safeHeight * (dto.resolvedAspectRatio ?? 0.71)), height: safeHeight)
                }
            }
        }
        .frame(height: safeHeight)
        .contentShape(Rectangle())
        .modifier(pageTapModifier { _ in onTapZone?(.toggleHUD) })
    }

    private func continuousImage(_ image: CGImage, dto: ReaderPageImageDTO, size: CGSize) -> some View {
        Image(decorative: image, scale: 1.0)
            .resizable()
            .scaledToFit()
            .frame(width: size.width, height: size.height)
            .overlay {
                if dto.showsTranslationBlocks(showTranslation: showTranslationOverlay, decodedPath: decodedPath),
                   let blocks = dto.translatedBlocks, !blocks.isEmpty {
                    let rect = Self.aspectFitRect(imageSize: CGSize(width: image.width, height: image.height), in: size)
                    translatedBlocksOverlay(blocks: blocks, imageRect: rect)
                }
            }
            .overlay(alignment: .bottomTrailing) { aiStatusBadges(for: dto) }
            .scaleEffect(scale)
            .offset(offset(in: size, translation: dragTranslation))
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(magnifyGesture)
            .highPriorityGesture(scale > 1.01 ? dragGesture(in: size) : nil)
            .contextMenu {
                imageContextMenu(filePath: dto.translationImageEmbedded == true ? decodedPath ?? dto.filePath : dto.filePath)
            }
    }

    // MARK: - Subviews

    private var loadingPlaceholder: some View {
        ZStack {
            if let cachedPreview {
                Image(decorative: cachedPreview, scale: 1)
                    .resizable()
                    .scaledToFit()
            }
            loadingStatus
        }
    }

    private var loadingStatus: some View {
        VStack(spacing: 10) {
            if let aiProcessingLabel {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(readerForeground)
                    Text(aiProcessingLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(readerForeground)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .jhGlassCapsule()
            } else {
                ProgressView()
                    .tint(readerForeground)
            }
            Text("\(pageIndex + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(readerForeground.opacity(0.65))
        }
    }

    private func errorPlaceholder(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(readerForeground.opacity(0.8))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            Button(retryLabel, action: retryCurrentPage)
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
                let rect = Self.blockRect(block, in: imageRect)
                if !rect.isEmpty {
                    Text(block.text)
                        .font(.system(size: min(18, rect.height * 0.55), weight: .medium))
                        .foregroundStyle(.black)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.18)
                        .padding(.horizontal, min(3, rect.width * 0.08))
                        .frame(width: rect.width, height: rect.height)
                        .background(.white, in: RoundedRectangle(cornerRadius: min(4, rect.height * 0.12)))
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

    static func aspectFitRect(
        imageSize: CGSize,
        in containerSize: CGSize,
        horizontalAlignment: HorizontalAlignment = .center
    ) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scaleFactor = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let width = imageSize.width * scaleFactor
        let height = imageSize.height * scaleFactor
        let x: CGFloat
        switch horizontalAlignment {
        case .leading:
            x = 0
        case .trailing:
            x = max(0, containerSize.width - width)
        default:
            x = (containerSize.width - width) / 2
        }
        let y = (containerSize.height - height) / 2
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func blockRect(_ block: TranslatedTextBlockDTO, in imageRect: CGRect) -> CGRect {
        CGRect(
            x: imageRect.minX + block.x * imageRect.width,
            y: imageRect.minY + block.y * imageRect.height,
            width: block.width * imageRect.width,
            height: block.height * imageRect.height
        ).intersection(imageRect)
    }

    private var decodeKey: String {
        let base: String
        if case .loaded(let dto) = pageState {
            base = dto.displayPath(showTranslation: showTranslationOverlay)
        } else {
            base = "none-\(pageIndex)"
        }
        return "\(base)#\(decodeAttempt)"
    }

    private func showsDecodedImage(for dto: ReaderPageImageDTO) -> Bool {
        decodedPath == dto.filePath || (showTranslationOverlay && decodedPath == dto.translatedImagePath)
    }

    private func retryCurrentPage() {
        decodeFailed = false
        decodeAttempt += 1
        onRetry()
    }

    private func pageTapModifier(single: @escaping (CGPoint) -> Void) -> ExclusiveTapModifier {
        ExclusiveTapModifier(
            enabled: recognizesTaps,
            doubleTapEnabled: doubleTapZoomEnabled,
            onDoubleTap: { _ in toggleDoubleTapZoom() },
            onSingleTap: single
        )
    }

    private func toggleDoubleTapZoom() {
        guard doubleTapZoomEnabled else { return }
        withAnimation(.spring(duration: 0.25)) {
            transform = scale > 1.05 ? ReaderPageTransform() : ReaderPageTransform(scale: min(5, max(1.5, doubleTapZoomScale)))
        }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .updating($magnification) { value, state, _ in state = value.magnification }
            .onEnded { value in
                let next = min(5, max(1, transform.scale * value.magnification))
                if next < 1.05 {
                    withAnimation(.spring(duration: 0.2)) { transform = ReaderPageTransform() }
                } else {
                    transform.scale = next
                }
            }
    }

    private func dragGesture(in size: CGSize) -> some Gesture {
        DragGesture()
            .updating($dragTranslation) { value, state, _ in state = value.translation }
            .onEnded { value in transform.offset = offset(in: size, translation: value.translation) }
    }
}

/// Single and double tap share one gesture so a double tap does not also fire the single tap.
struct ExclusiveTapModifier: ViewModifier {
    let enabled: Bool
    let doubleTapEnabled: Bool
    let onDoubleTap: (CGPoint) -> Void
    let onSingleTap: (CGPoint) -> Void

    func body(content: Content) -> some View {
        if !enabled {
            content
        } else if doubleTapEnabled {
            content.gesture(
                SpatialTapGesture(count: 2)
                    .onEnded { value in onDoubleTap(value.location) }
                    .exclusively(before: SpatialTapGesture(count: 1).onEnded { value in
                        onSingleTap(value.location)
                    })
            )
        } else {
            content.gesture(
                SpatialTapGesture(count: 1).onEnded { value in
                    onSingleTap(value.location)
                }
            )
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
