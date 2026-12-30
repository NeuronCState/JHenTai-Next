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
    #if os(macOS)
    static let decodePixelLimit = 2400
    static let superResolvedDecodePixelLimit = 3840
    #else
    static let decodePixelLimit = 2800
    static let superResolvedDecodePixelLimit: Int =
        ProcessInfo.processInfo.physicalMemory >= 7_500_000_000 ? 4200 : 3400
    #endif

    static func decodePixelLimit(for dto: ReaderPageImageDTO) -> Int {
        dto.isSuperResolved ? superResolvedDecodePixelLimit : decodePixelLimit
    }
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
    public let knownAspectRatio: CGFloat?
    public let onAspectRatioResolved: ((CGFloat) -> Void)?
    public let enableInternalZoom: Bool
    public let onExternalDoubleTapZoom: (() -> Void)?
    public let viewportWidth: CGFloat?
    public let enableAdaptive3DLUT: Bool
    public let enableHDRTVNet: Bool
    public let enableCoreImageEDR: Bool
    public let predictColorLut: ((String) async -> Adaptive3DLUTPredictionDTO?)?
    public let enhanceHdrtvnet: ((String) async -> HDRTVNetEnhanceResultDTO?)?

    @Environment(\.nativeImageLoader) private var imageLoader
    @State private var cgImage: CGImage?
    @State private var enhancedImage: CGImage?
    @State private var enhancedKey: String?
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
        onSaveImage: ((String) -> Void)? = nil,
        knownAspectRatio: CGFloat? = nil,
        onAspectRatioResolved: ((CGFloat) -> Void)? = nil,
        enableInternalZoom: Bool = true,
        onExternalDoubleTapZoom: (() -> Void)? = nil,
        viewportWidth: CGFloat? = nil,
        enableAdaptive3DLUT: Bool = false,
        enableHDRTVNet: Bool = false,
        enableCoreImageEDR: Bool = false,
        predictColorLut: ((String) async -> Adaptive3DLUTPredictionDTO?)? = nil,
        enhanceHdrtvnet: ((String) async -> HDRTVNetEnhanceResultDTO?)? = nil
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
        self.knownAspectRatio = knownAspectRatio
        self.onAspectRatioResolved = onAspectRatioResolved
        self.enableInternalZoom = enableInternalZoom
        self.onExternalDoubleTapZoom = onExternalDoubleTapZoom
        self.viewportWidth = viewportWidth
        self.enableAdaptive3DLUT = enableAdaptive3DLUT
        self.enableHDRTVNet = enableHDRTVNet
        self.enableCoreImageEDR = enableCoreImageEDR
        self.predictColorLut = predictColorLut
        self.enhanceHdrtvnet = enhanceHdrtvnet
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
            let pixelLimit = Self.decodePixelLimit(for: dto)
            if !path.isEmpty,
               let warm = imageLoader.cachedImage(url: nil, localPath: path, maxPixelSize: pixelLimit) {
                cgImage = warm
                decodedPath = path
                decodeFailed = false
                if warm.width > 0, warm.height > 0 {
                    onAspectRatioResolved?(CGFloat(warm.width) / CGFloat(warm.height))
                }
                return
            }
            var decoded = path.isEmpty
                ? nil
                : await imageLoader.loadImage(url: nil, localPath: path, maxPixelSize: pixelLimit)
            if decoded == nil, !Task.isCancelled {
                path = dto.filePath
                decoded = await imageLoader.loadImage(url: fallbackURL, localPath: path, maxPixelSize: pixelLimit)
            }
            if !Task.isCancelled {
                cgImage = decoded
                decodedPath = decoded == nil ? nil : path
                decodeFailed = decoded == nil
                if let decoded, decoded.width > 0, decoded.height > 0 {
                    onAspectRatioResolved?(CGFloat(decoded.width) / CGFloat(decoded.height))
                }
            }
        }
        .task(id: enhancementTaskKey) {
            guard enableAdaptive3DLUT || enableHDRTVNet || enableCoreImageEDR,
                  let sourceImage = cgImage,
                  let activePath = decodedPath else {
                enhancedImage = nil
                enhancedKey = nil
                return
            }
            let key = "\(activePath)|\(sourceImage.width)x\(sourceImage.height)|lut=\(enableAdaptive3DLUT)|hdr=\(enableHDRTVNet)|edr=\(enableCoreImageEDR)"
            if enhancedKey == key, enhancedImage != nil { return }

            var workingImage = sourceImage
            if enableHDRTVNet, let enhanceHdrtvnet,
               let result = await enhanceHdrtvnet(activePath),
               result.ready,
               let enhancedPath = result.enhancedPath,
               let loader = imageLoader,
               let hdrCG = await loader.loadImage(
                   url: nil,
                   localPath: enhancedPath,
                   maxPixelSize: max(sourceImage.width, sourceImage.height)
               ) {
                workingImage = hdrCG
            }
            guard !Task.isCancelled else { return }

            let useLut = !enableHDRTVNet && enableAdaptive3DLUT
            let pred: Adaptive3DLUTPredictionDTO?
            if useLut, let predictColorLut {
                pred = await predictColorLut(activePath)
            } else {
                pred = nil
            }
            guard !Task.isCancelled else { return }
            let useEdr = enableCoreImageEDR
            let baseImage = workingImage
            let output = await Task.detached(priority: .userInitiated) {
                ReaderColorEnhancer.shared.enhance(
                    cgImage: baseImage,
                    cacheKey: key,
                    apply3DLUT: useLut,
                    lutPrediction: pred,
                    applyCoreImageEDR: useEdr
                )
            }.value
            guard !Task.isCancelled else { return }
            enhancedImage = output
            enhancedKey = key
        }
    }

    private var enhancementTaskKey: String {
        guard enableAdaptive3DLUT || enableHDRTVNet || enableCoreImageEDR, let decodedPath else { return "none" }
        return "\(decodedPath)|\(enableAdaptive3DLUT)|\(enableHDRTVNet)|\(enableCoreImageEDR)"
    }

    private func displayCGImage(for raw: CGImage) -> CGImage {
        if (enableAdaptive3DLUT || enableHDRTVNet || enableCoreImageEDR), let enhancedImage {
            return enhancedImage
        }
        return raw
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
                    } else if let resolved = resolvedCachedImage(for: dto) {
                        let fittedRect = Self.aspectFitRect(
                            imageSize: CGSize(width: resolved.image.width, height: resolved.image.height),
                            in: proxy.size,
                            horizontalAlignment: horizontalAlignment
                        )
                        ZStack(alignment: .topLeading) {
                            Image(decorative: displayCGImage(for: resolved.image), scale: 1.0)
                                .resizable()
                                .allowedDynamicRange(enableCoreImageEDR ? .high : .standard)
                                .frame(width: fittedRect.width, height: fittedRect.height)
                                .position(x: fittedRect.midX, y: fittedRect.midY)

                            if dto.showsTranslationBlocks(showTranslation: showTranslationOverlay, decodedPath: resolved.path), let blocks = dto.translatedBlocks, !blocks.isEmpty {
                                translatedBlocksOverlay(blocks: blocks, imageRect: fittedRect)
                            }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .modifier(InternalZoomModifier(
                            enabled: enableInternalZoom,
                            scale: scale,
                            offset: enableInternalZoom ? offset(in: proxy.size, translation: dragTranslation) : .zero,
                            simultaneousMagnify: false,
                            clipWhenEnabled: false,
                            magnify: magnifyGesture,
                            drag: enableInternalZoom && scale > 1.01 ? dragGesture(in: proxy.size) : nil
                        ))
                        .overlay(alignment: .topTrailing) {
                            aiStatusBadges(for: dto)
                        }
                        .contextMenu {
                            imageContextMenu(filePath: dto.translationImageEmbedded == true ? resolved.path : dto.filePath)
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

    private func resolvedCachedImage(for dto: ReaderPageImageDTO) -> (image: CGImage, path: String)? {
        if let cgImage, let decodedPath, showsDecodedImage(for: dto) {
            return (cgImage, decodedPath)
        }
        guard let imageLoader else { return nil }
        let displayPath = dto.displayPath(showTranslation: showTranslationOverlay)
        let pixelLimit = Self.decodePixelLimit(for: dto)
        if !displayPath.isEmpty,
           let cached = imageLoader.cachedImage(url: nil, localPath: displayPath, maxPixelSize: pixelLimit) {
            return (cached, displayPath)
        }
        if !dto.filePath.isEmpty,
           let cached = imageLoader.cachedImage(url: nil, localPath: dto.filePath, maxPixelSize: pixelLimit) {
            return (cached, dto.filePath)
        }
        return nil
    }

    // MARK: - Vertical Webtoon Surface (Natural Aspect Ratio)

    private var verticalFitBody: some View {
        let placeholderRatio = knownAspectRatio ?? 0.71
        return ZStack {
            readerBackground

            switch pageState {
            case .idle, .loading:
                loadingPlaceholder
                    .frame(maxWidth: .infinity)
                    .aspectRatio(placeholderRatio, contentMode: .fit)

            case .failed(let message):
                errorPlaceholder(message: message)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(placeholderRatio, contentMode: .fit)

            case .loaded(let dto):
                if decodeFailed {
                    errorPlaceholder(message: imageLoadFailedLabel)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(placeholderRatio, contentMode: .fit)
                } else if let resolved = resolvedCachedImage(for: dto) {
                    let ratio = CGFloat(resolved.image.width) / max(1, CGFloat(resolved.image.height))
                    if let viewportWidth, viewportWidth > 1 {
                        let targetHeight = max(1, viewportWidth / ratio)
                        continuousImage(
                            resolved.image,
                            decodedPath: resolved.path,
                            dto: dto,
                            size: CGSize(width: viewportWidth, height: targetHeight)
                        )
                        .frame(width: viewportWidth, height: targetHeight)
                    } else {
                        GeometryReader { proxy in
                            continuousImage(resolved.image, decodedPath: resolved.path, dto: dto, size: proxy.size)
                        }
                        .aspectRatio(ratio, contentMode: .fit)
                    }
                } else {
                    loadingPlaceholder
                        .frame(maxWidth: .infinity)
                        .aspectRatio(knownAspectRatio ?? dto.resolvedAspectRatio ?? placeholderRatio, contentMode: .fit)
                }
            }
        }
        .contentShape(Rectangle())
        .modifier(pageTapModifier { _ in onTapZone?(.toggleHUD) })
    }

    // MARK: - Horizontal Continuous Surface (Viewport Height + Natural Aspect Width)

    private func horizontalContinuousFitBody(viewportHeight: CGFloat) -> some View {
        let safeHeight = max(1, viewportHeight)
        let placeholderRatio = knownAspectRatio ?? 0.71
        return ZStack {
            readerBackground

            switch pageState {
            case .idle, .loading:
                loadingPlaceholder
                    .frame(width: max(120, safeHeight * placeholderRatio), height: safeHeight)

            case .failed(let message):
                errorPlaceholder(message: message)
                    .frame(width: max(220, safeHeight * placeholderRatio), height: safeHeight)

            case .loaded(let dto):
                if decodeFailed {
                    errorPlaceholder(message: imageLoadFailedLabel)
                        .frame(width: max(220, safeHeight * placeholderRatio), height: safeHeight)
                } else if let resolved = resolvedCachedImage(for: dto) {
                    let ratio = CGFloat(resolved.image.width) / max(1, CGFloat(resolved.image.height))
                    let targetWidth = max(1, safeHeight * ratio)
                    continuousImage(resolved.image, decodedPath: resolved.path, dto: dto, size: CGSize(width: targetWidth, height: safeHeight))
                } else {
                    loadingPlaceholder
                        .frame(width: max(120, safeHeight * (knownAspectRatio ?? dto.resolvedAspectRatio ?? placeholderRatio)), height: safeHeight)
                }
            }
        }
        .frame(height: safeHeight)
        .contentShape(Rectangle())
        .modifier(pageTapModifier { _ in onTapZone?(.toggleHUD) })
    }

    private func continuousImage(_ image: CGImage, decodedPath activeDecodedPath: String, dto: ReaderPageImageDTO, size: CGSize) -> some View {
        Image(decorative: displayCGImage(for: image), scale: 1.0)
            .resizable()
            .allowedDynamicRange(enableCoreImageEDR ? .high : .standard)
            .scaledToFit()
            .frame(width: size.width, height: size.height)
            .overlay {
                if dto.showsTranslationBlocks(showTranslation: showTranslationOverlay, decodedPath: activeDecodedPath),
                   let blocks = dto.translatedBlocks, !blocks.isEmpty {
                    let rect = Self.aspectFitRect(imageSize: CGSize(width: image.width, height: image.height), in: size)
                    translatedBlocksOverlay(blocks: blocks, imageRect: rect)
                }
            }
            .overlay(alignment: .topTrailing) { aiStatusBadges(for: dto) }
            .contentShape(Rectangle())
            .modifier(InternalZoomModifier(
                enabled: enableInternalZoom,
                scale: scale,
                offset: enableInternalZoom ? offset(in: size, translation: dragTranslation) : .zero,
                simultaneousMagnify: true,
                clipWhenEnabled: true,
                magnify: magnifyGesture,
                drag: enableInternalZoom && scale > 1.01 ? dragGesture(in: size) : nil
            ))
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
                    HStack(spacing: 3) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 9, weight: .bold))
                        Text(dto.superResolutionLabel ?? "SR")
                            .font(.caption2.weight(.bold))
                    }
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
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func translatedBlocksOverlay(blocks: [TranslatedTextBlockDTO], imageRect: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(blocks) { block in
                let rect = Self.blockRect(block, in: imageRect)
                if !rect.isEmpty {
                    let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        let isLongParagraph = text.count >= 80 && rect.width > rect.height * 1.4
                        let isVertical = !isLongParagraph && Self.isVerticalCJK(rect: rect, text: text)
                        let radius: CGFloat = isLongParagraph
                            ? 6
                            : (isVertical ? min(18, rect.width * 0.28) : min(12, min(rect.width, rect.height) * 0.18))
                        Group {
                            if isVertical {
                                VerticalCJKTextView(text: text, rectSize: rect.size)
                            } else {
                                let padX: CGFloat = isLongParagraph ? 12 : max(5, rect.width * 0.06)
                                let padY: CGFloat = isLongParagraph ? 10 : max(3, rect.height * 0.05)
                                let maxFont: CGFloat = isLongParagraph ? 18 : (rect.height > 48 && rect.width > 200 ? 28 : 22)
                                let lineHeightMult: CGFloat = isLongParagraph ? 1.38 : 1.24
                                let fontSize = Self.fitHorizontalFontSize(
                                    text: text,
                                    width: max(8, rect.width - padX * 2),
                                    height: max(8, rect.height - padY * 2),
                                    minFont: 8,
                                    maxFont: maxFont,
                                    lineHeight: lineHeightMult
                                )
                                Text(text)
                                    .font(.system(size: fontSize, weight: .medium))
                                    .lineSpacing(max(0, fontSize * (lineHeightMult - 1.0)))
                                    .foregroundStyle(Color(white: 0.05))
                                    .multilineTextAlignment(isLongParagraph ? .leading : .center)
                                    .minimumScaleFactor(0.65)
                                    .padding(.horizontal, padX)
                                    .padding(.vertical, padY)
                            }
                        }
                        .frame(width: rect.width, height: rect.height)
                        .clipped()
                        .background(
                            Color.white.opacity(0.98),
                            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
                        )
                        .position(x: rect.midX, y: rect.midY)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    static func isVerticalCJK(rect: CGRect, text: String) -> Bool {
        guard rect.height > rect.width * 1.55 else { return false }
        let scalars = text.unicodeScalars.filter { !$0.properties.isWhitespace }
        guard scalars.count >= 2 else { return false }
        let cjkOrPunct = scalars.filter { s in
            let v = s.value
            return (0x3000...0x9fff).contains(v) || (0xff00...0xffef).contains(v) ||
                s == "♥" || s == "~" || s == "〜" || s == "*" || s == "!" || s == "?"
        }.count
        let latin = scalars.filter {
            (0x0041...0x005a).contains($0.value) || (0x0061...0x007a).contains($0.value)
        }.count
        return Double(cjkOrPunct) / Double(scalars.count) >= 0.65 && latin <= 4
    }

    static func fitHorizontalFontSize(
        text: String,
        width: CGFloat,
        height: CGFloat,
        minFont: CGFloat = 8,
        maxFont: CGFloat = 28,
        lineHeight: CGFloat = 1.24
    ) -> CGFloat {
        let safeW = max(1, width)
        let safeH = max(1, height)
        var low = minFont
        var high = max(minFont, maxFont)
        var best = minFont
        while low <= high {
            let mid = (low + high) / 2
            let estLines = estimatedWrappedLines(text: text, width: safeW, fontSize: mid)
            let neededH = CGFloat(estLines) * mid * lineHeight
            if neededH <= safeH {
                best = mid
                low = mid + 0.5
            } else {
                high = mid - 0.5
            }
        }
        return best
    }

    private static func estimatedWrappedLines(text: String, width: CGFloat, fontSize: CGFloat) -> Int {
        var totalLines = 0
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if rawLine.isEmpty {
                totalLines += 1
                continue
            }
            var curW: CGFloat = 0
            var lines = 1
            for s in rawLine.unicodeScalars {
                let charW: CGFloat
                let v = s.value
                if (0x2E80...0x9FFF).contains(v) || (0xFF00...0xFFEF).contains(v) || (0x3000...0x303F).contains(v) {
                    charW = fontSize * 1.02
                } else if s.properties.isWhitespace {
                    charW = fontSize * 0.30
                } else {
                    charW = fontSize * 0.58
                }
                if curW > 0 && curW + charW > width {
                    lines += 1
                    curW = charW
                } else {
                    curW += charW
                }
            }
            totalLines += lines
        }
        return max(1, totalLines)
    }

    private struct VerticalCJKTextView: View {
        let text: String
        let rectSize: CGSize

        private static let noStart: Set<Character> = ["。", "、", "，", "！", "？", "!", "?", "）", "」", "』", "”", "♥", "~", "〜", "…", "—"]
        private static let rotateChars: Set<Character> = ["~", "〜", "ー", "—", "…", "（", "）", "(", ")", "「", "」", "『", "』"]
        private static let cornerPunct: Set<Character> = ["。", "、", "，"]

        var body: some View {
            let padX = max(4, rectSize.width * 0.08)
            let padY = max(6, rectSize.height * 0.05)
            let innerW = max(8, rectSize.width - padX * 2)
            let innerH = max(8, rectSize.height - padY * 2)
            let fontSize = Self.fitFontSize(text: text, width: innerW, height: innerH)
            let cols = Self.layoutColumns(text: text, height: innerH, fontSize: fontSize)
            let colStep = fontSize * 1.24
            let stepY = fontSize * 1.06

            HStack(alignment: .top, spacing: max(0, colStep - fontSize)) {
                ForEach(Array(cols.enumerated().reversed()), id: \.offset) { _, col in
                    VStack(spacing: max(0, stepY - fontSize)) {
                        ForEach(Array(col.enumerated()), id: \.offset) { _, ch in
                            let s = String(ch)
                            Text(s)
                                .font(.system(size: fontSize, weight: .medium))
                                .foregroundStyle(Color(white: 0.05))
                                .frame(width: fontSize, height: fontSize)
                                .rotationEffect(Self.rotateChars.contains(ch) ? .degrees(90) : .zero)
                                .offset(
                                    x: Self.cornerPunct.contains(ch) ? fontSize * 0.22 : 0,
                                    y: Self.cornerPunct.contains(ch) ? -fontSize * 0.20 : 0
                                )
                        }
                    }
                }
            }
        }

        private static func layoutColumns(text: String, height: CGFloat, fontSize: CGFloat) -> [[Character]] {
            let stepY = fontSize * 1.06
            let maxRows = max(1, Int(floor(height / stepY)))
            var cols: [[Character]] = [[]]
            for ch in text {
                if ch == "\n" {
                    if !(cols.last?.isEmpty ?? true) { cols.append([]) }
                    continue
                }
                if cols[cols.count - 1].count >= maxRows {
                    if noStart.contains(ch) {
                        cols[cols.count - 1].append(ch)
                        continue
                    }
                    cols.append([])
                }
                cols[cols.count - 1].append(ch)
            }
            return cols.filter { !$0.isEmpty }
        }

        private static func fitFontSize(text: String, width: CGFloat, height: CGFloat) -> CGFloat {
            var low: CGFloat = 8
            var high: CGFloat = 24
            var best: CGFloat = 8
            while low <= high {
                let mid = (low + high) / 2
                let cols = layoutColumns(text: text, height: height, fontSize: mid)
                let neededW = CGFloat(cols.count) * mid * 1.24
                let maxLen = cols.map(\.count).max() ?? 0
                let neededH = CGFloat(maxLen) * mid * 1.06
                if neededW <= width + 2 && neededH <= height + mid * 0.35 {
                    best = mid
                    low = mid + 0.5
                } else {
                    high = mid - 0.5
                }
            }
            return best
        }
    }

    @ViewBuilder
    private func imageContextMenu(filePath: String) -> some View {
        if !filePath.hasPrefix("mem://") {
            let fileURL = URL(fileURLWithPath: filePath)
            ShareLink(item: fileURL) {
                Label(shareLabel, systemImage: "square.and.arrow.up")
            }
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
        let isSR: Bool
        if case .loaded(let dto) = pageState {
            base = dto.displayPath(showTranslation: showTranslationOverlay)
            isSR = dto.isSuperResolved
        } else {
            base = "none-\(pageIndex)"
            isSR = false
        }
        return "\(base)#\(isSR ? 1 : 0)#\(decodeAttempt)"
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
        if !enableInternalZoom {
            onExternalDoubleTapZoom?()
            return
        }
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

/// Attaches internal per-page zoom transforms and gestures only when enabled.
@available(iOS 26.0, macOS 26.0, *)
private struct InternalZoomModifier<Magnify: Gesture, Drag: Gesture>: ViewModifier {
    let enabled: Bool
    let scale: CGFloat
    let offset: CGSize
    let simultaneousMagnify: Bool
    let clipWhenEnabled: Bool
    let magnify: Magnify
    let drag: Drag?

    func body(content: Content) -> some View {
        if enabled {
            if simultaneousMagnify {
                if clipWhenEnabled {
                    content
                        .scaleEffect(scale)
                        .offset(offset)
                        .clipped()
                        .simultaneousGesture(magnify)
                        .highPriorityGesture(drag)
                } else {
                    content
                        .scaleEffect(scale)
                        .offset(offset)
                        .simultaneousGesture(magnify)
                        .highPriorityGesture(drag)
                }
            } else {
                content
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(magnify)
                    .highPriorityGesture(drag)
            }
        } else {
            content
        }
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
