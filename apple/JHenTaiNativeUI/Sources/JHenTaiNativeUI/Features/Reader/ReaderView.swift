import ImageIO
import SwiftUI
import UniformTypeIdentifiers

#if canImport(UIKit)
import Photos
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Full-featured native SwiftUI Reader for iOS/macOS 26+ & iPhone Duo.
///
/// - Full-bleed dark canvas across the unfolded iPhone Duo screen while Liquid Glass HUD
///   spans symmetrically edge-to-edge with a dead-center page indicator pill.
/// - Supports Horizontal LTR, Horizontal RTL (manga), Vertical Continuous (natural aspect ratio),
///   and Double-Page Spread (spread-indexed paging with smart automatic spread on Duo/iPad/macOS).
/// - Real swipe paging (`TabView(.page)` on iOS, drag gesture on macOS), pinch/double-tap zoom,
///   TapZones, auto-turn timer, keyboard shortcuts, real Super-Resolution & AI Image Translation
///   with progress pills & translated text bubble overlays, bookmarks, LiveText OCR, and
///   long-press Share/Save.
@available(iOS 26.0, macOS 26.0, *)
public struct ReaderView: View {
    let client: JHenTaiBridgeClient
    public let request: ReaderLaunchRequest
    public let onDismiss: () -> Void
    @State private var isClientLocked: Bool

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.nativeImageLoader) private var imageLoader
    @Environment(\.duoLayoutMetrics) private var duo
    @Environment(\.nativeReaderHostHooks) private var hostHooks
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var session: ReaderSessionDTO?
    @State private var totalPages: Int
    @State private var currentPage: Int
    @State private var bookmarks: Set<Int> = []
    @State private var bookmarkNotes: [Int: String] = [:]
    @State private var isBookmarkListPresented = false
    @State private var thumbnails: [Int: ReaderThumbnailDTO] = [:]
    @State private var loadedThumbnailRanges: Set<Int> = []
    @State private var loadingThumbnailRanges: Set<Int> = []
    @State private var pageWarmingTask: Task<Void, Never>?
    @State private var saveProgressTask: Task<Void, Never>?
    @State private var thumbnailStripVisibleRange: ClosedRange<Int>?
    @State private var thumbnailWarmingTask: Task<Void, Never>?
    /// Previews from the LAN device, as in-memory image keys.
    @State private var lanThumbnails: [Int: String] = [:]
    @State private var lanThumbnailTask: Task<Void, Never>?
    @State private var lanThumbnailFocus = 0
    /// The device made no previews at all: an older version, or unreachable.
    @State private var lanThumbnailsUnavailable = false
    @State private var jumpSerial = 0
    @State private var pendingVerticalJump: Int?
    @State private var verticalJumpTask: Task<Void, Never>?

    @State private var pageStates: [Int: ReaderPageLoadState] = [:]
    @State private var inFlightPages: [Int: Task<ReaderPageImageDTO, Error>] = [:]
    @State private var translationRevision = 0
    @State private var pageTransforms: [Int: ReaderPageTransform] = [:]
    @State private var zoomController = ReaderViewportZoomController()
    @State private var isViewportZoomed: Bool = false

    @State private var baseMode: ReaderMode = .horizontalLTR
    @AppStorage("jhentai.reader.smartAutoSpread") private var smartAutoSpread: Bool = true
    @State private var displayFirstPageAlone: Bool = true
    @State private var keepScreenAwake: Bool = true
    @State private var volumeKeyPaging: Bool = false
    @State private var doubleTapZoomEnabled: Bool = true
    @State private var doubleTapZoomScale: CGFloat = 2.5
    @State private var readerBackgroundName = "black"
    @State private var followSwipe = true
    @State private var pageTurnAnimation = true
    @State private var pageTurnMotion = ReaderPageTurnMotion()
    @State private var reloadImageBindings: [String] = []

    private var readerBackground: Color {
        switch readerBackgroundName {
        case "white": .white
        case "darkGrey": Color(white: 0.14)
        default: .black
        }
    }
    @State private var showStatusInfo: Bool = true
    @State private var enableTappingToTurnPage: Bool = true
    @State private var reverseTurnPageDirection: Bool = false
    @State private var enableKeyboardNavigation: Bool = true
    @State private var enableReaderEngine2: Bool = true
    @State private var enablePerformanceGovernor: Bool = false
    @State private var enableProgressiveImagePipeline: Bool = true
    @StateObject private var performanceGovernor = ReaderPerformanceGovernor()
    @State private var preferSuperResolution: Bool = false
    @AppStorage("jhentai.reader.adaptive3DLUT") private var enableAdaptive3DLUT: Bool = false
    @AppStorage("jhentai.reader.hdrtvnet") private var enableHDRTVNet: Bool = false
    @AppStorage("jhentai.reader.coreImageEDR") private var enableCoreImageEDR: Bool = false
    @State private var isDownloadingAdaptive3DLUT: Bool = false
    /// True only while a page or batch translation request is in flight.
    @State private var preferTranslation: Bool = false
    @State private var showTranslationOverlay: Bool = true
    @State private var translatingPages: Set<Int> = []
    @State private var superResolvingPages: Set<Int> = []
    /// Translated pages dropped when super resolution was turned off. Their next
    /// load puts the overlay text back, or asks for the translation again when it
    /// was drawn into the upscaled image.
    @State private var pagesAwaitingTranslation: [Int: ReaderPageImageDTO] = [:]
    @State private var bookmarkListFailed = false
    @State private var translateBatchProgress: (completed: Int, total: Int)? = nil
    @State private var batchTranslateTask: Task<Void, Never>? = nil
    @AppStorage("jhentai.reader.translateBatchCount") private var translateBatchCount: Int = 3
    @State private var hasLoadedSessionSettings: Bool = false
    /// Stays true across the load assignment and the onChange that assignment schedules.
    @State private var suppressReadSettingPersistence = false
    @State private var sessionReadDirection: String?
    @State private var sessionAutoModeInterval: Double?
    @State private var pageLoadGeneration: [Int: UUID] = [:]
    @State private var pageLoadSeq: [Int: Int] = [:]
    @State private var nextPageLoadSeq: Int = 1
    @State private var translationBatchID = UUID()
    /// The one translation switch, remembered per gallery; already on while
    /// models download.
    @State private var isTranslationOn = false
    @State private var translationAttempts = ReaderTranslationAttempts()
    /// Translated with older settings; redone when they come up again.
    @State private var staleTranslations: Set<Int> = []
    @State private var translationSetupRecovered = false
    @State private var translationSyncTask: Task<Void, Never>?
    @State private var translationSetupTask: Task<Void, Never>?
    @State private var translationDownloadProgress: Double?
    @State private var missingTranslationModels: [TranslationSetupDTO.Model] = []
    @State private var continuousScrollArmed = false
    @State private var continuousVisibleRevision = 0
    @State private var sessionLifetime = ReaderSessionLifetime()
    @State private var volumeKeyContext = ReaderVolumeKeyContext()

    @State private var isHUDVisible: Bool = true
    @State private var showThumbnailStrip: Bool = false
    @State private var isSettingsPopoverPresented: Bool = false
    @State private var isAITranslationSettingsPresented: Bool = false
    @State private var aiTranslationConfig: [String: JSONValue] = [:]
    @State private var isAISuperResSettingsPresented: Bool = false
    @State private var aiSuperResConfig: [String: JSONValue] = [:]
    @AppStorage("jhentai.reader.showSuperResFloatingBall") private var showSuperResFloatingBall: Bool = false
    @AppStorage("jhentai.reader.showTranslationFloatingBall") private var showTranslationFloatingBall: Bool = false
    @AppStorage("jhentai.reader.showVoiceFloatingBall") private var showVoiceFloatingBall: Bool = false
    @State private var isAIVoiceSettingsPresented: Bool = false
    @State private var isSpeakingVoice: Bool = false
    @State private var aiVoiceConfig: [String: JSONValue] = [:]
    @State private var speechPlayer = NativeSpeechAudioPlayer()
    @State private var autoSpeakTask: Task<Void, Never>?
    @State private var speechTask: Task<Void, Never>?
    @State private var speechStopTask: Task<Void, Never>?
    @State private var speechGate = ReaderSpeechRequestGate()
    @State private var isAutoTurnActive: Bool = false
    @State private var autoTurnInterval: Double = 3.0
    @State private var autoTurnTask: Task<Void, Never>?
    @State private var sliderValue: Double
    @State private var lastSyncedSliderValue: Double
    @State private var isScrubbingSlider: Bool = false
    @State private var lastGeometryResolvedPage: Int = -1
    @State private var knownPageAspectRatios: [Int: CGFloat] = [:]
    @State private var scrollTracker = ContinuousScrollTracker()
    @State private var verticalScrollPosition = ScrollPosition()
    @State private var horizontalScrollPosition = ScrollPosition()

    @State private var isLoadingSession: Bool = true
    @State private var sessionError: String?
    @State private var ocrResultText: String?
    @State private var isRunningOCR: Bool = false
    #if os(macOS)
    @FocusState private var keyboardFocused: Bool
    @State private var pointerState = ReaderPointerState()
    #endif

    public init(
        client: JHenTaiBridgeClient,
        request: ReaderLaunchRequest,
        onDismiss: @escaping () -> Void
    ) {
        self.client = client
        self.request = request
        self.onDismiss = onDismiss
        let initialPage = max(0, request.initialIndex ?? 0)
        _totalPages = State(initialValue: max(1, request.pageCount ?? 1))
        _currentPage = State(initialValue: initialPage)
        _sliderValue = State(initialValue: Double(initialPage))
        _lastSyncedSliderValue = State(initialValue: Double(initialPage))
        _isClientLocked = State(initialValue: client.isLocked)
    }

    private var displayedPageIndex: Int {
        if isScrubbingSlider {
            return max(0, min(totalPages - 1, Int(sliderValue.rounded())))
        }
        return currentPage
    }

    private var currentVisibleActionPages: [Int] {
        guard totalPages > 0 else { return [] }
        let continuous = activeMode == .vertical || activeMode.isHorizontalContinuous
        let viewportLength: CGFloat = {
            guard continuous, let snapshot = scrollTracker.geometry else { return 0 }
            return max(0, activeMode == .vertical ? snapshot.containerSize.height : snapshot.containerSize.width)
        }()
        // Reading the revision ties toolbar actions to frame updates, which do not
        // replace the scroll tracker reference.
        _ = continuousVisibleRevision
        return ReaderVisiblePageResolver.visiblePages(
            currentPage: currentPage,
            mode: activeMode,
            totalPages: totalPages,
            displayFirstPageAlone: displayFirstPageAlone,
            continuousFrames: continuous ? scrollTracker.frames : [:],
            viewportLength: viewportLength
        )
    }

    private var currentZoomAxis: ReaderViewportZoomAxis {
        switch activeMode {
        case .vertical:
            return .verticalContinuous
        case .horizontalContinuousLTR, .horizontalContinuousRTL:
            return .horizontalContinuous
        case .horizontalLTR, .horizontalRTL, .doublePageLTR, .doublePageRTL:
            return .paged
        }
    }

    private func isContinuousScrollAtStart() -> Bool {
        guard let snapshot = scrollTracker.geometry else { return true }
        let isVertical = activeMode == .vertical
        let viewportLength = max(1, isVertical ? snapshot.containerSize.height : snapshot.containerSize.width)
        let contentLength = isVertical ? snapshot.contentSize.height : snapshot.contentSize.width
        if contentLength <= viewportLength + 4 {
            return true
        }
        guard let firstFrame = scrollTracker.frames[0] else { return false }
        if isVertical {
            return firstFrame.minY >= snapshot.contentInsets.top - 2
        } else if activeMode.isRTL {
            let trailingEdge = viewportLength - snapshot.contentInsets.trailing
            return firstFrame.maxX <= trailingEdge + 2
        } else {
            return firstFrame.minX >= snapshot.contentInsets.leading - 2
        }
    }

    private func isContinuousScrollAtEnd() -> Bool {
        guard let snapshot = scrollTracker.geometry else { return true }
        let isVertical = activeMode == .vertical
        let viewportLength = max(1, isVertical ? snapshot.containerSize.height : snapshot.containerSize.width)
        let contentLength = isVertical ? snapshot.contentSize.height : snapshot.contentSize.width
        if contentLength <= viewportLength + 4 {
            return true
        }
        guard totalPages > 0, let lastFrame = scrollTracker.frames[totalPages - 1] else { return false }
        if isVertical {
            let bottomEdge = viewportLength - snapshot.contentInsets.bottom
            return lastFrame.maxY <= bottomEdge + 2
        } else if activeMode.isRTL {
            return lastFrame.minX >= snapshot.contentInsets.leading - 2
        } else {
            let trailingEdge = viewportLength - snapshot.contentInsets.trailing
            return lastFrame.maxX <= trailingEdge + 2
        }
    }

    private func resetViewportZoom(animated: Bool = true) {
        zoomController.reset(animated: animated)
    }

    private func toggleViewportDoubleTapZoom() {
        guard doubleTapZoomEnabled else { return }
        zoomController.toggleDoubleTapZoom(configuredScale: doubleTapZoomScale, animated: !reduceMotion)
    }

    private var visiblePageZoomed: Bool {
        isViewportZoomed ||
        ReaderPageTurnGuard.shouldBlockPageTurn(
            visibleScales: currentVisibleActionPages.map { pageTransforms[$0]?.scale ?? 1 }
        )
    }

    private var activeMode: ReaderMode {
        baseMode.effectiveMode(for: duo, smartAutoSpread: smartAutoSpread)
    }

    private var activeAIProcessingLabel: String? {
        if preferTranslation && preferSuperResolution {
            return client.t("aiProcessingPage")
        } else if preferTranslation {
            return client.t("aiTranslatingPage")
        } else if preferSuperResolution {
            return client.t("aiSuperResProcessing")
        }
        return nil
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                // Full-bleed reading canvas extending under iPhone Duo's vertical bar.
                readerBackground
                    .ignoresSafeArea()

                #if os(macOS)
                // The canvas also extends below the sidebar; this is the part beside it.
                Color.clear
                    .allowsHitTesting(false)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        pointerState.safeFrame = $0
                    }
                #endif

                if isLoadingSession && session == nil {
                    VStack(spacing: 14) {
                        ProgressView()
                            .tint(.white)
                        Text("\(client.t("opening")) \(request.title)…")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                    }
                    .padding(24)
                    .jhGlassCard(cornerRadius: 20)
                } else if let sessionError, session == nil {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.orange)
                        Text(sessionError)
                            .font(.subheadline)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 12) {
                            Button(client.t("retry")) {
                                startOpenSession()
                            }
                            .buttonStyle(.borderedProminent)
                            Button(client.t("close"), action: closeAndDismiss)
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(24)
                    .jhGlassCard(cornerRadius: 20)
                } else {
                    ReaderViewportZoomContainer(
                        controller: zoomController,
                        zoomAxis: currentZoomAxis,
                        isAtScrollStart: isContinuousScrollAtStart,
                        isAtScrollEnd: isContinuousScrollAtEnd
                    ) {
                        readerCanvas
                    }
                    #if os(macOS)
                    .overlay {
                        Color.clear
                            .allowsHitTesting(false)
                            .background {
                                ReaderInputMonitor(
                                    isEnabled: !isClientLocked,
                                    reloadBindings: reloadImageBindings,
                                    keyboardFocused: keyboardFocused && enableKeyboardNavigation,
                                    reload: { location, viewSize, overReader in
                                        let pages = pointerTargetPages(location: location, viewSize: viewSize, overReader: overReader)
                                        for page in pages {
                                            Task { await loadPage(page, forceRefresh: true) }
                                        }
                                    },
                                    zoom: { factor, location, viewSize in
                                        // AppKit NSView location has Y=0 at bottom; convert to top-left SwiftUI coordinates.
                                        let topLeftLocation = CGPoint(
                                            x: location.x,
                                            y: viewSize.height - location.y
                                        )
                                        zoomController.applyIncrementalZoom(
                                            factor: factor,
                                            location: topLeftLocation,
                                            in: viewSize
                                        )
                                    },
                                    scroll: { event, location, viewSize in
                                        handlePagedScroll(event, location: location, viewSize: viewSize)
                                    }
                                )
                            }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        pointerState.canvasFrame = $0
                    }
                    #endif
                    .ignoresSafeArea()
                    .onAppear {
                        zoomController.onZoomedChanged = { zoomed in
                            if isViewportZoomed != zoomed {
                                isViewportZoomed = zoomed
                            }
                        }
                    }
                    .onChange(of: activeMode) { _, _ in
                        scrollTracker.suppressPagedSelection()
                        resetViewportZoom(animated: false)
                    }
                }

                // Subtle corner status bar when HUD is hidden and showStatusInfo is enabled.
                if showStatusInfo && !isHUDVisible && session != nil {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            TimelineView(.periodic(from: .now, by: 30)) { context in
                                HStack(spacing: 8) {
                                    Text("\(displayedPageIndex + 1) / \(totalPages)")
                                        .monospacedDigit()
                                    Text(context.date, format: .dateTime.hour().minute())
                                        .monospacedDigit()
                                }
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.45), in: Capsule())
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .allowsHitTesting(false)
                }

                // Non-blocking floating translation progress pill over the live page image.
                if let progress = translationDownloadProgress {
                    translationDownloadPill(progress)
                } else if let progress = translateBatchProgress {
                    VStack {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            let label: String = progress.total <= 1
                                ? "\(client.t("translatingProgress"))…"
                                : "\(client.t("translatingProgress")) \(min(progress.completed + 1, progress.total))/\(progress.total)…"
                            Text(label)
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .jhGlassCapsule()
                        .padding(.top, 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                } else if !superResolvingPages.isEmpty {
                    VStack {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(client.t("superResolvingProgress"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .jhGlassCapsule()
                        .padding(.top, 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                // Bottom scrubber HUD anchored cleanly at the bottom edge when visible.
                if isHUDVisible {
                    #if os(macOS)
                    Color.clear
                        .safeAreaBar(edge: .bottom) {
                            bottomHUDBar
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                    pointerState.hudFrame = $0
                                }
                                .padding(.horizontal, 20)
                                .padding(.bottom, 12)
                        }
                        .transition(.opacity)
                    #else
                    VStack(spacing: 0) {
                        Spacer()
                        bottomHUDBar
                            .padding(.horizontal, 20)
                            .padding(.bottom, 12)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .horizontal)
                    .transition(.opacity)
                    #endif
                }

                // Draggable floating balls (1:1 finger tracking, edge snapping, persisted positions).
                if (!client.isLiteEdition && (showSuperResFloatingBall || showVoiceFloatingBall))
                    || showTranslationFloatingBall {
                    GeometryReader { geo in
                        ZStack {
                            if showSuperResFloatingBall && !client.isLiteEdition {
                                ReaderFloatingBallView(
                                    storageKey: "superRes",
                                    defaultYRatio: 0.38,
                                    containerSize: geo.size,
                                    systemImage: preferSuperResolution ? "wand.and.stars.inverse" : "wand.and.stars",
                                    accessibilityLabel: client.t("superResolution"),
                                    onTap: { preferSuperResolution.toggle() },
                                    onLongPress: { isAISuperResSettingsPresented = true }
                                )
                            }
                            if showTranslationFloatingBall {
                                ReaderFloatingBallView(
                                    storageKey: "translation",
                                    defaultYRatio: 0.52,
                                    containerSize: geo.size,
                                    systemImage: isTranslationOn ? "xmark" : "translate",
                                    accessibilityLabel: client.t(isTranslationOn ? "translationTurnOff" : "translationTurnOn"),
                                    onTap: { toggleTranslation() },
                                    onLongPress: { isAITranslationSettingsPresented = true }
                                )
                            }
                            if showVoiceFloatingBall && !client.isLiteEdition {
                                ReaderFloatingBallView(
                                    storageKey: "voice",
                                    defaultYRatio: 0.66,
                                    containerSize: geo.size,
                                    systemImage: isSpeakingVoice ? "stop.fill" : "waveform",
                                    accessibilityLabel: client.t("aiVoiceSettings"),
                                    onTap: { toggleSpeakCurrentPage() },
                                    onLongPress: { isAIVoiceSettingsPresented = true }
                                )
                            }
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                        .coordinateSpace(name: "readerFloatingBallSpace")
                    }
                    .ignoresSafeArea(.container, edges: .horizontal)
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .toolbar(isHUDVisible ? .visible : .hidden, for: .navigationBar)
            .statusBarHidden(!isHUDVisible)
            #else
            .toolbar(isHUDVisible && !isClientLocked ? .visible : .hidden)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: closeAndDismiss) {
                        Image(systemName: "chevron.backward")
                    }
                }
                #else
                ToolbarItem(placement: .navigation) {
                    Button(action: closeAndDismiss) {
                        Image(systemName: "chevron.backward")
                    }
                }
                #endif

                ToolbarItem(placement: .principal) {
                    if totalPages > 0 {
                        Text("\(displayedPageIndex + 1) / \(totalPages)")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText())
                            .animation(.snappy, value: displayedPageIndex)
                    }
                }

                #if os(iOS)
                ToolbarItemGroup(placement: .topBarTrailing) {
                    readerToolbarTrailingItems
                }
                #else
                ToolbarItemGroup(placement: .automatic) {
                    readerToolbarTrailingItems
                }
                #endif
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isHUDVisible)
        #if os(macOS)
        .focusable()
        .focusEffectDisabled()
        .focused($keyboardFocused)
        .onKeyPress(.leftArrow) {
            guard enableKeyboardNavigation, !isClientLocked else { return .ignored }
            handleStep(activeMode.isRTL ? 1 : -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard enableKeyboardNavigation, !isClientLocked else { return .ignored }
            handleStep(activeMode.isRTL ? -1 : 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard enableKeyboardNavigation, !isClientLocked else { return .ignored }
            handleStep(-1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard enableKeyboardNavigation, !isClientLocked else { return .ignored }
            handleStep(1)
            return .handled
        }
        .onKeyPress(.space) {
            guard enableKeyboardNavigation, !isClientLocked else { return .ignored }
            handleStep(1)
            return .handled
        }
        .onKeyPress(.escape) {
            guard !isClientLocked else { return .ignored }
            closeAndDismiss()
            return .handled
        }
        #endif
        .onReceive(client.$isLocked) { locked in
            isClientLocked = locked
            #if os(macOS)
            guard !locked else { return }
            // Locking disables the reader, which drops its keyboard focus.
            Task { @MainActor in
                await Task.yield()
                keyboardFocused = true
            }
            #endif
        }
        .sheet(
            isPresented: Binding(
                get: { !isClientLocked && ocrResultText != nil },
                set: { if !$0 { ocrResultText = nil } }
            )
        ) {
            ocrSheet
        }
        .sheet(isPresented: $isBookmarkListPresented.gated(by: isClientLocked)) {
            bookmarkListSheet
        }
        .task(id: showThumbnailStrip) {
            if showThumbnailStrip { await prefetchThumbnails(around: currentPage) }
        }
        .sheet(isPresented: $isAITranslationSettingsPresented.gated(by: isClientLocked)) {
            NavigationStack {
                ImageTranslationSettingsView(client: client, values: $aiTranslationConfig)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(client.t("done")) {
                                isAITranslationSettingsPresented = false
                            }
                        }
                    }
            }
            .jhSettingsSheet()
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .task {
                if let status = try? await client.getAIStatus() {
                    aiTranslationConfig = status.imageTranslation
                }
            }
        }
        .sheet(isPresented: $isAIVoiceSettingsPresented.gated(by: isClientLocked), onDismiss: {
            Task {
                if let status = try? await client.getAIStatus() {
                    aiVoiceConfig = status.fishAudio
                }
            }
        }) {
            NavigationStack {
                ReaderVoiceConfigSheetView(
                    client: client,
                    values: $aiVoiceConfig,
                    showVoiceFloatingBall: $showVoiceFloatingBall
                )
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(client.t("done")) {
                            isAIVoiceSettingsPresented = false
                        }
                    }
                }
            }
            .jhSettingsSheet()
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .task {
                if let status = try? await client.getAIStatus() {
                    aiVoiceConfig = status.fishAudio
                }
            }
        }
        .sheet(isPresented: $isAISuperResSettingsPresented.gated(by: isClientLocked)) {
            NavigationStack {
                SuperResolutionSettingsView(client: client, values: $aiSuperResConfig)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(client.t("done")) {
                                isAISuperResSettingsPresented = false
                            }
                        }
                    }
            }
            .jhSettingsSheet()
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .task {
                if let status = try? await client.getAIStatus() {
                    aiSuperResConfig = status.superResolution
                }
            }
        }
        .task {
            #if os(macOS)
            keyboardFocused = true
            #endif
            if let status = try? await client.getAIStatus() {
                aiVoiceConfig = status.fishAudio
            }
            await openSession()
        }
        .onAppear {
            volumeKeyContext.duo = duo
        }
        .onChange(of: duo) { oldMetrics, metrics in
            volumeKeyContext.duo = metrics
            if ReaderContinuousResizeAnchor.sizeChanged(from: oldMetrics.viewportSize, to: metrics.viewportSize) {
                scrollTracker.suppressPagedSelection()
            }
            guard hasLoadedSessionSettings, !suppressReadSettingPersistence else { return }
            normalizeCurrentPageIfNeeded()
        }
        .onDisappear {
            sessionLifetime.viewAlive = false
            sessionLifetime.openTask?.cancel()
            performanceGovernor.stop()
            stopAutoTurn()
            autoSpeakTask?.cancel()
            autoSpeakTask = nil
            cancelSpeechRequest()
            speechPlayer.stop()
            Task { _ = try? await client.stopSpeech() }
            verticalJumpTask?.cancel()
            scrollTracker.reset()
            pageWarmingTask?.cancel()
            pageWarmingTask = nil
            saveProgressTask?.cancel()
            saveProgressTask = nil
            thumbnailWarmingTask?.cancel()
            thumbnailWarmingTask = nil
            lanThumbnailTask?.cancel()
            lanThumbnailTask = nil
            lanThumbnails.removeAll()
            lanThumbnailsUnavailable = false
            loadedThumbnailRanges.removeAll()
            loadingThumbnailRanges.removeAll()
            thumbnails.removeAll()
            isTranslationOn = false
            translationSyncTask?.cancel()
            translationSetupTask?.cancel()
            cancelBatchTranslation()
            superResolvingPages = []
            preferTranslation = false
            applyKeepAwake(false)
            hostHooks?.setVolumeKeyPagingEnabled?(false, nil)
            if let sessionId = session?.sessionId {
                session = nil
                let loader = imageLoader
                Task {
                    await loader?.removeMemoryImageBytes(prefix: "mem://reader/\(sessionId)/")
                    _ = try? await client.closeReaderSession(sessionId: sessionId)
                }
            }
        }
        .modifier(TranslationDownloadAlert(
            client: client,
            models: $missingTranslationModels,
            pageCount: translateBatchCount,
            onConfirm: { downloadTranslationModels() },
            onPageCountChange: { syncContinuousTranslation(after: 0) }
        ))
        .onReceive(client.$lastSettingsChange) { change in
            guard change?.section == "ai", change?.key == "imageTranslation" else { return }
            translationRevision += 1
            // Overlay text kept from before the change is stale; ask again for it.
            pagesAwaitingTranslation = pagesAwaitingTranslation.mapValues {
                ReaderPageImageDTO(pageIndex: $0.pageIndex, filePath: $0.filePath, isTranslated: true)
            }
            retranslateAfterImageSettingsChange()
        }
        .onChange(of: currentPage) { _, newPage in
            if activeMode.isDoublePage {
                let lead = ReaderSpreadLayout.normalizedLeadPage(
                    pageIndex: newPage,
                    totalPages: totalPages,
                    displayFirstPageAlone: displayFirstPageAlone,
                    isRTL: activeMode.isRTL
                )
                if lead != newPage {
                    currentPage = lead
                    return
                }
            }
            prunePageTransforms()
            if !isScrubbingSlider {
                let nextSlider = Double(newPage)
                lastSyncedSliderValue = nextSlider
                sliderValue = nextSlider
            }
            onPageChanged(to: newPage)
        }
        .onChange(of: preferSuperResolution) { _, enabled in
            if enabled {
                client.showLocalToast(client.t("superResEnhancingCurrent"))
                enhanceVisiblePagesInPlace()
            } else {
                client.showLocalToast(client.t("superResTurnedOff"))
                restoreOriginalForSuperResolvedPages()
            }
        }
        .onChange(of: baseMode) { _, newMode in
            scrollTracker.reset()
            lastGeometryResolvedPage = -1
            let resolvedMode = newMode.effectiveMode(for: duo, smartAutoSpread: smartAutoSpread)
            if resolvedMode == .vertical || resolvedMode.isHorizontalContinuous {
                armContinuousJump(to: currentPage)
                lastGeometryResolvedPage = currentPage
                jumpSerial += 1
                // Switching horizontalContinuousLTR ↔ horizontalContinuousRTL stays in
                // the same canvas branch, so `onAppear` (the other place that arms
                // this flag) never runs again.
                continuousScrollArmed = true
            } else {
                continuousScrollArmed = false
            }
            if !suppressReadSettingPersistence {
                normalizeCurrentPageIfNeeded(mode: resolvedMode)
            }
            persistReadSetting("readDirection", value: .string(newMode.dartReadDirection))
        }
        .onChange(of: smartAutoSpread) { _, _ in
            guard !suppressReadSettingPersistence else { return }
            normalizeCurrentPageIfNeeded()
        }
        .onChange(of: displayFirstPageAlone) { _, enabled in
            scrollTracker.suppressPagedSelection()
            if !suppressReadSettingPersistence {
                normalizeCurrentPageIfNeeded()
            }
            persistReadSetting("displayFirstPageAlone", value: .bool(enabled))
        }
        .onChange(of: keepScreenAwake) { _, enabled in
            applyKeepAwake(enabled)
            persistReadSetting("keepScreenAwakeWhenReading", value: .bool(enabled))
        }
        .onChange(of: doubleTapZoomEnabled) { _, enabled in
            persistReadSetting("enableDoubleTapToScaleUp", value: .bool(enabled))
        }
        .onChange(of: volumeKeyPaging) { _, enabled in
            configureVolumePaging(enabled)
            persistReadSetting("enablePageTurnByVolumeKeys", value: .bool(enabled))
        }
        .onChange(of: showStatusInfo) { _, enabled in
            persistReadSetting("showStatusInfo", value: .bool(enabled))
        }
        .onChange(of: autoTurnInterval) { _, interval in
            persistReadSetting("autoModeInterval", value: .double(interval))
        }
        .onChange(of: isAutoTurnActive) { _, active in
            if active {
                startAutoTurn()
            } else {
                stopAutoTurn()
            }
        }
    }

    // MARK: - Reader Canvas

    @ViewBuilder
    private var readerCanvas: some View {
        switch activeMode {
        case .vertical:
            verticalCanvas
        case .horizontalContinuousLTR, .horizontalContinuousRTL:
            horizontalContinuousCanvas
        case .doublePageLTR, .doublePageRTL, .horizontalLTR, .horizontalRTL:
            horizontalCanvas
        }
    }

    // Folding changes only the spread data, never the canvas's structural branch.
    @ViewBuilder
    private var horizontalCanvas: some View {
        let spreads = activeMode.isDoublePage
            ? ReaderSpreadLayout.computeSpreads(totalPages: totalPages, displayFirstPageAlone: displayFirstPageAlone, isRTL: activeMode.isRTL)
            : (0..<totalPages).map { [$0] }
        let spreadIndex = ReaderSpreadLayout.spreadIndex(forPage: currentPage, in: spreads)
        let pages = spreads.indices.contains(spreadIndex) ? spreads[spreadIndex] : [currentPage]
        #if os(iOS)
        if followSwipe {
            TabView(selection: Binding(
                get: { spreadIndex },
                set: { next in
                    guard Date() >= scrollTracker.pagedSelectionSuppressUntil,
                          spreads.indices.contains(next),
                          let leadPage = spreads[next].min(),
                          !spreads[next].contains(currentPage) else { return }
                    currentPage = leadPage
                }
            )) {
                ForEach(Array(spreads.enumerated()), id: \.offset) { index, pages in
                    spreadSurface(pages)
                        .tag(index)
                        .environment(\.layoutDirection, .leftToRight)
                        .onAppear {
                            for page in pages { Task { await loadPage(page) } }
                        }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .scrollDisabled(visiblePageZoomed)
            .environment(\.layoutDirection, activeMode.isRTL ? .rightToLeft : .leftToRight)
            .id("\(activeMode.rawValue)-\(totalPages)-\(displayFirstPageAlone)")
        } else {
            spreadSurface(pages)
                .id(spreadIndex)
                .transition(pageTurnTransition)
                .animation(pageTurnAnimation ? .easeInOut(duration: 0.22) : nil, value: spreadIndex)
                // Match the TabView branch: the spread's HStack (and its page
                // hit-testing) is always laid out left-to-right, independent of the
                // ambient layout direction. RTL reading is expressed by the spread
                // array order, not by flipping the stack.
                .environment(\.layoutDirection, .leftToRight)
                .simultaneousGesture(horizontalSwipeGesture)
        }
        #else
        ZStack {
            spreadSurface(pages)
                .id(spreadIndex)
                .transition(pageTurnTransition)
        }
        .clipped()
        .animation(pageTurnAnimation ? .easeInOut(duration: 0.22) : nil, value: spreadIndex)
        .simultaneousGesture(horizontalSwipeGesture)
        #endif
    }

    private func spreadSurface(_ pages: [Int]) -> some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                ForEach(Array(pages.enumerated()), id: \.element) { position, index in
                    let alignment: HorizontalAlignment = pages.count == 2 ? (position == 0 ? .trailing : .leading) : .center
                    pageSurface(for: index, fitMode: .paged(horizontalAlignment: alignment), handleTapLocally: false)
                }
            }
            .contentShape(Rectangle())
            .modifier(ExclusiveTapModifier(
                enabled: true,
                doubleTapEnabled: doubleTapZoomEnabled,
                onDoubleTap: { location in
                    guard let page = pageAt(location, in: proxy.size, pages: pages) else { return }
                    toggleSpreadZoom(page)
                },
                onSingleTap: { location in
                    let zone = ReaderTapZone.resolve(
                        normalizedX: location.x / max(1, proxy.size.width),
                        mode: activeMode,
                        enableTappingToTurnPage: enableTappingToTurnPage,
                        reverseTurnPageDirection: reverseTurnPageDirection
                    )
                    handleTapZone(zone)
                }
            ))
        }
    }

    private var pageTurnTransition: ReaderPageTurnTransition {
        ReaderPageTurnTransition(motion: pageTurnMotion, reduceMotion: reduceMotion)
    }

    /// Call right before `currentPage` changes.
    private func preparePageTurn(forward: Bool) {
        pageTurnMotion.movesLeft = activeMode.isRTL ? !forward : forward
        pageTurnMotion.width = zoomController.viewportSize.width
    }

    private var horizontalSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 48)
            .onEnded { value in
                guard !visiblePageZoomed,
                      abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                if value.translation.width < -50 {
                    handleStep(activeMode.isRTL ? -1 : 1)
                } else if value.translation.width > 50 {
                    handleStep(activeMode.isRTL ? 1 : -1)
                }
            }
    }

    private var verticalCanvas: some View {
        GeometryReader { viewportProxy in
            let viewportWidth = max(1, viewportProxy.size.width)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<totalPages, id: \.self) { index in
                            pageSurface(
                                for: index,
                                fitMode: .verticalContinuous,
                                viewportWidth: viewportWidth
                            )
                            .id(index)
                            .onGeometryChange(for: CGRect.self) { geo in
                                let raw = geo.frame(in: .named("readerContinuousViewport"))
                                return CGRect(
                                    x: (raw.origin.x / 4).rounded() * 4,
                                    y: (raw.origin.y / 4).rounded() * 4,
                                    width: raw.size.width.rounded(),
                                    height: raw.size.height.rounded()
                                )
                            } action: { frame in
                                let previousHeight = scrollTracker.itemLengths[index]
                                let previousCrossWidth = scrollTracker.itemCrossLengths[index]
                                scrollTracker.itemLengths[index] = frame.height
                                scrollTracker.itemCrossLengths[index] = frame.width
                                scrollTracker.frames[index] = frame
                                let skipCompensation = ReaderContinuousResizeAnchor.shouldSkipSingleItemCompensation(
                                    isViewportResizing: scrollTracker.isViewportResizing,
                                    previousCrossAxisLength: previousCrossWidth,
                                    currentCrossAxisLength: frame.width,
                                    expectedViewportCrossAxisLength: viewportWidth
                                )
                                if scrollTracker.isViewportResizing,
                                   let anchor = scrollTracker.resizeAnchor,
                                   index == anchor.pageIndex,
                                   abs(frame.width - viewportWidth) <= 2.5 {
                                    restoreContinuousResizeAnchor(
                                        proxy: proxy,
                                        isVertical: true,
                                        allowProxyFallbackOnStaleFrame: false
                                    )
                                    publishContinuousVisiblePages()
                                    return
                                }
                                if !skipCompensation,
                                   let previousHeight,
                                   index < currentPage,
                                   pendingVerticalJump == nil,
                                   scrollTracker.scrollPhase != .interacting,
                                   let snapshot = scrollTracker.geometry,
                                   previousHeight > 1,
                                   frame.height > 1 {
                                    let delta = frame.height - previousHeight
                                    if abs(delta) > 1.5 {
                                        let baseY = scrollTracker.pendingTargetOffsetY ?? snapshot.contentOffset.y
                                        let compensatedY = max(0, baseY + delta)
                                        scrollTracker.pendingTargetOffsetY = compensatedY
                                        scrollTracker.suppressReconcileUntil = Date().addingTimeInterval(0.22)
                                        var tx = Transaction()
                                        tx.disablesAnimations = true
                                        withTransaction(tx) {
                                            verticalScrollPosition.scrollTo(y: compensatedY)
                                        }
                                        publishContinuousVisiblePages()
                                        return
                                    }
                                }
                                if pendingVerticalJump != nil, !scrollTracker.isViewportResizing {
                                    reconcileContinuousCurrentPage()
                                    publishContinuousVisiblePages()
                                }
                            }
                            .onAppear {
                                if shouldLoadOnAppear(index) {
                                    Task { await loadPage(index) }
                                }
                            }
                            .onDisappear {
                                cancelOffscreenPageLoad(index)
                                scrollTracker.frames.removeValue(forKey: index)
                                scrollTracker.itemLengths.removeValue(forKey: index)
                                scrollTracker.itemCrossLengths.removeValue(forKey: index)
                                publishContinuousVisiblePages()
                            }
                        }
                    }
                }
                .coordinateSpace(name: "readerContinuousViewport")
                .scrollPosition($verticalScrollPosition)
                .onScrollPhaseChange { _, newPhase in
                    scrollTracker.scrollPhase = newPhase
                    if newPhase == .interacting {
                        scrollTracker.pendingTargetOffsetY = nil
                        scrollTracker.clearResizeLock()
                    }
                }
                .onScrollGeometryChange(for: ScrollGeometrySnapshot.self) { geo in
                    ScrollGeometrySnapshot(
                        contentOffset: CGPoint(
                            x: (geo.contentOffset.x / 2).rounded() * 2,
                            y: (geo.contentOffset.y / 2).rounded() * 2
                        ),
                        contentSize: geo.contentSize,
                        containerSize: geo.containerSize,
                        contentInsets: geo.contentInsets
                    )
                } action: { _, snapshot in
                    let previousGeometry = scrollTracker.geometry
                    let containerChanged = previousGeometry.map {
                        ReaderContinuousResizeAnchor.sizeChanged(from: $0.containerSize, to: snapshot.containerSize)
                    } ?? false
                    if containerChanged, let previousGeometry {
                        handleContinuousViewportResize(
                            oldSize: previousGeometry.containerSize,
                            newSize: snapshot.containerSize,
                            proxy: proxy,
                            isVertical: true
                        )
                    }
                    let offsetMoved: Bool = {
                        guard let last = scrollTracker.lastObservedOffset else { return false }
                        return abs(snapshot.contentOffset.y - last.y) > 0.5
                    }()
                    scrollTracker.geometry = snapshot
                    scrollTracker.lastObservedOffset = snapshot.contentOffset
                    if let target = scrollTracker.pendingTargetOffsetY,
                       abs(snapshot.contentOffset.y - target) < 2 {
                        scrollTracker.pendingTargetOffsetY = nil
                    }
                    guard continuousScrollArmed else { return }
                    if !scrollTracker.isViewportResizing,
                       scrollTracker.resizeAnchor == nil,
                       (pendingVerticalJump != nil
                        || ((offsetMoved || scrollTracker.scrollPhase.isScrolling)
                            && Date() >= scrollTracker.suppressReconcileUntil)) {
                        reconcileContinuousCurrentPage()
                    }
                    publishContinuousVisiblePages()
                }
                .onChange(of: viewportProxy.size) { oldSize, newSize in
                    handleContinuousViewportResize(
                        oldSize: oldSize,
                        newSize: newSize,
                        proxy: proxy,
                        isVertical: true
                    )
                }
                .scrollEdgeEffectHidden(true, for: [.top, .bottom])
                .onAppear {
                    continuousScrollArmed = false
                    scrollTracker.lastViewportSize = viewportProxy.size
                    if currentPage > 0 {
                        armContinuousJump(to: currentPage)
                    }
                    lastGeometryResolvedPage = currentPage
                    proxy.scrollTo(currentPage, anchor: .top)
                    continuousScrollArmed = true
                }
                .task(id: session?.sessionId) {
                    await Task.yield()
                    if activeMode == .vertical {
                        proxy.scrollTo(currentPage, anchor: .top)
                    }
                }
                .onChange(of: jumpSerial) { _, _ in
                    lastGeometryResolvedPage = currentPage
                    proxy.scrollTo(currentPage, anchor: .top)
                }
            }
        }
    }

    private var horizontalContinuousCanvas: some View {
        GeometryReader { viewportProxy in
            let viewportHeight = max(1, viewportProxy.size.height)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(0..<totalPages, id: \.self) { index in
                            pageSurface(
                                for: index,
                                fitMode: .horizontalContinuous(viewportHeight: viewportHeight)
                            )
                            .id(index)
                            .environment(\.layoutDirection, .leftToRight)
                            .onGeometryChange(for: CGRect.self) { geo in
                                let raw = geo.frame(in: .named("readerContinuousViewport"))
                                return CGRect(
                                    x: (raw.origin.x / 4).rounded() * 4,
                                    y: (raw.origin.y / 4).rounded() * 4,
                                    width: raw.size.width.rounded(),
                                    height: raw.size.height.rounded()
                                )
                            } action: { frame in
                                let previousWidth = scrollTracker.itemLengths[index]
                                let previousCrossHeight = scrollTracker.itemCrossLengths[index]
                                scrollTracker.itemLengths[index] = frame.width
                                scrollTracker.itemCrossLengths[index] = frame.height
                                scrollTracker.frames[index] = frame
                                let skipCompensation = ReaderContinuousResizeAnchor.shouldSkipSingleItemCompensation(
                                    isViewportResizing: scrollTracker.isViewportResizing,
                                    previousCrossAxisLength: previousCrossHeight,
                                    currentCrossAxisLength: frame.height,
                                    expectedViewportCrossAxisLength: viewportHeight
                                )
                                if scrollTracker.isViewportResizing,
                                   let anchor = scrollTracker.resizeAnchor,
                                   index == anchor.pageIndex,
                                   abs(frame.height - viewportHeight) <= 2.5 {
                                    restoreContinuousResizeAnchor(
                                        proxy: proxy,
                                        isVertical: false,
                                        allowProxyFallbackOnStaleFrame: false
                                    )
                                    publishContinuousVisiblePages()
                                    return
                                }
                                if !skipCompensation,
                                   !activeMode.isRTL,
                                   let previousWidth,
                                   index < currentPage,
                                   pendingVerticalJump == nil,
                                   scrollTracker.scrollPhase != .interacting,
                                   let snapshot = scrollTracker.geometry,
                                   previousWidth > 1,
                                   frame.width > 1 {
                                    let delta = frame.width - previousWidth
                                    if abs(delta) > 1.5 {
                                        let baseX = scrollTracker.pendingTargetOffsetX ?? snapshot.contentOffset.x
                                        let compensatedX = max(0, baseX + delta)
                                        scrollTracker.pendingTargetOffsetX = compensatedX
                                        scrollTracker.suppressReconcileUntil = Date().addingTimeInterval(0.22)
                                        var tx = Transaction()
                                        tx.disablesAnimations = true
                                        withTransaction(tx) {
                                            horizontalScrollPosition.scrollTo(x: compensatedX)
                                        }
                                        publishContinuousVisiblePages()
                                        return
                                    }
                                }
                                if pendingVerticalJump != nil, !scrollTracker.isViewportResizing {
                                    reconcileContinuousCurrentPage()
                                    publishContinuousVisiblePages()
                                }
                            }
                            .onAppear {
                                if shouldLoadOnAppear(index) {
                                    Task { await loadPage(index) }
                                }
                            }
                            .onDisappear {
                                cancelOffscreenPageLoad(index)
                                scrollTracker.frames.removeValue(forKey: index)
                                scrollTracker.itemLengths.removeValue(forKey: index)
                                scrollTracker.itemCrossLengths.removeValue(forKey: index)
                                publishContinuousVisiblePages()
                            }
                        }
                    }
                }
                .coordinateSpace(name: "readerContinuousViewport")
                .scrollPosition($horizontalScrollPosition)
                .onScrollPhaseChange { _, newPhase in
                    scrollTracker.scrollPhase = newPhase
                    if newPhase == .interacting {
                        scrollTracker.pendingTargetOffsetX = nil
                        scrollTracker.clearResizeLock()
                    }
                }
                .onScrollGeometryChange(for: ScrollGeometrySnapshot.self) { geo in
                    ScrollGeometrySnapshot(
                        contentOffset: CGPoint(
                            x: (geo.contentOffset.x / 2).rounded() * 2,
                            y: (geo.contentOffset.y / 2).rounded() * 2
                        ),
                        contentSize: geo.contentSize,
                        containerSize: geo.containerSize,
                        contentInsets: geo.contentInsets
                    )
                } action: { _, snapshot in
                    let previousGeometry = scrollTracker.geometry
                    let containerChanged = previousGeometry.map {
                        ReaderContinuousResizeAnchor.sizeChanged(from: $0.containerSize, to: snapshot.containerSize)
                    } ?? false
                    if containerChanged, let previousGeometry {
                        handleContinuousViewportResize(
                            oldSize: previousGeometry.containerSize,
                            newSize: snapshot.containerSize,
                            proxy: proxy,
                            isVertical: false
                        )
                    }
                    let offsetMoved: Bool = {
                        guard let last = scrollTracker.lastObservedOffset else { return false }
                        return abs(snapshot.contentOffset.x - last.x) > 0.5
                    }()
                    scrollTracker.geometry = snapshot
                    scrollTracker.lastObservedOffset = snapshot.contentOffset
                    if let target = scrollTracker.pendingTargetOffsetX,
                       abs(snapshot.contentOffset.x - target) < 2 {
                        scrollTracker.pendingTargetOffsetX = nil
                    }
                    guard continuousScrollArmed else { return }
                    if !scrollTracker.isViewportResizing,
                       scrollTracker.resizeAnchor == nil,
                       (pendingVerticalJump != nil
                        || ((offsetMoved || scrollTracker.scrollPhase.isScrolling)
                            && Date() >= scrollTracker.suppressReconcileUntil)) {
                        reconcileContinuousCurrentPage()
                    }
                    publishContinuousVisiblePages()
                }
                .onChange(of: viewportProxy.size) { oldSize, newSize in
                    handleContinuousViewportResize(
                        oldSize: oldSize,
                        newSize: newSize,
                        proxy: proxy,
                        isVertical: false
                    )
                }
                .environment(\.layoutDirection, activeMode.isRTL ? .rightToLeft : .leftToRight)
                .scrollEdgeEffectHidden(true, for: [.leading, .trailing, .top, .bottom])
                .onAppear {
                    continuousScrollArmed = false
                    scrollTracker.lastViewportSize = viewportProxy.size
                    if currentPage > 0 {
                        armContinuousJump(to: currentPage)
                    }
                    lastGeometryResolvedPage = currentPage
                    proxy.scrollTo(currentPage, anchor: .center)
                    continuousScrollArmed = true
                }
                .task(id: session?.sessionId) {
                    await Task.yield()
                    if activeMode.isHorizontalContinuous {
                        proxy.scrollTo(currentPage, anchor: .center)
                    }
                }
                .onChange(of: jumpSerial) { _, _ in
                    lastGeometryResolvedPage = currentPage
                    proxy.scrollTo(currentPage, anchor: .center)
                }
            }
        }
    }

    private func pageSurface(
        for index: Int,
        fitMode: ReaderPageFitMode,
        handleTapLocally: Bool = true,
        viewportWidth: CGFloat? = nil
    ) -> some View {
        let tapHandler: ((ReaderTapZone) -> Void)? = handleTapLocally ? { zone in handleTapZone(zone) } : nil
        let source = thumbnailSource(for: index, includePageImage: false)
        let preview = (enableProgressiveImagePipeline && source.isAvailable) ? imageLoader?.cachedImage(
            url: source.url, localPath: source.localPath,
            maxPixelSize: ReaderThumbnailSource.detailPixelSize, spriteCropRect: source.spriteCropRect
        ) ?? imageLoader?.cachedImage(
            url: source.url, localPath: source.localPath,
            maxPixelSize: ReaderThumbnailSource.maxPixelSize, spriteCropRect: source.spriteCropRect
        ) : nil
        return ZoomableReaderPageView(
            pageIndex: index,
            pageState: pageStates[index] ?? .idle,
            transform: .constant(ReaderPageTransform()),
            mode: activeMode,
            doubleTapZoomEnabled: doubleTapZoomEnabled,
            doubleTapZoomScale: doubleTapZoomScale,
            readerBackground: readerBackground,
            enableTappingToTurnPage: enableTappingToTurnPage,
            reverseTurnPageDirection: reverseTurnPageDirection,
            fitMode: fitMode,
            showTranslationOverlay: showTranslationOverlay,
            cachedPreview: preview,
            retryLabel: client.t("retry"),
            aiProcessingLabel: activeAIProcessingLabel,
            shareLabel: client.t("shareCurrentPage"),
            saveLabel: client.t("saveImageToPhotos"),
            recognizesTaps: handleTapLocally,
            imageLoadFailedLabel: client.t("statusFailed"),
            onRetry: {
                Task { await loadPage(index, forceRefresh: true) }
            },
            onTapZone: tapHandler,
            onSaveImage: { path in
                saveImageToPhotos(filePath: path)
            },
            knownAspectRatio: estimatedPageAspectRatio(for: index),
            onAspectRatioResolved: { ratio in
                if ratio.isFinite && ratio > 0 && knownPageAspectRatios[index] != ratio {
                    knownPageAspectRatios[index] = ratio
                }
            },
            enableInternalZoom: false,
            onExternalDoubleTapZoom: {
                toggleViewportDoubleTapZoom()
            },
            viewportWidth: viewportWidth,
            enableAdaptive3DLUT: !client.isLiteEdition && enableAdaptive3DLUT,
            enableHDRTVNet: !client.isLiteEdition && enableHDRTVNet,
            enableCoreImageEDR: enableCoreImageEDR,
            predictColorLut: client.isLiteEdition ? nil : { path in
                try? await client.predictColorLut(imagePath: path)
            },
            enhanceHdrtvnet: client.isLiteEdition ? nil : { path in
                try? await client.enhanceHdrtvnet(imagePath: path)
            }
        )
    }

    private func estimatedPageAspectRatio(for index: Int) -> CGFloat {
        if let known = knownPageAspectRatios[index], known.isFinite, known > 0 {
            return known
        }
        if let thumb = thumbnails[index]?.thumbnail,
           let w = thumb.thumbWidth, let h = thumb.thumbHeight, w > 0, h > 0 {
            let r = CGFloat(w / h)
            if r.isFinite, r > 0.2, r < 4.0 { return r }
        }
        if !knownPageAspectRatios.isEmpty {
            let sorted = knownPageAspectRatios.values.sorted()
            return min(2.5, max(0.35, sorted[sorted.count / 2]))
        }
        return 0.71
    }

    // MARK: - Native Liquid Glass Toolbar & Bottom HUD

    @ViewBuilder
    private var readerToolbarTrailingItems: some View {

        // 1. Super-Resolution & Color Enhancement dropdown (no color change)
        Menu {
            if !client.isLiteEdition {
                Toggle(isOn: $preferSuperResolution) {
                    Label(client.t("superResolution"), systemImage: "wand.and.stars")
                }

                Toggle(isOn: $enableAdaptive3DLUT) {
                    Label(client.t("adaptive3DLUT"), systemImage: "cube.transparent")
                }
                .onChange(of: enableAdaptive3DLUT) { _, enabled in
                    if enabled {
                        Task { await ensureAdaptive3DLUTModelInstalled() }
                    }
                }

                Toggle(isOn: $enableHDRTVNet) {
                    Label(client.t("hdrtvnetEnhancement"), systemImage: "sparkles.tv")
                }
                .onChange(of: enableHDRTVNet) { _, enabled in
                    if enabled {
                        Task { await ensureHDRTVNetModelPresent() }
                    }
                }
            }

            Toggle(isOn: $enableCoreImageEDR) {
                Label(client.t("coreImageEDR"), systemImage: "sun.max.fill")
            }

            if !client.isLiteEdition {
                Divider()

                Toggle(isOn: $showSuperResFloatingBall) {
                    Label(client.t("aiSuperResFloatingBallShow"), systemImage: "circle.inset.filled")
                }

                Button {
                    isAISuperResSettingsPresented = true
                } label: {
                    Label(client.t("settings"), systemImage: "gearshape")
                }
            }
        } label: {
            Image(systemName: "wand.and.stars")
                .foregroundStyle(Color.primary)
        }
        .accessibilityLabel(client.t("superResolution"))

        // 2. Translation dropdown (no color change)
        Menu {
            Toggle(isOn: Binding(get: { isTranslationOn }, set: { _ in toggleTranslation() })) {
                Label(client.t("translationTurnOn"), systemImage: "translate")
            }

            Button {
                retranslateAfterImageSettingsChange()
            } label: {
                Label(client.t("aiTranslationRetranslate"), systemImage: "arrow.clockwise")
            }
            .disabled(!pageStates.values.contains { state in
                if case .loaded(let dto) = state { return dto.isTranslated }
                return false
            })

            Button {
                showTranslationOverlay.toggle()
            } label: {
                Label(
                    client.t(showTranslationOverlay ? "hideTranslation" : "showTranslation"),
                    systemImage: showTranslationOverlay ? "eye.slash" : "eye"
                )
            }
            .disabled(!currentVisiblePagesAllTranslated)

            if hostHooks?.invokeLiveTextOCR != nil {
                Button {
                    Task { await runLiveTextOCR() }
                } label: {
                    Label(client.t("liveTextOCR"), systemImage: "text.viewfinder")
                }
                .disabled(isRunningOCR)
            }

            Divider()

            Toggle(isOn: $showTranslationFloatingBall) {
                Label(client.t("aiTranslationFloatingBallShow"), systemImage: "circle.inset.filled")
            }

            Button {
                isAITranslationSettingsPresented = true
            } label: {
                Label(client.t("aiTranslationSettings"), systemImage: "gearshape")
            }
        } label: {
            Image(systemName: "translate")
                .foregroundStyle(Color.primary)
        }
        .accessibilityLabel(client.t("aiImageTranslation"))

        // 3. Voice dropdown (no color change)
        if !client.isLiteEdition {
            Menu {
                Button {
                    toggleSpeakCurrentPage()
                } label: {
                    Label(
                        client.t(isSpeakingVoice ? "aiVoiceStopSpeak" : "aiVoiceSpeakPage"),
                        systemImage: isSpeakingVoice ? "stop.fill" : "play.fill"
                    )
                }

                Button {
                    speakCurrentPage(forceRegenerate: true)
                } label: {
                    Label(client.t("aiVoiceRespeakPage"), systemImage: "arrow.clockwise")
                }

                Divider()

                Toggle(isOn: $showVoiceFloatingBall) {
                    Label(client.t("aiVoiceFloatingBallShow"), systemImage: "circle.inset.filled")
                }

                Button {
                    isAIVoiceSettingsPresented = true
                } label: {
                    Label(client.t("aiVoiceSettings"), systemImage: "gearshape")
                }
            } label: {
                Image(systemName: "waveform")
                    .foregroundStyle(Color.primary)
            }
            .accessibilityLabel(client.t("aiVoiceSettings"))
        }

        Button {
            Task { await toggleBookmark() }
        } label: {
            Image(systemName: bookmarks.contains(currentPage) ? "bookmark.fill" : "bookmark")
                .foregroundStyle(bookmarks.contains(currentPage) ? .yellow : .primary)
        }
        .accessibilityLabel(client.t("bookmarks"))

        // Utility menu (non-AI page actions)
        Menu {
            Button {
                isBookmarkListPresented = true
            } label: {
                Label(client.l10n.bookBookmarks(bookmarks.count), systemImage: "bookmark.circle")
            }

            if let filePath = pageStates[currentPage]?.loadedFilePath {
                Divider()
                if !filePath.hasPrefix("mem://") {
                    ShareLink(item: URL(fileURLWithPath: filePath)) {
                        Label(client.t("shareCurrentPage"), systemImage: "square.and.arrow.up")
                    }
                }
                Button {
                    saveImageToPhotos(filePath: filePath)
                } label: {
                    Label(client.t("saveImageToPhotos"), systemImage: "square.and.arrow.down")
                }
            }

            if let toggleFullScreen = hostHooks?.toggleFullScreen {
                Divider()
                Button(action: toggleFullScreen) {
                    Label(client.t("toggleFullScreen"), systemImage: "arrow.up.left.and.arrow.down.right")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(Color.primary)
        }
        .accessibilityLabel(client.t("moreActions"))
    }

    private var sortedBookmarkPages: [Int] {
        ReaderBookmarkNavigation.sortedPages(bookmarks, totalPages: totalPages)
    }

    private var bottomHUDBar: some View {
        let pages = sortedBookmarkPages
        let controlWidth: CGFloat = 28
        let controlSpacing: CGFloat = 12

        return VStack(spacing: 8) {
            if showThumbnailStrip {
                if !pages.isEmpty {
                    bookmarkChips(pages)
                }
                thumbnailStrip
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if totalPages > 1, !pages.isEmpty {
                bookmarkRail(pages)
                    .padding(.horizontal, controlWidth + controlSpacing)
            }

            HStack(spacing: controlSpacing) {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy) {
                        showThumbnailStrip.toggle()
                    }
                } label: {
                    Image(systemName: showThumbnailStrip ? "rectangle.grid.1x2.fill" : "rectangle.grid.1x2")
                        .foregroundStyle(showThumbnailStrip ? Color.accentColor : Color.primary)
                        .frame(width: controlWidth, height: controlWidth)
                        .jhTouchTarget(outset: 8)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel(client.t("toggleThumbnailStrip"))

                if totalPages > 1 {
                    Slider(
                        value: $sliderValue,
                        in: 0...Double(totalPages - 1),
                        step: 1,
                        onEditingChanged: { editing in
                            isScrubbingSlider = editing
                            if !editing {
                                let target = max(0, min(totalPages - 1, Int(sliderValue.rounded())))
                                if target != currentPage {
                                    jumpToPage(target)
                                }
                            }
                        }
                    )
                    .tint(.accentColor)
                    .focusEffectDisabled()
                    .onChange(of: sliderValue) { _, newValue in
                        guard !isScrubbingSlider, newValue != lastSyncedSliderValue else { return }
                        let target = max(0, min(totalPages - 1, Int(newValue.rounded())))
                        if target != currentPage {
                            jumpToPage(target)
                        }
                    }
                } else {
                    Spacer()
                }

                Button {
                    isSettingsPopoverPresented.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundStyle(.primary)
                        .frame(width: controlWidth, height: controlWidth)
                        .jhTouchTarget(outset: 8)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel(client.t("readerSettings"))
                .popover(isPresented: $isSettingsPopoverPresented.gated(by: isClientLocked)) {
                    readerSettingsPopover
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .jhGlassCard(cornerRadius: 22)
    }

    private var thumbnailStrip: some View {
        ScrollViewReader { stripProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(0..<totalPages, id: \.self) { index in
                        Button {
                            jumpToBookmark(index)
                        } label: {
                            ZStack(alignment: .bottom) {
                                readerThumbnail(index)
                                    .frame(width: 44, height: 58)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                                Text("\(index + 1)")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.black.opacity(0.55), in: Capsule())
                                    .padding(.bottom, 3)
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(thumbnailBorder(for: index), lineWidth: 2)
                            )
                            .overlay(alignment: .topTrailing) {
                                if bookmarks.contains(index) {
                                    Image(systemName: "bookmark.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.yellow)
                                        .padding(3)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .id(index)
                        .task(id: session?.sessionId) {
                            // Scrolling the strip moves the queue to what is on screen.
                            if lanThumbnails[index] == nil, !lanThumbnailsUnavailable { syncLanThumbnails(around: index) }
                            await prefetchThumbnails(around: index)
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
            .frame(height: 62)
            .onScrollGeometryChange(for: ClosedRange<Int>?.self) { geo in
                ReaderThumbnailStripScroll.visibleIndexRange(
                    contentOffsetX: geo.contentOffset.x,
                    viewportWidth: geo.containerSize.width,
                    totalPages: totalPages
                )
            } action: { _, newRange in
                thumbnailStripVisibleRange = newRange
            }
            .onAppear { stripProxy.scrollTo(currentPage, anchor: .center) }
            .onChange(of: session?.sessionId) { _, _ in
                thumbnailStripVisibleRange = nil
                stripProxy.scrollTo(currentPage, anchor: .center)
            }
            .onChange(of: currentPage) { _, page in
                guard let anchor = ReaderThumbnailStripScroll.scrollAnchor(
                    for: page,
                    visibleRange: thumbnailStripVisibleRange
                ) else {
                    return
                }
                withAnimation(reduceMotion ? nil : .snappy) {
                    stripProxy.scrollTo(page, anchor: anchor)
                }
            }
        }
    }

    private func thumbnailBorder(for index: Int) -> Color {
        if index == currentPage { return .accentColor }
        return bookmarks.contains(index) ? .yellow : .clear
    }

    private func bookmarkChips(_ pages: [Int]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(pages, id: \.self) { page in
                    Button {
                        jumpToBookmark(page)
                    } label: {
                        Label("P.\(page + 1)", systemImage: "bookmark.fill")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(page == currentPage ? Color.black : Color.yellow)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 28)
                            .background(page == currentPage ? Color.yellow : Color.yellow.opacity(0.14), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(client.l10n.pageLabel(page))
                    .accessibilityAddTraits(page == currentPage ? .isSelected : [])
                }
            }
            .padding(.horizontal, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func bookmarkRail(_ pages: [Int]) -> some View {
        GeometryReader { geometry in
            // Match the native thumb-center travel as closely as possible.
            let inset = min(14, geometry.size.width / 2)
            let trackWidth = geometry.size.width - 2 * inset
            let rtl = layoutDirection == .rightToLeft
            let ordered = rtl ? Array(pages.reversed()) : pages
            let centers = ordered.map { page in
                let progress = ReaderBookmarkNavigation.normalizedProgress(for: page, totalPages: totalPages)
                return inset + (rtl ? 1 - progress : progress) * trackWidth
            }

            ForEach(ordered.indices, id: \.self) { index in
                let page = ordered[index]
                let x = centers[index]
                // Adjacent targets meet at the midpoint so neither steals the other's tap.
                let left = index > 0 ? (centers[index - 1] + x) / 2 : 0
                let right = index + 1 < centers.count ? (x + centers[index + 1]) / 2 : geometry.size.width
                let start = max(left, x - 14)
                let end = min(right, x + 14)
                let width = max(0, end - start)
                Button {
                    jumpToBookmark(page)
                } label: {
                    Image(systemName: width >= 11 ? "bookmark.fill" : "circle.fill")
                        .font(.system(size: width >= 11 ? 10 : min(5, width)))
                        .foregroundStyle(Color.yellow.opacity(page == currentPage ? 1 : 0.75))
                        .background {
                            if page == currentPage {
                                Circle().fill(Color.yellow.opacity(0.24)).padding(-4)
                            }
                        }
                        .offset(x: x - (start + end) / 2)
                        .frame(width: width, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(client.l10n.pageLabel(page))
                .accessibilityAddTraits(page == currentPage ? .isSelected : [])
                .position(x: (start + end) / 2, y: 14)
            }
        }
        .frame(height: 28)
    }

    private var readerSettingsPopover: some View {
        let l10n = client.l10n
        return JHSettingsForm {
            Section(l10n.t("readingMode")) {
                Picker(l10n.t("readingMode"), selection: $baseMode) {
                    ForEach(ReaderMode.selectableCases) { mode in
                        Label(l10n.readerModeTitle(mode), systemImage: mode.systemImage).tag(mode)
                    }
                }

                Toggle(l10n.t("showStatusInfo"), isOn: $showStatusInfo)

                Picker(l10n.t("translateBatchCount"), selection: $translateBatchCount) {
                    ForEach([1, 3, 5, 10], id: \.self) { count in
                        Text("\(count) \(l10n.t("pagesUnit"))").tag(count)
                    }
                }
            }

            Section(l10n.t("autoTurnPages")) {
                Toggle(l10n.t("autoTurnPages"), isOn: $isAutoTurnActive)
                Toggle(l10n.t("keepScreenAwake"), isOn: $keepScreenAwake)
                Toggle(l10n.t("doubleTapZoom"), isOn: $doubleTapZoomEnabled)
                if hostHooks?.setVolumeKeyPagingEnabled != nil {
                    Toggle(l10n.t("volumeButtonPaging"), isOn: $volumeKeyPaging)
                }
                Stepper(
                    "\(l10n.t("autoTurnPages")): \(String(format: "%.1fs", autoTurnInterval))",
                    value: $autoTurnInterval,
                    in: 1.0...15.0,
                    step: 0.5
                )
            }
        }
        #if os(macOS)
        .frame(width: 340, height: 420)
        #else
        .frame(minWidth: 300, minHeight: 360)
        #endif
    }

    private var ocrSheet: some View {
        NavigationStack {
            ScrollView {
                Text(ocrResultText ?? "")
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(client.t("liveTextOCR"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(client.t("done")) { ocrResultText = nil }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
    }

    private func thumbnailSource(for index: Int, includePageImage: Bool = true) -> ReaderThumbnailSource {
        // While the LAN device is sending previews, asking the site for the same
        // ones would only waste traffic.
        let waitsForLan = lanThumbnailTask != nil && !lanThumbnailsUnavailable
        return ReaderThumbnailSource(
            loadedFilePath: lanThumbnails[index] ?? (includePageImage ? pageStates[index]?.loadedFilePath : nil),
            entry: waitsForLan ? nil : thumbnails[index],
            fallback: waitsForLan ? nil : request.thumbnails[index]
        )
    }

    private func readerThumbnail(_ index: Int) -> some View {
        let source = thumbnailSource(for: index)
        let size = thumbnailPixelSize(for: source)
        return EHNativeImage(url: source.url, localPath: source.localPath,
                             maxPixelSize: size, spriteCropRect: source.spriteCropRect)
    }

    private func thumbnailPixelSize(for source: ReaderThumbnailSource) -> Int {
        if source.url != nil, imageLoader?.cachedImage(
            url: source.url, maxPixelSize: ReaderThumbnailSource.detailPixelSize, spriteCropRect: source.spriteCropRect
        ) != nil {
            return ReaderThumbnailSource.detailPixelSize
        }
        return ReaderThumbnailSource.maxPixelSize
    }

    private var bookmarkListSheet: some View {
        NavigationStack {
            List {
                if bookmarkListFailed {
                    Text(client.t("bookmarksLoadFailed")).foregroundStyle(.secondary)
                    Button(client.t("retry")) { Task { await loadBookmarkList() } }
                } else if bookmarks.isEmpty {
                    Text(client.t("noBookmarks")).foregroundStyle(.secondary)
                }
                ForEach(ReaderBookmarkNavigation.sortedPages(bookmarks, totalPages: totalPages), id: \.self) { index in
                    HStack(spacing: 8) {
                        Button {
                            jumpToBookmark(index)
                            isBookmarkListPresented = false
                        } label: {
                            HStack(spacing: 12) {
                                readerThumbnail(index)
                                    .frame(width: 44, height: 60)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(client.l10n.pageLabel(index)).foregroundStyle(.primary)
                                    if let note = bookmarkNotes[index], !note.isEmpty {
                                        Text(note).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if index == currentPage { Image(systemName: "checkmark") }
                            }
                        }
                        .buttonStyle(.plain)

                        Button(role: .destructive) {
                            Task { await removeBookmark(index) }
                        } label: {
                            Image(systemName: "trash")
                                .font(.body)
                                .foregroundStyle(.red)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(client.t("delete"))
                    }
                    .task { await prefetchThumbnails(around: index) }
                    .swipeActions {
                        Button(role: .destructive) {
                            Task { await removeBookmark(index) }
                        } label: { Label(client.t("delete"), systemImage: "trash") }
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            Task { await removeBookmark(index) }
                        } label: { Label(client.t("delete"), systemImage: "trash") }
                    }
                }
            }
            .navigationTitle(client.l10n.bookBookmarks(bookmarks.count))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(client.t("done")) { isBookmarkListPresented = false }
                }
            }
            .task { await loadBookmarkList() }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
    }

    private func loadBookmarkList() async {
        guard let session else { return }
        bookmarkListFailed = false
        do {
            let response = try await client.listReaderBookmarks(sessionId: session.sessionId)
            bookmarks = Set(response.bookmarks.map(\.pageIndex))
            bookmarkNotes = response.bookmarks.reduce(into: [:]) { $0[$1.pageIndex] = $1.note }
        } catch {
            bookmarkListFailed = true
        }
    }

    private func jumpToBookmark(_ index: Int) {
        jumpToPage(index)
    }

    private func jumpToPage(_ index: Int) {
        guard let raw = ReaderBookmarkNavigation.targetPage(index, totalPages: totalPages) else { return }
        let target = normalizedPageIndex(raw)
        if activeMode == .vertical || activeMode.isHorizontalContinuous {
            armContinuousJump(to: target)
            lastGeometryResolvedPage = target
        }
        if target != currentPage {
            preparePageTurn(forward: target > currentPage)
        }
        currentPage = target
        lastSyncedSliderValue = Double(target)
        sliderValue = Double(target)
        jumpSerial += 1
    }

    private func armContinuousJump(to target: Int) {
        verticalJumpTask?.cancel()
        pendingVerticalJump = target
        verticalJumpTask = Task {
            try? await Task.sleep(for: .milliseconds(550))
            if !Task.isCancelled { pendingVerticalJump = nil }
        }
    }

    private func isContinuousFramesAtStart(snapshot: ScrollGeometrySnapshot, isVertical: Bool) -> Bool {
        let viewportLength = max(1, isVertical ? snapshot.containerSize.height : snapshot.containerSize.width)
        guard let firstFrame = scrollTracker.frames[0] else { return false }
        if isVertical {
            return firstFrame.minY >= snapshot.contentInsets.top - 2
                && firstFrame.minY <= snapshot.contentInsets.top + 4
        } else if activeMode.isRTL {
            let trailingEdge = viewportLength - snapshot.contentInsets.trailing
            return firstFrame.maxX >= trailingEdge - 4 && firstFrame.maxX <= trailingEdge + 2
        } else {
            return firstFrame.minX >= snapshot.contentInsets.leading - 2
                && firstFrame.minX <= snapshot.contentInsets.leading + 4
        }
    }

    private func isContinuousFramesAtEnd(snapshot: ScrollGeometrySnapshot, isVertical: Bool) -> Bool {
        guard totalPages > 1,
              let lastFrame = scrollTracker.frames[totalPages - 1] else {
            return false
        }
        let viewportLength = max(1, isVertical ? snapshot.containerSize.height : snapshot.containerSize.width)
        let contentLength = isVertical ? snapshot.contentSize.height : snapshot.contentSize.width
        guard contentLength > viewportLength + 4 else { return false }
        if isVertical {
            let bottomEdge = viewportLength - snapshot.contentInsets.bottom
            return lastFrame.maxY <= bottomEdge + 2 && lastFrame.maxY >= bottomEdge - 4
        } else if activeMode.isRTL {
            return lastFrame.minX >= snapshot.contentInsets.leading - 2
                && lastFrame.minX <= snapshot.contentInsets.leading + 4
        } else {
            let trailingEdge = viewportLength - snapshot.contentInsets.trailing
            return lastFrame.maxX <= trailingEdge + 2 && lastFrame.maxX >= trailingEdge - 4
        }
    }

    private func handleContinuousViewportResize(
        oldSize: CGSize,
        newSize: CGSize,
        proxy: ScrollViewProxy,
        isVertical: Bool
    ) {
        let previousSize = scrollTracker.lastViewportSize ?? oldSize
        guard ReaderContinuousResizeAnchor.sizeChanged(from: previousSize, to: newSize) else {
            if scrollTracker.lastViewportSize == nil, newSize.width > 1, newSize.height > 1 {
                scrollTracker.lastViewportSize = newSize
            }
            return
        }
        scrollTracker.lastViewportSize = newSize
        guard continuousScrollArmed,
              let snapshot = scrollTracker.geometry,
              !scrollTracker.frames.isEmpty else {
            return
        }
        if scrollTracker.resizeAnchor == nil {
            let anchorPage = max(0, min(totalPages - 1, pendingVerticalJump ?? currentPage))
            let viewportLength = max(1, isVertical ? snapshot.containerSize.height : snapshot.containerSize.width)
            scrollTracker.resizeAnchor = ReaderContinuousResizeAnchor.capture(
                pageIndex: anchorPage,
                frame: scrollTracker.frames[anchorPage],
                viewportLength: viewportLength,
                isVertical: isVertical,
                isAtStart: isContinuousFramesAtStart(snapshot: snapshot, isVertical: isVertical),
                isAtEnd: isContinuousFramesAtEnd(snapshot: snapshot, isVertical: isVertical)
            )
        }
        scrollTracker.isViewportResizing = true
        scrollTracker.pendingTargetOffsetY = nil
        scrollTracker.pendingTargetOffsetX = nil
        scrollTracker.suppressReconcileUntil = Date().addingTimeInterval(0.45)

        scrollTracker.resizeSettleTask?.cancel()
        scrollTracker.resizeSettleTask = Task { @MainActor in
            // Wait for animated sidebar/window resize frames to settle before re-anchoring
            // so 240Hz animation frames do not trigger repeated scroll-offset jumps.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, scrollTracker.isViewportResizing else { return }
            restoreContinuousResizeAnchor(
                proxy: proxy,
                isVertical: isVertical,
                allowProxyFallbackOnStaleFrame: false
            )
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            restoreContinuousResizeAnchor(
                proxy: proxy,
                isVertical: isVertical,
                allowProxyFallbackOnStaleFrame: true
            )
            scrollTracker.isViewportResizing = false
            scrollTracker.resizeAnchor = nil
            scrollTracker.suppressReconcileUntil = Date().addingTimeInterval(0.15)
            scrollTracker.resizeSettleTask = nil
        }
    }

    private func restoreContinuousResizeAnchor(
        proxy: ScrollViewProxy,
        isVertical: Bool,
        allowProxyFallbackOnStaleFrame: Bool
    ) {
        guard let anchor = scrollTracker.resizeAnchor,
              anchor.pageIndex >= 0,
              anchor.pageIndex < totalPages else {
            return
        }
        var tx = Transaction()
        tx.disablesAnimations = true

        if !isVertical && activeMode.isRTL {
            let unit: UnitPoint = anchor.isAtStart ? .trailing : (anchor.isAtEnd ? .leading : .center)
            withTransaction(tx) {
                proxy.scrollTo(anchor.pageIndex, anchor: unit)
            }
            return
        }

        guard let snapshot = scrollTracker.geometry,
              let itemFrame = scrollTracker.frames[anchor.pageIndex] else {
            let unit: UnitPoint = isVertical
                ? (anchor.isAtStart ? .top : (anchor.isAtEnd ? .bottom : .top))
                : (anchor.isAtStart ? .leading : (anchor.isAtEnd ? .trailing : .center))
            withTransaction(tx) {
                proxy.scrollTo(anchor.pageIndex, anchor: unit)
            }
            return
        }

        if let expected = scrollTracker.lastViewportSize {
            let crossMatches = isVertical
                ? abs(itemFrame.width - expected.width) <= 2.5
                : abs(itemFrame.height - expected.height) <= 2.5
            if !crossMatches {
                if allowProxyFallbackOnStaleFrame {
                    let unit: UnitPoint = isVertical
                        ? (anchor.isAtStart ? .top : (anchor.isAtEnd ? .bottom : .top))
                        : (anchor.isAtStart ? .leading : (anchor.isAtEnd ? .trailing : .center))
                    withTransaction(tx) {
                        proxy.scrollTo(anchor.pageIndex, anchor: unit)
                    }
                }
                return
            }
        }

        let currentOffset = isVertical ? snapshot.contentOffset.y : snapshot.contentOffset.x
        if !allowProxyFallbackOnStaleFrame {
            let pendingTarget = isVertical ? scrollTracker.pendingTargetOffsetY : scrollTracker.pendingTargetOffsetX
            if let pendingTarget, abs(currentOffset - pendingTarget) > 2 {
                return
            }
        }

        let targetOffset = anchor.targetOffset(
            currentOffset: currentOffset,
            contentLength: isVertical ? snapshot.contentSize.height : snapshot.contentSize.width,
            viewportLength: isVertical ? snapshot.containerSize.height : snapshot.containerSize.width,
            leadingInset: isVertical ? snapshot.contentInsets.top : snapshot.contentInsets.leading,
            trailingInset: isVertical ? snapshot.contentInsets.bottom : snapshot.contentInsets.trailing,
            itemFrame: itemFrame,
            isVertical: isVertical
        )
        guard let targetOffset else { return }

        scrollTracker.suppressReconcileUntil = Date().addingTimeInterval(0.25)
        withTransaction(tx) {
            if isVertical {
                scrollTracker.pendingTargetOffsetY = targetOffset
                verticalScrollPosition.scrollTo(y: targetOffset)
            } else {
                scrollTracker.pendingTargetOffsetX = targetOffset
                horizontalScrollPosition.scrollTo(x: targetOffset)
            }
        }
    }

    private func reconcileContinuousCurrentPage() {
        guard activeMode == .vertical || activeMode.isHorizontalContinuous,
              !isScrubbingSlider,
              !scrollTracker.isViewportResizing,
              scrollTracker.resizeAnchor == nil,
              let snapshot = scrollTracker.geometry,
              !scrollTracker.frames.isEmpty else {
            return
        }
        let isVertical = activeMode == .vertical
        let viewportLength = max(1, isVertical ? snapshot.containerSize.height : snapshot.containerSize.width)
        let isAtStart = isContinuousFramesAtStart(snapshot: snapshot, isVertical: isVertical)
        let isAtEnd = isContinuousFramesAtEnd(snapshot: snapshot, isVertical: isVertical)

        guard let resolved = ReaderVisiblePageResolver.dominantPage(
            frames: scrollTracker.frames,
            viewportLength: viewportLength,
            isVertical: isVertical,
            isAtStart: isAtStart,
            isAtEnd: isAtEnd,
            totalPages: totalPages
        ) else {
            return
        }

        if let pending = pendingVerticalJump {
            guard resolved == pending else { return }
            verticalJumpTask?.cancel()
            pendingVerticalJump = nil
        }

        if resolved != currentPage {
            lastGeometryResolvedPage = resolved
            currentPage = resolved
        } else {
            lastGeometryResolvedPage = resolved
        }
    }

    private func removeBookmark(_ index: Int) async {
        guard let session, bookmarks.contains(index) else { return }
        do {
            let response = try await client.removeReaderBookmark(sessionId: session.sessionId, pageIndex: index)
            bookmarks = Set(response.bookmarks)
            bookmarkNotes[index] = nil
        } catch { client.showLocalToast(client.t("bookmarkFailed")) }
    }

    private func prefetchThumbnails(around index: Int) async {
        guard !Task.isCancelled, let sessionID = session?.sessionId,
              !thumbnailSource(for: index).isAvailable else { return }
        let bucket = max(0, index / 40 * 40)
        guard !loadedThumbnailRanges.contains(bucket), !loadingThumbnailRanges.contains(bucket) else { return }
        loadingThumbnailRanges.insert(bucket)
        defer {
            if session?.sessionId == sessionID { loadingThumbnailRanges.remove(bucket) }
        }
        do {
            let response = try await client.getReaderThumbnails(sessionId: sessionID, startIndex: bucket, count: 40)
            guard session?.sessionId == sessionID else { return }
            for entry in response.thumbnails { thumbnails[entry.pageIndex] = entry }
            loadedThumbnailRanges.insert(bucket)
        } catch {
            // A later appearance can retry metadata.
        }
    }

    private func syncLanThumbnails(around page: Int) {
        guard let session, session.source == "lan" else { return }
        lanThumbnailFocus = page
        guard lanThumbnailTask == nil else { return }
        let sessionID = session.sessionId
        lanThumbnailTask = Task(priority: .utility) {
            await fillLanThumbnails(sessionID: sessionID)
            if self.session?.sessionId == sessionID { lanThumbnailTask = nil }
        }
    }

    /// Every round picks the pages closest to the focus again, so a page turn or
    /// jump redirects the queue without cancelling anything.
    private func fillLanThumbnails(sessionID: String) async {
        guard let imageLoader else { return }
        var failed: Set<Int> = []
        var emptyRounds = 0
        // Older or unreachable devices answer nothing; the site is used instead.
        while emptyRounds < 2 {
            guard !Task.isCancelled, session?.sessionId == sessionID else { return }
            let batch = ReaderBookmarkNavigation.nextLanThumbnails(around: lanThumbnailFocus, totalPages: totalPages) {
                lanThumbnails[$0] != nil || failed.contains($0)
            }
            guard !batch.isEmpty else { break }
            let response = try? await client.getReaderLanThumbnails(sessionId: sessionID, pageIndices: batch)
            var loaded: [Int: String] = [:]
            for entry in response?.thumbnails ?? [] {
                guard !Task.isCancelled, session?.sessionId == sessionID else { return }
                guard let data = Data(base64Encoded: entry.imageBase64) else { continue }
                let key = "mem://reader/\(sessionID)/\(entry.pageIndex)/thumb"
                await imageLoader.storeMemoryThumbnail(data, forKey: key)
                // Decoded now, so the page can show it in its first frame.
                let isNear = abs(entry.pageIndex - currentPage) <= 3
                guard await imageLoader.loadImage(
                    url: nil, localPath: key,
                    maxPixelSize: isNear ? ReaderThumbnailSource.detailPixelSize : ReaderThumbnailSource.maxPixelSize
                ) != nil else { continue }
                loaded[entry.pageIndex] = key
            }
            guard !Task.isCancelled, session?.sessionId == sessionID else { return }
            lanThumbnails.merge(loaded) { _, new in new }
            failed.formUnion(batch.filter { loaded[$0] == nil })
            emptyRounds = loaded.isEmpty ? emptyRounds + 1 : 0
            if !loaded.isEmpty { lanThumbnailsUnavailable = false }
        }
        lanThumbnailsUnavailable = lanThumbnails.isEmpty
    }

    private func warmThumbnails(around pages: [Int], sessionID: String) async {
        guard let imageLoader else { return }
        var warmed: Set<Int> = []
        // Warm each jump target before filling its neighbors.
        for offset in [0, -1, 1, -2, 2, -3, 3] {
            for page in pages {
                let index = page + offset
                guard !Task.isCancelled, session?.sessionId == sessionID else { return }
                guard index >= 0, index < totalPages, warmed.insert(index).inserted else { continue }
                if !thumbnailSource(for: index).isAvailable {
                    await prefetchThumbnails(around: index)
                }
                guard !Task.isCancelled, session?.sessionId == sessionID else { return }
                let source = thumbnailSource(for: index)
                _ = await imageLoader.loadImage(url: source.url, localPath: source.localPath,
                    maxPixelSize: thumbnailPixelSize(for: source), spriteCropRect: source.spriteCropRect)
            }
        }
    }

    // MARK: - Session & Page Lifecycle

    private func startOpenSession() {
        sessionLifetime.openTask?.cancel()
        sessionLifetime.openTask = Task { await openSession() }
    }

    private func openSession() async {
        let lifetime = sessionLifetime
        guard session == nil else { return }
        isLoadingSession = true
        sessionError = nil
        defer { isLoadingSession = false }

        do {
            let opened = try await client.openReaderSession(request: request)
            guard !Task.isCancelled, lifetime.viewAlive else {
                _ = try? await client.closeReaderSession(sessionId: opened.sessionId)
                return
            }
            session = opened
            scrollTracker.reset()
            totalPages = max(1, opened.totalPages)
            bookmarks = Set(opened.bookmarks)

            let settings = opened.readSettings
            suppressReadSettingPersistence = true
            hasLoadedSessionSettings = false
            sessionReadDirection = settings.readDirection
            sessionAutoModeInterval = settings.autoModeInterval
            let resolvedBaseMode = ReaderMode.from(readDirection: settings.readDirection)
            baseMode = resolvedBaseMode
            keepScreenAwake = settings.keepScreenAwake
            displayFirstPageAlone = settings.displayFirstPageAlone
            showStatusInfo = settings.showStatusInfo
            autoTurnInterval = min(15, max(1, settings.autoModeInterval))
            volumeKeyPaging = settings.enablePageTurnByVolumeKeys
            doubleTapZoomEnabled = settings.enableDoubleTapToScaleUp
            doubleTapZoomScale = settings.doubleTapZoomScale
            readerBackgroundName = settings.readerBackground
            followSwipe = settings.followSwipe
            pageTurnAnimation = settings.enablePageTurnAnime
            reloadImageBindings = settings.reloadImageBindings
            enableTappingToTurnPage = settings.enableTappingToTurnPage
            reverseTurnPageDirection = settings.reverseTurnPageDirection
            enableKeyboardNavigation = settings.enableKeyboardNavigation
            enableReaderEngine2 = settings.enableReaderEngine2
            enablePerformanceGovernor = settings.enablePerformanceGovernor
            enableProgressiveImagePipeline = settings.enableProgressiveImagePipeline
            if enablePerformanceGovernor {
                performanceGovernor.start()
            } else {
                performanceGovernor.stop()
            }
            hasLoadedSessionSettings = true
            let resolvedMode = resolvedBaseMode.effectiveMode(for: volumeKeyContext.duo ?? duo, smartAutoSpread: smartAutoSpread)
            let targetIndex = normalizedPageIndex(
                max(0, min(totalPages - 1, request.initialIndex ?? opened.lastReadIndex)),
                mode: resolvedMode
            )
            if resolvedMode == .vertical || resolvedMode.isHorizontalContinuous {
                armContinuousJump(to: targetIndex)
                lastGeometryResolvedPage = targetIndex
            }
            currentPage = targetIndex
            lastSyncedSliderValue = Double(targetIndex)
            sliderValue = Double(targetIndex)
            jumpSerial += 1
            // onChange for these assignments runs after this function suspends.
            await Task.yield()
            guard !Task.isCancelled, lifetime.viewAlive else {
                await abandonOpenedSession(opened.sessionId, lifetime: lifetime)
                return
            }
            suppressReadSettingPersistence = false

            applyKeepAwake(keepScreenAwake)
            configureVolumePaging(volumeKeyPaging)

            syncLanThumbnails(around: currentPage)
            await loadVisibleAndPrefetch(for: currentPage)
            guard !Task.isCancelled, lifetime.viewAlive, session?.sessionId == opened.sessionId else {
                if !lifetime.viewAlive || Task.isCancelled {
                    await abandonOpenedSession(opened.sessionId, lifetime: lifetime)
                }
                return
            }
            if opened.continuousTranslation == true, !isTranslationOn {
                startTranslation(askToDownload: false)
            }
            let selectedPage = currentPage
            let savedPages = sortedBookmarkPages.filter { $0 != selectedPage }
            if enableProgressiveImagePipeline {
                thumbnailWarmingTask = Task(priority: .utility) {
                    await warmThumbnails(around: [selectedPage], sessionID: opened.sessionId)
                    await warmThumbnails(around: savedPages, sessionID: opened.sessionId)
                }
            }
        } catch {
            guard !Task.isCancelled, lifetime.viewAlive else { return }
            if case NativeBridgeError.remoteError(let code, _) = error,
               code == "LAN_GALLERY_UNAVAILABLE" {
                sessionError = client.t("lanReaderUnavailable")
            } else {
                sessionError = error.localizedDescription
            }
        }
    }

    private func abandonOpenedSession(_ sessionId: String, lifetime: ReaderSessionLifetime) async {
        if session?.sessionId == sessionId {
            session = nil
        }
        _ = try? await client.closeReaderSession(sessionId: sessionId)
        _ = lifetime
    }

    private func persistReadSetting(_ key: String, value: JSONValue) {
        guard hasLoadedSessionSettings, !suppressReadSettingPersistence else { return }
        if key == "readDirection" {
            let candidate = value.stringValue ?? ""
            guard ReaderReadSettingWriteback.shouldPersistReadDirection(stored: sessionReadDirection, candidate: candidate) else {
                return
            }
            sessionReadDirection = candidate
        }
        if key == "autoModeInterval", let candidate = value.doubleValue {
            guard ReaderReadSettingWriteback.shouldPersistAutoModeInterval(stored: sessionAutoModeInterval, candidate: candidate) else {
                return
            }
            sessionAutoModeInterval = candidate
        }
        Task {
            _ = try? await client.updateDetailedSettingsSection("read", values: [key: value])
        }
    }

    private func onPageChanged(to page: Int) {
        pageWarmingTask?.cancel()
        syncContinuousTranslation(after: 0.3)
        if aiVoiceConfig["interruptOnPageTurn"]?.boolValue ?? true {
            autoSpeakTask?.cancel()
            autoSpeakTask = nil
            // An in-flight request must die even while nothing is audible.
            let hadSpeech = isSpeakingVoice || speechGate.hasPendingRequest
            cancelSpeechRequest()
            speechPlayer.stop()
            if hadSpeech {
                isSpeakingVoice = false
                requestSpeechInterrupt()
            }
        }
        guard let sessionId = session?.sessionId else { return }
        syncLanThumbnails(around: page)
        Task {
            await loadVisibleAndPrefetch(for: page)
        }
        saveProgressTask?.cancel()
        saveProgressTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, session?.sessionId == sessionId, page == currentPage else { return }
            _ = try? await client.saveReaderProgress(sessionId: sessionId, pageIndex: page)
        }
        if aiVoiceConfig["autoSpeakOnPageTurn"]?.boolValue == true {
            let debounceMs = max(0, aiVoiceConfig["pageTurnDebounceMs"]?.intValue ?? 300)
            autoSpeakTask?.cancel()
            autoSpeakTask = Task {
                if debounceMs > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(debounceMs) * 1_000_000)
                }
                guard !Task.isCancelled, currentPage == page else { return }
                speakCurrentPage(forceRegenerate: false)
            }
        }
    }

    private func loadVisibleAndPrefetch(for page: Int) async {
        guard let sessionId = session?.sessionId else { return }
        var spread: [Int] = [page]
        if activeMode.isDoublePage {
            let spreads = ReaderSpreadLayout.computeSpreads(
                totalPages: totalPages,
                displayFirstPageAlone: displayFirstPageAlone,
                isRTL: activeMode.isRTL
            )
            let spreadIdx = ReaderSpreadLayout.spreadIndex(forPage: page, in: spreads)
            if spreads.indices.contains(spreadIdx) {
                spread = spreads[spreadIdx]
            }
        }
        // Immutable, because the concurrent loads below read it.
        let visible = spread

        let effectiveRadius = enableReaderEngine2
            ? (enablePerformanceGovernor ? performanceGovernor.prefetchRadius : 3)
            : 1
        let effectiveMaxConcurrent = enablePerformanceGovernor
            ? performanceGovernor.maxConcurrentPrefetches
            : 2
        let effectiveWarmCount = enableReaderEngine2
            ? (enablePerformanceGovernor ? performanceGovernor.warmPageCount : 3)
            : 0

        let upcoming = Array(
            ReaderBookmarkNavigation.forwardPrefetchPages(
                after: visible.max() ?? page, totalPages: totalPages
            ).prefix(max(0, effectiveRadius))
        )
        // A LAN device sends pages for free, so both reading directions are kept
        // ready. Super-resolution is not free: it stays with the pages ahead.
        let prefetchTargets = (session?.source == "lan" && !preferSuperResolution && effectiveRadius > 0)
            ? ReaderBookmarkNavigation.outwardPages(around: page, totalPages: totalPages, radius: effectiveRadius)
                .filter { !visible.contains($0) }
            : upcoming
        async let prefetch: Void = prefetchOnlinePages(
            prefetchTargets,
            for: page,
            sessionID: sessionId,
            maxRadius: effectiveRadius,
            maxConcurrent: effectiveMaxConcurrent
        )

        if visible.count == 2 {
            let (left, right) = (visible[0], visible[1])
            async let first = loadPage(left)
            async let second = loadPage(right)
            _ = await (first, second)
        } else {
            await loadPage(page)
        }

        await prefetch
        guard !Task.isCancelled, session?.sessionId == sessionId, currentPage == page else { return }
        pageWarmingTask?.cancel()
        if effectiveWarmCount > 0 {
            let useSuperResolution = preferSuperResolution
            #if os(iOS)
            let warmTargets = useSuperResolution
                ? Array(upcoming.prefix(1))
                : Array(upcoming.prefix(effectiveWarmCount))
            #else
            let warmTargets = Array(upcoming.prefix(effectiveWarmCount))
            #endif
            pageWarmingTask = Task(priority: .utility) {
                // Warm in reading order and keep only one speculative decode in flight.
                for idx in warmTargets {
                    guard !Task.isCancelled, session?.sessionId == sessionId else { return }
                    let dto: ReaderPageImageDTO
                    if case .loaded(let loaded) = pageStates[idx] {
                        dto = loaded
                    } else {
                        if inFlightPages[idx] != nil || pagesAwaitingTranslation[idx] != nil { continue }
                        guard let fetched = try? await client.getReaderPageImage(
                            sessionId: sessionId, pageIndex: idx, preferSuperResolution: useSuperResolution
                        ) else { continue }
                        guard !Task.isCancelled, session?.sessionId == sessionId else { return }
                        dto = fetched
                        if let b64 = fetched.imageBase64, !b64.isEmpty,
                           let data = Data(base64Encoded: b64) {
                            await imageLoader?.storeMemoryImageBytes(data, forKey: fetched.filePath)
                        }
                        if case .loaded = pageStates[idx] {
                            // Keep the existing loaded state if the foreground loader finished first.
                        } else {
                            pageStates[idx] = .loaded(fetched)
                        }
                    }
                    guard !Task.isCancelled, session?.sessionId == sessionId else { return }
                    _ = await imageLoader?.loadImage(
                        url: nil, localPath: dto.filePath, maxPixelSize: ZoomableReaderPageView.decodePixelLimit(for: dto)
                    )
                }
            }
        }
        ensureVisibleAndAdjacentLoaded(for: page)
    }

    private func ensureVisibleAndAdjacentLoaded(for page: Int) {
        guard session?.sessionId != nil, totalPages > 0 else { return }
        var targets = Set<Int>()
        targets.insert(max(0, min(totalPages - 1, page)))
        if page > 0 { targets.insert(page - 1) }
        if page + 1 < totalPages { targets.insert(page + 1) }
        for visibleIdx in scrollTracker.frames.keys where visibleIdx >= 0 && visibleIdx < totalPages {
            targets.insert(visibleIdx)
        }
        for idx in targets.sorted() {
            if inFlightPages[idx] != nil { continue }
            if case .idle = pageStates[idx] {
                Task { await loadPage(idx) }
            } else if pageStates[idx] == nil {
                Task { await loadPage(idx) }
            }
        }
    }

    private func shouldLoadOnAppear(_ index: Int) -> Bool {
        if let jumpTarget = pendingVerticalJump {
            return abs(index - jumpTarget) <= 3
        }
        return abs(index - currentPage) <= 4
    }

    private func cancelOffscreenPageLoad(_ index: Int) {
        guard let sessionId = session?.sessionId,
              abs(index - currentPage) > 2 else { return }
        if case .loaded = pageStates[index] {
            return
        }
        guard let task = inFlightPages[index] else { return }
        let cancelledSeq = pageLoadSeq[index]
        task.cancel()
        inFlightPages[index] = nil
        pageLoadGeneration[index] = nil
        pageLoadSeq[index] = nil
        if case .loading = pageStates[index] {
            pageStates[index] = .idle
        }
        Task {
            await client.cancelReaderPageLoad(
                sessionId: sessionId,
                pageIndex: index,
                requestGeneration: cancelledSeq
            )
        }
    }

    private func prefetchOnlinePages(
        _ indices: [Int],
        for page: Int,
        sessionID: String,
        maxRadius: Int? = nil,
        maxConcurrent: Int? = nil
    ) async {
        guard !Task.isCancelled, session?.sessionId == sessionID,
              let source = session?.source, (source == "online" || source == "lan"),
              page == currentPage, !indices.isEmpty || maxRadius == 0 else { return }
        _ = try? await client.prefetchReaderPages(
            sessionId: sessionID,
            pageIndices: indices,
            preferSuperResolution: preferSuperResolution,
            currentPage: page,
            maxRadius: maxRadius,
            maxConcurrent: maxConcurrent
        )
    }

    @discardableResult
    private func loadPage(
        _ index: Int,
        forceRefresh: Bool = false,
        requestTranslation: Bool? = nil,
        requestSuperResolution: Bool? = nil,
        retranslate: Bool = false,
        discardSuperResolution: Bool = false,
        quietTranslation: Bool = false
    ) async -> Bool {
        guard let sessionId = session?.sessionId, index >= 0, index < totalPages else { return false }
        // `preferTranslation` only drives the AI progress label while a batch is in
        // flight. A page load outside the batch must not silently start translating
        // every page that appears (it would queue behind the batch on Dart's
        // serialized translation tail and translate non-target pages).
        let dropped = pagesAwaitingTranslation[index]
        let useTranslation = requestTranslation
            ?? dropped.map { !ReaderPageTranslationMerge.canReuseOnOtherImage($0) } ?? false
        let useSuperRes = requestSuperResolution ?? preferSuperResolution
        while let existing = inFlightPages[index] {
            guard forceRefresh || useTranslation || useSuperRes || discardSuperResolution else { return false }
            _ = try? await existing.value
            await Task.yield()
            guard !Task.isCancelled, session?.sessionId == sessionId else { return false }
        }
        let previous = pageStates[index]
        if case .loaded(let existing) = previous,
           ReaderPageLoadPolicy.shouldReuseLoaded(
               fileExists: existing.filePath.hasPrefix("mem://") || FileManager.default.fileExists(atPath: existing.filePath),
               isTranslated: existing.isTranslated,
               isSuperResolved: existing.isSuperResolved,
               forceRefresh: forceRefresh,
               useTranslation: useTranslation,
               useSuperRes: useSuperRes,
               retranslate: retranslate,
               discardSuperResolution: discardSuperResolution
           ) {
            return true
        }
        if previous?.loadedFilePath == nil { pageStates[index] = .loading }
        let revision = translationRevision
        let seq = nextPageLoadSeq
        nextPageLoadSeq += 1
        let task = Task {
            try await client.getReaderPageImage(
                sessionId: sessionId,
                pageIndex: index,
                preferSuperResolution: useSuperRes,
                preferTranslation: useTranslation,
                forceRefresh: forceRefresh,
                forceRetranslate: retranslate,
                requestGeneration: seq
            )
        }
        let generation = UUID()
        pageLoadGeneration[index] = generation
        pageLoadSeq[index] = seq
        inFlightPages[index] = task
        defer {
            if pageLoadGeneration[index] == generation {
                pageLoadGeneration[index] = nil
                pageLoadSeq[index] = nil
                inFlightPages[index] = nil
            }
        }
        do {
            var dto = try await task.value
            guard !Task.isCancelled, session?.sessionId == sessionId, pageLoadGeneration[index] == generation else { return false }
            if revision != translationRevision, useTranslation {
                // A settings change bumped the revision. Keep the page on screen and
                // fetch again instead of replacing a translation with the original.
                let retryRevision = translationRevision
                Task {
                    guard !Task.isCancelled, session?.sessionId == sessionId, retryRevision == translationRevision else { return }
                    _ = await loadPage(
                        index,
                        requestTranslation: true,
                        requestSuperResolution: useSuperRes,
                        retranslate: true,
                        discardSuperResolution: discardSuperResolution
                    )
                }
                return false
            }
            if useTranslation, !discardSuperResolution,
               case .loaded(let existing) = previous, existing.isTranslated, !dto.isTranslated {
                dto = ReaderPageTranslationMerge.merged(dto, preserving: existing)
            }
            if !useTranslation {
                var reusable = dropped
                if discardSuperResolution, case .loaded(let existing) = previous { reusable = existing }
                if let reusable, ReaderPageTranslationMerge.canReuseOnOtherImage(reusable) {
                    dto = ReaderPageTranslationMerge.merged(dto, preserving: reusable)
                }
            }
            if !useTranslation, !discardSuperResolution, case .loaded(let existing) = previous,
               existing.isTranslated, dto.filePath == existing.filePath {
                return true
            }
            if let b64 = dto.imageBase64, !b64.isEmpty, let data = Data(base64Encoded: b64) {
                await imageLoader?.storeMemoryImageBytes(data, forKey: dto.filePath)
            }
            if let tb64 = dto.translatedImageBase64, !tb64.isEmpty,
               let tPath = dto.translatedImagePath,
               let tData = Data(base64Encoded: tb64) {
                await imageLoader?.storeMemoryImageBytes(tData, forKey: tPath)
            }
            let hasImageSource: Bool
            if dto.filePath.hasPrefix("mem://") {
                hasImageSource = await imageLoader?.hasMemoryImage(forKey: dto.filePath) ?? false
            } else {
                hasImageSource = FileManager.default.fileExists(atPath: dto.filePath)
            }
            guard !dto.filePath.isEmpty, hasImageSource else {
                pageStates[index] = .failed(client.t("statusFailed"))
                return false
            }
            pageStates[index] = .loaded(dto)
            pagesAwaitingTranslation[index] = nil
            if let ratio = dto.resolvedAspectRatio, ratio.isFinite, ratio > 0 {
                knownPageAspectRatios[index] = ratio
            }
            if let code = dto.translationError, !quietTranslation {
                client.showLocalToast(client.t(JHL10n.translationStatusKey(code)))
            }
            if let srErr = dto.superResolutionError {
                client.showLocalToast(
                    srErr == "SR_NOT_CONFIGURED"
                        ? client.t("superResModelRequired")
                        : client.t("superResFailed")
                )
            }
            return !useTranslation || (dto.isTranslated && dto.translationError == nil)
        } catch {
            if Task.isCancelled || error is CancellationError || pageLoadGeneration[index] != generation {
                if case .loading = pageStates[index] {
                    pageStates[index] = .idle
                }
                return false
            }
            guard session?.sessionId == sessionId else { return false }
            let message: String
            if case NativeBridgeError.remoteError(let code, _) = error,
               code == "LAN_PAGE_UNAVAILABLE" {
                message = client.t("lanReaderUnavailable")
            } else {
                message = useTranslation ? client.t("translationFailed") : error.localizedDescription
            }
            if previous?.loadedFilePath == nil { pageStates[index] = .failed(message) }
            else if !quietTranslation { client.showLocalToast(message) }
            return false
        }
    }

    // MARK: - Continuous translation

    private func toggleTranslation() {
        if isTranslationOn {
            isTranslationOn = false
            translationSyncTask?.cancel()
            translationSetupTask?.cancel()
            if translationDownloadProgress != nil {
                translationDownloadProgress = nil
                Task { _ = try? await client.prepareTranslation(action: "cancel") }
            }
            cancelBatchTranslation()
            showTranslationOverlay = false
            rememberTranslation(false)
        } else {
            translationSetupRecovered = false
            startTranslation(askToDownload: true)
        }
    }

    private func rememberTranslation(_ enabled: Bool) {
        guard let sessionId = session?.sessionId else { return }
        Task { try? await client.setContinuousTranslation(sessionId: sessionId, enabled: enabled) }
    }

    private func startTranslation(askToDownload: Bool) {
        translationSetupTask?.cancel()
        translationSetupTask = Task {
            do {
                let setup = try await client.prepareTranslation()
                guard !Task.isCancelled, session != nil else { return }
                switch setup.status {
                case "ready":
                    beginTranslation()
                case "downloading":
                    turnTranslationOn()
                    await waitForTranslationModels()
                case "needsDownload":
                    if askToDownload { missingTranslationModels = setup.models }
                default:
                    if askToDownload { client.showLocalToast(client.t("liteUnavailableTitle")) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                client.showLocalToast(error.localizedDescription)
            }
        }
    }

    private func turnTranslationOn() {
        isTranslationOn = true
        showTranslationOverlay = true
        rememberTranslation(true)
    }

    private func beginTranslation() {
        turnTranslationOn()
        translationAttempts = ReaderTranslationAttempts()
        syncContinuousTranslation(after: 0)
    }

    private func downloadTranslationModels() {
        turnTranslationOn()
        translationDownloadProgress = 0
        translationSetupTask?.cancel()
        translationSetupTask = Task {
            _ = try? await client.prepareTranslation(action: "download")
            await waitForTranslationModels()
        }
    }

    private func waitForTranslationModels() async {
        while !Task.isCancelled, isTranslationOn {
            guard let setup = try? await client.prepareTranslation() else { break }
            guard !Task.isCancelled, isTranslationOn else { return }
            if setup.status == "ready" {
                translationDownloadProgress = nil
                beginTranslation()
                return
            }
            guard setup.status == "downloading" else { break }
            translationDownloadProgress = setup.progress
            try? await Task.sleep(for: .seconds(1))
        }
        guard !Task.isCancelled, isTranslationOn else { return }
        translationDownloadProgress = nil
        isTranslationOn = false
        client.showLocalToast(client.t("translationDownloadFailed"))
    }

    /// The visible page first, then the next ones up to the chosen count.
    private var continuousTranslationTargets: [Int] {
        var finished = translationAttempts.settledPages
        for (index, state) in pageStates where !staleTranslations.contains(index) {
            if case .loaded(let dto) = state, dto.isTranslated { finished.insert(index) }
        }
        return ReaderVisiblePageResolver.translationTargets(
            visiblePages: activeMode.isDoublePage ? currentVisibleActionPages : [currentPage],
            totalPages: totalPages,
            batchCount: max(1, translateBatchCount),
            alreadyTranslated: finished
        )
    }

    private func syncContinuousTranslation(after delay: Double) {
        guard isTranslationOn, translationDownloadProgress == nil else { return }
        translationSyncTask?.cancel()
        translationSyncTask = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            runContinuousTranslation()
        }
    }

    private func runContinuousTranslation() {
        guard isTranslationOn, let sessionId = session?.sessionId else { return }
        reconcileContinuousCurrentPage()
        let targets = continuousTranslationTargets
        guard !targets.isEmpty else { return }
        let hadRunningTask = batchTranslateTask != nil
        if hadRunningTask {
            let urgent = targets.filter(isVisibleForTranslation)
            // Still working on something useful: the loop picks up the rest.
            if !translatingPages.isDisjoint(with: urgent.isEmpty ? targets : urgent) { return }
            batchTranslateTask?.cancel()
        }

        let batchID = UUID()
        translationBatchID = batchID
        translatingPages = []
        translateBatchProgress = nil
        batchTranslateTask = Task {
            defer {
                if translationBatchID == batchID {
                    translateBatchProgress = nil
                    batchTranslateTask = nil
                    translatingPages = []
                    preferTranslation = false
                }
            }
            if hadRunningTask {
                try? await client.cancelTranslation()
            }
            while !Task.isCancelled, isTranslating(sessionId: sessionId, batchID: batchID),
                  let page = continuousTranslationTargets.first {
                translatingPages = [page]
                if pageStates[page]?.loadedFilePath == nil {
                    // Show the original first. On its own task, so turning the
                    // page does not leave this one half loaded.
                    _ = await Task { await loadPage(page) }.value
                    guard !Task.isCancelled, isTranslating(sessionId: sessionId, batchID: batchID) else { return }
                }
                preferTranslation = true
                translateBatchProgress = isVisibleForTranslation(page) ? (completed: 0, total: 1) : nil
                var translated = await loadPage(
                    page,
                    requestTranslation: true,
                    requestSuperResolution: preferSuperResolution,
                    retranslate: staleTranslations.contains(page),
                    quietTranslation: true
                )
                guard !Task.isCancelled, isTranslating(sessionId: sessionId, batchID: batchID) else { return }
                var error: String?
                if case .loaded(let dto) = pageStates[page] {
                    error = dto.translationError
                    // Translated, only the background repair fell back.
                    if dto.isTranslated, error == "INPAINT_FALLBACK" { translated = true }
                }
                if translated { staleTranslations.remove(page) }
                switch translationAttempts.record(page: page, translated: translated, error: error) {
                case .proceed:
                    if translationAttempts.settledPages.contains(page) {
                        staleTranslations.remove(page)
                        if let error, error != "NO_TEXT", error != "CANCELED", isVisibleForTranslation(page) {
                            client.showLocalToast(client.t(JHL10n.translationStatusKey(error)))
                        }
                    }
                    if !translated, error == nil { try? await Task.sleep(for: .seconds(1)) }
                case .setupRequired:
                    recoverTranslationSetup(error: error)
                    return
                case .repeatedFailure:
                    isTranslationOn = false
                    client.showLocalToast(client.t("translationPausedFailures"))
                    return
                }
            }
        }
    }

    private func isTranslating(sessionId: String, batchID: UUID) -> Bool {
        isTranslationOn && session?.sessionId == sessionId && translationBatchID == batchID
    }

    private func isVisibleForTranslation(_ page: Int) -> Bool {
        activeMode.isDoublePage ? currentVisibleActionPages.contains(page) : page == currentPage
    }

    /// An engine went away, e.g. the computer disconnected: switch to another
    /// one that works, once, or pause and say why.
    private func recoverTranslationSetup(error: String?) {
        let message = client.t(JHL10n.translationStatusKey(error ?? ""))
        guard !translationSetupRecovered else {
            isTranslationOn = false
            client.showLocalToast(message, isShort: false)
            return
        }
        translationSetupRecovered = true
        translationSetupTask?.cancel()
        translationSetupTask = Task {
            let setup = try? await client.prepareTranslation()
            guard !Task.isCancelled, isTranslationOn else { return }
            if setup?.status == "ready" {
                beginTranslation()
            } else {
                isTranslationOn = false
                client.showLocalToast(message, isShort: false)
            }
        }
    }

    private func translationDownloadPill(_ progress: Double) -> some View {
        VStack {
            Text("\(client.t("translationPreparing")) \(Int(progress * 100))%")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .jhGlassCapsule()
                .padding(.top, 12)
            Spacer()
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private var currentVisiblePagesAllTranslated: Bool {
        let seedPages: [Int] = activeMode.isDoublePage ? currentVisibleActionPages : [currentPage]
        guard !seedPages.isEmpty else { return false }
        return seedPages.allSatisfy { page in
            if case .loaded(let dto) = pageStates[page] {
                return dto.isTranslated
            }
            return false
        }
    }

    private func cancelBatchTranslation() {
        batchTranslateTask?.cancel()
        batchTranslateTask = nil
        translationBatchID = UUID()
        translatingPages.removeAll()
        translateBatchProgress = nil
        preferTranslation = false
        Task { try? await client.cancelTranslation() }
    }

    private func startBatchTranslation(targets: [Int], retranslate: Bool = false) {
        guard let sessionId = session?.sessionId, !targets.isEmpty else { return }

        // If a batch is already running in this gallery, cancel it and start the new one.
        let hadRunningTask = batchTranslateTask != nil || !translatingPages.isEmpty
        if hadRunningTask {
            batchTranslateTask?.cancel()
            batchTranslateTask = nil
            translatingPages.removeAll()
            translateBatchProgress = nil
        }

        let batchID = UUID()
        translationBatchID = batchID
        preferTranslation = true
        batchTranslateTask = Task {
            if hadRunningTask {
                try? await client.cancelTranslation()
                guard !Task.isCancelled, session?.sessionId == sessionId, translationBatchID == batchID else { return }
            }
            defer {
                if translationBatchID == batchID {
                    translateBatchProgress = nil
                    batchTranslateTask = nil
                    translatingPages = []
                    preferTranslation = false
                }
            }
            let total = targets.count
            var allSucceeded = true
            for (offset, pageIdx) in targets.enumerated() {
                guard !Task.isCancelled, session?.sessionId == sessionId, translationBatchID == batchID else { return }
                translatingPages.insert(pageIdx)
                translateBatchProgress = (completed: offset, total: total)
                let succeeded = await loadPage(
                    pageIdx,
                    requestTranslation: true,
                    requestSuperResolution: preferSuperResolution,
                    retranslate: retranslate
                )
                guard !Task.isCancelled, session?.sessionId == sessionId, translationBatchID == batchID else { return }
                allSucceeded = allSucceeded && succeeded
                translatingPages.remove(pageIdx)
            }
            if allSucceeded, translationBatchID == batchID {
                client.showLocalToast(client.t("translationBatchDone"))
            }
        }
    }

    private func toggleSpeakCurrentPage() {
        if isSpeakingVoice {
            isSpeakingVoice = false
            autoSpeakTask?.cancel()
            autoSpeakTask = nil
            cancelSpeechRequest()
            speechPlayer.stop()
            requestSpeechStop()
            return
        }
        speakCurrentPage(forceRegenerate: false)
    }

    private func cancelSpeechRequest() {
        speechGate.invalidate()
        speechTask?.cancel()
        speechTask = nil
    }

    private func requestSpeechStop() {
        speechStopTask = Task { _ = try? await client.stopSpeech() }
    }

    /// Page-turn stop: unlike `stopSpeech`, keeps the next page's prefetch running.
    private func requestSpeechInterrupt() {
        let transport = client.transport
        speechStopTask = Task {
            _ = try? await transport.invoke(method: "ai.speakText", arguments: ["interrupt": true])
        }
    }

    private func speakCurrentPage(forceRegenerate: Bool) {
        let targetPage = currentPage
        let storedSource = aiVoiceConfig["textSource"]?.stringValue ?? "translatedFirst"
        // vlmScript has no implementation and behaves as translatedFirst.
        let textSource = storedSource == "ocrOriginal" ? storedSource : "translatedFirst"
        let existingText = pageSpeechText(for: targetPage, textSource: textSource)
        let sessionId = session?.sessionId
        if existingText.isEmpty && sessionId == nil {
            client.showLocalToast(client.t("noSpeakableText"))
            return
        }
        speechTask?.cancel()
        let ticket = speechGate.begin(sessionId: sessionId, pageIndex: targetPage)
        isSpeakingVoice = true
        speechTask = Task {
            var text = existingText
            if text.isEmpty, let sessionId {
                client.showLocalToast(client.t("recognizingPageText"))
                do {
                    let extracted = try await client.extractReaderPageSpeechText(
                        sessionId: sessionId,
                        pageIndex: targetPage,
                        textSource: textSource
                    )
                    guard isSpeechRequestLive(ticket) else {
                        finishSpeechRequest(ticket)
                        return
                    }
                    text = extracted.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty {
                        finishSpeechRequest(ticket)
                        if extracted.error == "OCR_NOT_CONFIGURED" {
                            client.showLocalToast(client.t("ocrModelRequired"))
                        } else {
                            client.showLocalToast(client.t("noSpeakableText"))
                        }
                        return
                    }
                } catch {
                    if isSpeechRequestLive(ticket) {
                        client.showLocalToast(error.localizedDescription)
                    }
                    finishSpeechRequest(ticket)
                    return
                }
            }
            await runSpeechRequest(ticket: ticket, text: text, forceRegenerate: forceRegenerate)
        }
    }

    private func pageSpeechText(for pageIndex: Int, textSource: String = "translatedFirst") -> String {
        guard case .loaded(let dto) = pageStates[pageIndex] else { return "" }
        if textSource == "ocrOriginal" {
            return (dto.ocrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let rawBlocks = dto.translatedBlocks ?? []
        let verticalCount = rawBlocks.filter { $0.height > $0.width * 1.25 }.count
        let rtl = activeMode.isRTL || (verticalCount * 2 > rawBlocks.count && !rawBlocks.isEmpty)
        let ordered = sortBlocksInMangaReadingOrder(rawBlocks, rightToLeft: rtl)
        let translated = ordered
            .map(\.text)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !translated.isEmpty { return translated }
        return (dto.ocrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Recursive XY-Cut manga reading order sorting for TTS speech playback.
    private func sortBlocksInMangaReadingOrder(
        _ blocks: [TranslatedTextBlockDTO],
        rightToLeft: Bool
    ) -> [TranslatedTextBlockDTO] {
        guard blocks.count > 1 else { return blocks }
        let positioned = blocks.filter { $0.width > 0 && $0.height > 0 }
        let unpositioned = blocks.filter { $0.width <= 0 || $0.height <= 0 }
        guard positioned.count > 1 else { return positioned + unpositioned }
        return xyCutSortBlocks(positioned, rightToLeft: rightToLeft) + unpositioned
    }

    private func xyCutSortBlocks(
        _ blocks: [TranslatedTextBlockDTO],
        rightToLeft: Bool
    ) -> [TranslatedTextBlockDTO] {
        guard blocks.count > 1 else { return blocks }
        let byTop = blocks.sorted { $0.y < $1.y }
        var maxBottom = byTop[0].y + byTop[0].height
        var bestHGap: Double = 0
        var bestHSplit = -1
        for i in 1..<byTop.count {
            let gap = byTop[i].y - maxBottom
            if gap > bestHGap {
                bestHGap = gap
                bestHSplit = i
            }
            maxBottom = max(maxBottom, byTop[i].y + byTop[i].height)
        }

        let byLeft = blocks.sorted { $0.x < $1.x }
        var maxRight = byLeft[0].x + byLeft[0].width
        var bestVGap: Double = 0
        var bestVSplit = -1
        for i in 1..<byLeft.count {
            let gap = byLeft[i].x - maxRight
            if gap > bestVGap {
                bestVGap = gap
                bestVSplit = i
            }
            maxRight = max(maxRight, byLeft[i].x + byLeft[i].width)
        }

        if bestHSplit > 0 || bestVSplit > 0 {
            if bestHSplit > 0 && bestHGap >= bestVGap {
                return xyCutSortBlocks(Array(byTop[..<bestHSplit]), rightToLeft: rightToLeft)
                    + xyCutSortBlocks(Array(byTop[bestHSplit...]), rightToLeft: rightToLeft)
            }
            let leftSide = xyCutSortBlocks(Array(byLeft[..<bestVSplit]), rightToLeft: rightToLeft)
            let rightSide = xyCutSortBlocks(Array(byLeft[bestVSplit...]), rightToLeft: rightToLeft)
            return rightToLeft ? (rightSide + leftSide) : (leftSide + rightSide)
        }

        let heights = blocks.map(\.height).sorted()
        let medianH = heights[heights.count / 2]
        let bandTol = max(12.0, medianH * 0.5)
        return blocks.sorted { a, b in
            if abs(a.y - b.y) > bandTol {
                return a.y < b.y
            }
            return rightToLeft
                ? (a.x + a.width) > (b.x + b.width)
                : a.x < b.x
        }
    }

    private func isSpeechRequestLive(_ ticket: ReaderSpeechRequestGate.Ticket) -> Bool {
        !Task.isCancelled
            && speechGate.accepts(ticket, sessionId: session?.sessionId, pageIndex: currentPage)
    }

    /// No-op for a superseded request, so it cannot reset a newer one's state.
    private func finishSpeechRequest(_ ticket: ReaderSpeechRequestGate.Ticket) {
        guard speechGate.finish(ticket) else { return }
        isSpeakingVoice = speechPlayer.isPlaying
    }

    private func runSpeechRequest(
        ticket: ReaderSpeechRequestGate.Ticket,
        text: String,
        forceRegenerate: Bool
    ) async {
        // A pending stop must reach the host first, or it would cancel this request.
        await speechStopTask?.value
        guard isSpeechRequestLive(ticket) else {
            finishSpeechRequest(ticket)
            return
        }
        do {
            let response = try await client.speakPageText(
                pageIndex: ticket.pageIndex,
                text: text,
                forceRegenerate: forceRegenerate,
                returnAudioPath: true
            )
            guard isSpeechRequestLive(ticket) else {
                finishSpeechRequest(ticket)
                return
            }
            let speed = response.speed ?? (aiVoiceConfig["speechSpeed"]?.doubleValue ?? 1.0)
            let volume = response.volume ?? (aiVoiceConfig["speechVolume"]?.doubleValue ?? 1.0)
            let onFinished: @MainActor () -> Void = {
                if !speechGate.hasPendingRequest { isSpeakingVoice = false }
            }
            if let b64 = response.audioBase64, !b64.isEmpty, let audioData = Data(base64Encoded: b64) {
                try speechPlayer.play(data: audioData, speed: speed, volume: volume, onFinished: onFinished)
            } else if let audioPath = response.audioPath, !audioPath.isEmpty {
                try speechPlayer.play(path: audioPath, speed: speed, volume: volume, onFinished: onFinished)
            }
            finishSpeechRequest(ticket)
            prefetchSpeech(after: ticket.pageIndex)
        } catch {
            if isSpeechRequestLive(ticket) {
                client.showLocalToast(error.localizedDescription)
            }
            finishSpeechRequest(ticket)
        }
    }

    /// Asks the host to synthesize the next page into its cache, only when the
    /// page's text is already on hand.
    private func prefetchSpeech(after pageIndex: Int) {
        guard aiVoiceConfig["prefetchNextPage"]?.boolValue ?? true else { return }
        let storedSource = aiVoiceConfig["textSource"]?.stringValue ?? "translatedFirst"
        let text = pageSpeechText(for: pageIndex + 1, textSource: storedSource)
        guard !text.isEmpty else { return }
        let transport = client.transport
        Task {
            _ = try? await transport.invoke(
                method: "ai.speakText",
                arguments: ["pageIndex": pageIndex + 1, "text": text, "prefetch": true]
            )
        }
    }

    private func retranslateAfterImageSettingsChange() {
        let visiblePages = activeMode.isDoublePage ? currentVisibleActionPages : [currentPage]
        let startPage = visiblePages.min() ?? currentPage
        if isTranslationOn {
            // Only the pages being read and forward are redone now, the others when they
            // come up again.
            for (index, state) in pageStates where index >= startPage {
                if case .loaded(let dto) = state, dto.isTranslated { staleTranslations.insert(index) }
            }
            translationAttempts = ReaderTranslationAttempts()
            if batchTranslateTask != nil {
                batchTranslateTask?.cancel()
                translatingPages = []
            }
            syncContinuousTranslation(after: 0)
            return
        }
        var targets: [Int] = []
        var seen: Set<Int> = []
        for page in visiblePages where page >= startPage && seen.insert(page).inserted {
            if case .loaded(let dto) = pageStates[page], dto.isTranslated {
                targets.append(page)
            }
        }
        for page in pageStates.keys.sorted() where page >= startPage && seen.insert(page).inserted {
            if case .loaded(let dto) = pageStates[page], dto.isTranslated {
                targets.append(page)
            }
        }
        for page in translatingPages.sorted() where page >= startPage && seen.insert(page).inserted {
            targets.append(page)
        }
        if targets.isEmpty {
            targets = visiblePages.isEmpty ? [currentPage] : visiblePages
        }
        guard !targets.isEmpty else { return }
        translationBatchID = UUID()
        batchTranslateTask?.cancel()
        batchTranslateTask = nil
        translatingPages = []
        translateBatchProgress = nil
        preferTranslation = false
        // These pages already hold an `isTranslated` DTO, so the normal
        // "already loaded" short-circuit would make this a no-op. Force a fresh
        // translation request for the new configuration.
        startBatchTranslation(targets: targets, retranslate: true)
    }

    private func ensureHDRTVNetModelPresent() async {
        guard !client.isLiteEdition else { return }
        if let result = try? await client.enhanceHdrtvnet(imagePath: ""),
           !result.ready,
           let expectedPath = result.expectedPath,
           !expectedPath.isEmpty {
            client.showLocalToast("\(client.t("hdrtvnetModelMissing")) \(expectedPath)")
        }
    }

    private func ensureAdaptive3DLUTModelInstalled() async {
        guard !client.isLiteEdition, !isDownloadingAdaptive3DLUT else { return }
        if let activePath = pageStates[currentPage]?.loadedFilePath,
           let status = try? await client.predictColorLut(imagePath: activePath),
           status.ready {
            return
        }
        isDownloadingAdaptive3DLUT = true
        defer { isDownloadingAdaptive3DLUT = false }
        client.showLocalToast(client.t("downloadingAdaptive3DLUT"))
        do {
            _ = try await client.downloadAIModel(id: "image-adaptive-3dlut", area: "colorEnhancement")
            client.showLocalToast(client.t("adaptive3DLUTReady"))
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func enhanceVisiblePagesInPlace() {
        let targets: [Int] = activeMode.isDoublePage ? currentVisibleActionPages : [currentPage]
        guard !targets.isEmpty else { return }
        Task {
            var anySuccess = false
            for idx in targets {
                superResolvingPages.insert(idx)
                defer { superResolvingPages.remove(idx) }
                let wasTranslated: Bool = {
                    if case .loaded(let dto) = pageStates[idx] { return dto.isTranslated }
                    return translatingPages.contains(idx)
                }()
                let ok = await loadPage(
                    idx,
                    forceRefresh: false,
                    requestTranslation: wasTranslated,
                    requestSuperResolution: true
                )
                if ok, case .loaded(let dto) = pageStates[idx], dto.isSuperResolved {
                    anySuccess = true
                }
            }
            if anySuccess {
                client.showLocalToast(client.t("superResDone"))
            }
        }
    }

    private func restoreOriginalForSuperResolvedPages() {
        pageWarmingTask?.cancel()
        let visible: [Int] = activeMode.isDoublePage ? currentVisibleActionPages : [currentPage]
        var nearby = Set(visible)
        nearby.formUnion(scrollTracker.frames.keys)
        nearby.formUnion([currentPage - 1, currentPage + 1])
        var reload = Set(inFlightPages.keys)
        for (idx, state) in pageStates {
            guard case .loaded(let dto) = state, dto.isSuperResolved else { continue }
            if nearby.contains(idx) {
                reload.insert(idx)
            } else if inFlightPages[idx] == nil {
                // Off screen: drop it so it reloads when shown.
                if dto.isTranslated { pagesAwaitingTranslation[idx] = dto }
                pageStates[idx] = .idle
            }
        }
        let ordered = reload.sorted { abs($0 - currentPage) < abs($1 - currentPage) }
        Task {
            for idx in ordered {
                // A super-resolution load may still be running for this page.
                if let running = inFlightPages[idx] {
                    _ = try? await running.value
                    await Task.yield()
                }
                guard !preferSuperResolution else { return }
                guard case .loaded(let dto) = pageStates[idx], dto.isSuperResolved else { continue }
                _ = await loadPage(
                    idx,
                    requestTranslation: dto.isTranslated && !ReaderPageTranslationMerge.canReuseOnOtherImage(dto),
                    requestSuperResolution: false,
                    discardSuperResolution: true
                )
            }
        }
    }

    private func toggleBookmark() async {
        reconcileContinuousCurrentPage()
        guard let sessionId = session?.sessionId else { return }
        do {
            let response = try await client.toggleReaderBookmark(
                sessionId: sessionId,
                pageIndex: currentPage
            )
            bookmarks = Set(response.bookmarks)
            client.showLocalToast(
                response.bookmarked
                    ? "\(client.t("bookmarkAdded")) (#\(currentPage + 1))"
                    : client.t("bookmarkRemoved")
            )
        } catch {
            client.showLocalToast("\(client.t("bookmarkFailed")): \(error.localizedDescription)")
        }
    }

    private func runLiveTextOCR() async {
        guard let invokeOCR = hostHooks?.invokeLiveTextOCR,
              let path = pageStates[currentPage]?.loadedFilePath else {
            client.showLocalToast(client.t("loading"))
            return
        }
        isRunningOCR = true
        defer { isRunningOCR = false }
        do {
            let text = try await invokeOCR(path)
            ocrResultText = text.isEmpty ? client.t("noResults") : text
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func detectImageFormat(data: Data, fallbackPath: String) -> (ext: String, utType: UTType) {
        let bytes = [UInt8](data.prefix(16))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return ("jpg", .jpeg)
        }
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
           bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A {
            return ("png", .png)
        }
        if bytes.count >= 6,
           bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return ("gif", .gif)
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return ("webp", .webP)
        }
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70,
           let brand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() {
            if brand == "avif" || brand == "avis" {
                return ("avif", UTType(filenameExtension: "avif") ?? .image)
            }
            if brand == "heic" || brand == "heix" || brand == "hevc" || brand == "mif1" {
                return ("heic", .heic)
            }
        }
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let typeID = CGImageSourceGetType(source) as String?,
           let ut = UTType(typeID) {
            let ext = ut.preferredFilenameExtension ?? "jpg"
            return (ext, ut)
        }
        let pathExt = URL(fileURLWithPath: fallbackPath).pathExtension.lowercased()
        if !pathExt.isEmpty, let ut = UTType(filenameExtension: pathExt) {
            return (pathExt, ut)
        }
        return ("jpg", .jpeg)
    }

    private func saveImageToPhotos(filePath: String) {
        Task { @MainActor in
            let loadedData: Data?
            if filePath.hasPrefix("mem://") {
                loadedData = await imageLoader?.memoryImageBytes(forKey: filePath)
            } else {
                loadedData = try? Data(contentsOf: URL(fileURLWithPath: filePath))
            }
            guard let data = loadedData, !data.isEmpty else {
                client.showLocalToast(client.t("saveImageFailed"))
                return
            }
            let sourceURL = URL(fileURLWithPath: filePath)
            let format = detectImageFormat(data: data, fallbackPath: filePath)
            let baseName = sourceURL.deletingPathExtension().lastPathComponent
            let cleanBase = (baseName.isEmpty || filePath.hasPrefix("mem://")) ? "jhentai_image" : baseName
            let existingExt = sourceURL.pathExtension.lowercased()
            let finalExt = existingExt.isEmpty ? format.ext : existingExt
            let suggestedFileName = "\(cleanBase).\(finalExt)"

            #if canImport(UIKit)
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                client.showLocalToast(client.t("saveImageFailed"))
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = suggestedFileName
                options.uniformTypeIdentifier = format.utType.identifier
                request.addResource(with: .photo, data: data, options: options)
            }) { success, error in
                Task { @MainActor in
                    if success {
                        client.showLocalToast(client.t("savedImageToPhotos"))
                    } else {
                        let detail = error?.localizedDescription
                        client.showLocalToast(
                            detail.map { "\(client.t("saveImageFailed")): \($0)" }
                                ?? client.t("saveImageFailed")
                        )
                    }
                }
            }
            #elseif canImport(AppKit)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = suggestedFileName
            panel.allowedContentTypes = [format.utType]
            panel.canCreateDirectories = true
            if let settings = try? await client.getDetailedSettingsSection("download"),
               let path = settings.values["singleImageSavePath"]?.stringValue,
               !path.isEmpty {
                panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
            }
            if panel.runModal() == .OK, let rawDestURL = panel.url {
                let destURL = rawDestURL.pathExtension.isEmpty
                    ? rawDestURL.appendingPathExtension(finalExt)
                    : rawDestURL
                do {
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        try FileManager.default.removeItem(at: destURL)
                    }
                    try data.write(to: destURL, options: .atomic)
                    client.showLocalToast(client.t("savedImageToPhotos"))
                } catch {
                    client.showLocalToast("\(client.t("saveImageFailed")): \(error.localizedDescription)")
                }
            }
            #endif
        }
    }

    // MARK: - Navigation & Timers

    private func handleTapZone(_ zone: ReaderTapZone) {
        switch zone {
        case .toggleHUD:
            isHUDVisible.toggle()
        case .previous:
            handleStep(-1)
        case .next:
            handleStep(1)
        }
    }

    private func handleStep(_ delta: Int, duo layout: DuoLayoutMetrics? = nil) {
        let mode = baseMode.effectiveMode(for: layout ?? volumeKeyContext.duo ?? duo, smartAutoSpread: smartAutoSpread)
        if mode.isDoublePage {
            let spreads = ReaderSpreadLayout.computeSpreads(
                totalPages: totalPages,
                displayFirstPageAlone: displayFirstPageAlone,
                isRTL: mode.isRTL
            )
            let currentSpread = ReaderSpreadLayout.spreadIndex(forPage: currentPage, in: spreads)
            let targetSpread = max(0, min(spreads.count - 1, currentSpread + delta))
            // Staying on the same spread (including the last spread's next) must not
            // rewrite currentPage away from, or onto, a non-lead index.
            guard targetSpread != currentSpread,
                  spreads.indices.contains(targetSpread),
                  let leadPage = spreads[targetSpread].min() else { return }
            applyPageTurn(forward: delta > 0) {
                currentPage = leadPage
            }
            return
        }

        let target = max(0, min(totalPages - 1, currentPage + delta))
        if target != currentPage {
            if mode == .vertical || mode.isHorizontalContinuous {
                armContinuousJump(to: target)
                lastGeometryResolvedPage = target
            }
            applyPageTurn(forward: delta > 0) {
                currentPage = target
                lastSyncedSliderValue = Double(target)
                sliderValue = Double(target)
            }
            if mode == .vertical || mode.isHorizontalContinuous {
                jumpSerial += 1
            }
        }
    }

    private func applyPageTurn(forward: Bool, _ update: () -> Void) {
        preparePageTurn(forward: forward)
        if pageTurnAnimation {
            withAnimation(.easeInOut(duration: 0.22), update)
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, update)
        }
    }

    private func startAutoTurn() {
        stopAutoTurn()
        autoTurnTask = Task {
            while !Task.isCancelled && isAutoTurnActive {
                let ns = UInt64(max(1.0, autoTurnInterval) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
                guard !Task.isCancelled && isAutoTurnActive else { break }
                let mode = baseMode.effectiveMode(
                    for: volumeKeyContext.duo ?? duo,
                    smartAutoSpread: smartAutoSpread
                )
                if ReaderAutoTurnAdvance.hasForwardTarget(
                    pageIndex: currentPage,
                    totalPages: totalPages,
                    mode: mode,
                    displayFirstPageAlone: displayFirstPageAlone
                ) {
                    handleStep(1)
                } else {
                    isAutoTurnActive = false
                }
            }
        }
    }

    private func stopAutoTurn() {
        autoTurnTask?.cancel()
        autoTurnTask = nil
    }

    private func applyKeepAwake(_ enabled: Bool) {
        if let hook = hostHooks?.setKeepAwake {
            hook(enabled)
        } else {
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = enabled
            #endif
        }
    }

    private func configureVolumePaging(_ enabled: Bool) {
        let context = volumeKeyContext
        hostHooks?.setVolumeKeyPagingEnabled?(enabled) { delta in
            // Read the layout captured when the key fires. The view value that
            // created this closure keeps the environment from that moment.
            handleStep(delta, duo: context.duo)
        }
    }

    private func normalizedPageIndex(_ index: Int, mode: ReaderMode? = nil) -> Int {
        let resolved = mode ?? activeMode
        guard resolved.isDoublePage else { return index }
        return ReaderSpreadLayout.normalizedLeadPage(
            pageIndex: index,
            totalPages: totalPages,
            displayFirstPageAlone: displayFirstPageAlone,
            isRTL: resolved.isRTL
        )
    }

    private func normalizeCurrentPageIfNeeded(mode: ReaderMode? = nil) {
        let lead = normalizedPageIndex(currentPage, mode: mode)
        guard lead != currentPage else { return }
        currentPage = lead
        if !isScrubbingSlider {
            sliderValue = Double(lead)
        }
    }

    /// Drop zoom state for pages that are no longer visible. Otherwise returning to a
    /// previously zoomed page restores its scale, and `visiblePageZoomed` disables the
    /// pager so the user cannot swipe away until they double-tap to reset the zoom.
    private func prunePageTransforms() {
        guard !pageTransforms.isEmpty else { return }
        let keep = Set(currentVisibleActionPages)
        let pruned = pageTransforms.filter { keep.contains($0.key) }
        if pruned.count != pageTransforms.count {
            pageTransforms = pruned
        }
    }

    private func publishContinuousVisiblePages() {
        guard activeMode == .vertical || activeMode.isHorizontalContinuous else { return }
        let visible = currentVisibleActionPages
        guard visible != scrollTracker.publishedVisiblePages else { return }
        scrollTracker.publishedVisiblePages = visible
        continuousVisibleRevision &+= 1
    }

    /// iOS paged spreads always force `.environment(\.layoutDirection, .leftToRight)`
    /// (TabView page and the manual-swipe branch alike), so their HStack order is
    /// already the visual left-to-right order. macOS follows the ambient direction.
    private var pagedSpreadForcesLeftToRight: Bool {
        #if os(iOS)
        return activeMode.isDoublePage || activeMode.isSinglePageHorizontal
        #else
        return false
        #endif
    }

    private func visualSpreadPages(_ hstackOrder: [Int]) -> [Int] {
        ReaderSpreadHitTesting.visualPages(
            hstackOrder: hstackOrder,
            forcedLeftToRight: pagedSpreadForcesLeftToRight,
            ambientIsRightToLeft: layoutDirection == .rightToLeft
        )
    }

    private func spreadPagesInDisplayOrder() -> [Int] {
        if activeMode.isDoublePage || activeMode.isSinglePageHorizontal {
            let spreads = activeMode.isDoublePage
                ? ReaderSpreadLayout.computeSpreads(
                    totalPages: totalPages,
                    displayFirstPageAlone: displayFirstPageAlone,
                    isRTL: activeMode.isRTL
                )
                : (0..<max(totalPages, 1)).map { [$0] }
            let spreadIndex = ReaderSpreadLayout.spreadIndex(forPage: currentPage, in: spreads)
            if spreads.indices.contains(spreadIndex) { return spreads[spreadIndex] }
        }
        let visible = currentVisibleActionPages
        return visible.isEmpty ? [currentPage] : visible
    }

    private func pointerTargetPages(location: CGPoint, viewSize: CGSize, overReader: Bool) -> [Int] {
        let hstack = spreadPagesInDisplayOrder()
        let visual = visualSpreadPages(hstack)
        let paged = activeMode.isDoublePage || activeMode.isSinglePageHorizontal
        if paged, overReader,
           let page = ReaderSpreadHitTesting.pageIndex(x: location.x, width: viewSize.width, pagesLeftToRight: visual) {
            return [page]
        }
        return visual.isEmpty ? [currentPage] : visual
    }

    private func pageAt(_ location: CGPoint, in size: CGSize, pages: [Int]) -> Int? {
        let visual = visualSpreadPages(pages)
        return ReaderSpreadHitTesting.pageIndex(x: location.x, width: size.width, pagesLeftToRight: visual)
    }

    #if os(macOS)
    /// Trackpad swipes and wheel notches turn pages, or pan while zoomed in. The
    /// continuous modes keep their native scrolling.
    private func handlePagedScroll(_ event: NSEvent, location: CGPoint, viewSize: CGSize) -> Bool {
        guard currentZoomAxis == .paged else { return false }
        let canvas = pointerState.canvasFrame
        let point = CGPoint(x: canvas.minX + location.x, y: canvas.minY + viewSize.height - location.y)
        guard point.x >= pointerState.safeFrame.minX, point.x <= pointerState.safeFrame.maxX,
              !(isHUDVisible && pointerState.hudFrame.contains(point)) else { return false }

        let isPrecise = event.hasPreciseScrollingDeltas
        let delta = CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)
        if zoomController.isZoomed {
            // Wheel notches are reported in lines.
            let unit: CGFloat = isPrecise ? 1 : 16
            zoomController.commitPan(
                delta: CGSize(width: delta.width * unit, height: delta.height * unit),
                in: viewSize
            )
            return true
        }

        let phase: ReaderScrollPaging.Phase
        if !event.momentumPhase.isEmpty {
            phase = .momentum
        } else if event.phase.contains(.began) {
            phase = .began
        } else if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            phase = .ended
        } else {
            phase = event.phase.isEmpty ? .unphased : .changed
        }
        if let step = pointerState.paging.step(
            delta: delta,
            phase: phase,
            isPrecise: isPrecise,
            time: event.timestamp,
            isRTL: activeMode.isRTL
        ) {
            handleStep(step)
        }
        return true
    }
    #endif

    private func toggleSpreadZoom(_ page: Int) {
        toggleViewportDoubleTapZoom()
    }

    private func closeAndDismiss() {
        stopAutoTurn()
        batchTranslateTask?.cancel()
        batchTranslateTask = nil
        onDismiss()
    }
}

/// Asks once before downloading the models translation needs.
@available(iOS 26.0, macOS 26.0, *)
private struct TranslationDownloadAlert: ViewModifier {
    let client: JHenTaiBridgeClient
    @Binding var models: [TranslationSetupDTO.Model]
    let pageCount: Int
    let onConfirm: () -> Void
    let onPageCountChange: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: pageCount) { _, _ in onPageCountChange() }
            .alert(
            client.t("translationDownloadTitle"),
            isPresented: Binding(
                get: { !client.isLocked && !models.isEmpty },
                set: { if !$0 { models = [] } }
            )
        ) {
            Button(client.t("cancel"), role: .cancel) {}
            Button(client.t("translationDownloadAction")) { onConfirm() }
        } message: {
            Text(
                models.map { $0.size.isEmpty ? $0.name : "\($0.name) (\($0.size))" }.joined(separator: "\n")
                    + "\n\n" + client.t("translationDownloadHint")
            )
        }
    }
}

private struct ScrollGeometrySnapshot: Equatable, Sendable {
    let contentOffset: CGPoint
    let contentSize: CGSize
    let containerSize: CGSize
    let contentInsets: EdgeInsets
}

@available(iOS 26.0, macOS 26.0, *)
@MainActor
private final class ContinuousScrollTracker {
    var frames: [Int: CGRect] = [:]
    var itemLengths: [Int: CGFloat] = [:]
    var itemCrossLengths: [Int: CGFloat] = [:]
    var geometry: ScrollGeometrySnapshot?
    var scrollPhase: ScrollPhase = .idle
    var suppressReconcileUntil: Date = .distantPast
    var lastObservedOffset: CGPoint?
    var pendingTargetOffsetY: CGFloat?
    var pendingTargetOffsetX: CGFloat?
    var publishedVisiblePages: [Int] = []
    var lastViewportSize: CGSize?
    var resizeAnchor: ReaderContinuousResizeAnchor?
    var isViewportResizing: Bool = false
    var resizeSettleTask: Task<Void, Never>?
    var pagedSelectionSuppressUntil: Date = .distantPast

    func suppressPagedSelection(duration: TimeInterval = 0.4) {
        pagedSelectionSuppressUntil = Date().addingTimeInterval(duration)
    }

    func clearResizeLock() {
        resizeSettleTask?.cancel()
        resizeSettleTask = nil
        isViewportResizing = false
        resizeAnchor = nil
        suppressReconcileUntil = .distantPast
    }

    func reset() {
        frames.removeAll()
        itemLengths.removeAll()
        itemCrossLengths.removeAll()
        geometry = nil
        scrollPhase = .idle
        suppressReconcileUntil = .distantPast
        lastObservedOffset = nil
        pendingTargetOffsetY = nil
        pendingTargetOffsetX = nil
        publishedVisiblePages.removeAll()
        lastViewportSize = nil
        clearResizeLock()
    }
}

/// Latest Duo metrics for the volume-key callback, which outlives the view value
/// that registered it.
@MainActor
private final class ReaderVolumeKeyContext {
    var duo: DuoLayoutMetrics?
}

/// Tracks whether the reader view still owns an in-flight open, including retries.
@MainActor
private final class ReaderSessionLifetime {
    var viewAlive = true
    var openTask: Task<Void, Never>?
}

/// Direction and distance of the next page turn. A reference, so that the page being
/// removed reads the current direction instead of the one it was last rendered with.
@MainActor
private final class ReaderPageTurnMotion {
    var movesLeft = true
    var width: CGFloat = 0
}

@available(iOS 26.0, macOS 26.0, *)
private struct ReaderPageTurnTransition: Transition {
    let motion: ReaderPageTurnMotion
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .offset(x: offset(for: phase))
            .opacity(phase.isIdentity ? 1 : 0)
    }

    private func offset(for phase: TransitionPhase) -> CGFloat {
        guard !reduceMotion, !phase.isIdentity else { return 0 }
        // `phase.value` is -1 before a page appears and 1 after it left.
        return (motion.movesLeft ? -motion.width : motion.width) * CGFloat(phase.value)
    }
}

#if os(macOS)
/// Frames (in global coordinates) and gesture progress for wheel and trackpad paging.
/// Not observed: nothing is drawn from it.
@MainActor
private final class ReaderPointerState {
    var canvasFrame: CGRect = .zero
    var safeFrame: CGRect = .zero
    var hudFrame: CGRect = .zero
    var paging = ReaderScrollPaging()
}

@available(macOS 26.0, *)
private struct ReaderInputMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let reloadBindings: [String]
    let keyboardFocused: Bool
    let reload: (CGPoint, CGSize, Bool) -> Void
    let zoom: (CGFloat, CGPoint, CGSize) -> Void
    let scroll: (NSEvent, CGPoint, CGSize) -> Bool

    final class MonitorView: NSView {
        var handleInput: ((NSEvent, Bool, CGPoint, CGSize) -> Bool)?
        private var token: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            token = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .otherMouseDown, .keyDown]) { [weak self] event in
                guard let self, event.window == self.window else { return event }
                let location = self.convert(event.locationInWindow, from: nil)
                let overReader = self.bounds.contains(location)
                return self.handleInput?(event, overReader, location, self.bounds.size) == true ? nil : event
            }
        }

        func stop() {
            if let token {
                NSEvent.removeMonitor(token)
                self.token = nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private func keyName(_ event: NSEvent) -> String? {
        guard let characters = event.charactersIgnoringModifiers, let scalar = characters.unicodeScalars.first else { return nil }
        if (0xF704...0xF716).contains(scalar.value) { return "f\(scalar.value - 0xF703)" }
        return characters.lowercased()
    }

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handleInput = { event, overReader, location, viewSize in
            guard isEnabled else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            switch event.type {
            case .scrollWheel where overReader && !modifiers.intersection([.command, .control]).isEmpty && event.scrollingDeltaY != 0:
                zoom(exp(event.scrollingDeltaY * 0.008), location, viewSize)
                return true
            case .scrollWheel where overReader && modifiers.intersection([.command, .control]).isEmpty:
                return scroll(event, location, viewSize)
            case .otherMouseDown where overReader:
                let name = event.buttonNumber == 4 ? "mouseButton4" : event.buttonNumber == 3 ? "mouseButton5" : ""
                guard reloadBindings.contains(name), !name.isEmpty else { return false }
                reload(location, viewSize, true)
                return true
            case .keyDown where keyboardFocused && modifiers.isEmpty && !event.isARepeat:
                guard let name = keyName(event), reloadBindings.contains(name) else { return false }
                reload(location, viewSize, overReader)
                return true
            default:
                return false
            }
        }
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }
}
#endif

@available(iOS 26.0, macOS 26.0, *)
private struct ReaderFloatingBallView: View {
    let storageKey: String
    let defaultYRatio: Double
    let containerSize: CGSize
    let systemImage: String
    let accessibilityLabel: String
    let onTap: () -> Void
    let onLongPress: () -> Void

    private let ballSize: CGFloat = 48
    private let edgeInset: CGFloat = 12

    @State private var xRatio: Double?
    @State private var yRatio: Double?
    @State private var dragPosition: CGPoint?
    @State private var isDragging = false

    private var savedXKey: String { "jhentai.reader.ball.\(storageKey).x" }
    private var savedYKey: String { "jhentai.reader.ball.\(storageKey).y" }

    private func clampedPoint(_ point: CGPoint) -> CGPoint {
        let minX = ballSize / 2 + edgeInset
        let maxX = max(minX, containerSize.width - ballSize / 2 - edgeInset)
        let minY = ballSize / 2 + 56
        let maxY = max(minY, containerSize.height - ballSize / 2 - 84)
        return CGPoint(
            x: min(maxX, max(minX, point.x)),
            y: min(maxY, max(minY, point.y))
        )
    }

    private var resolvedCenter: CGPoint {
        if let dragPosition {
            return clampedPoint(dragPosition)
        }
        let xr = xRatio ?? (UserDefaults.standard.object(forKey: savedXKey) as? Double ?? 1.0)
        let yr = yRatio ?? (UserDefaults.standard.object(forKey: savedYKey) as? Double ?? defaultYRatio)
        let minX = ballSize / 2 + edgeInset
        let maxX = max(minX, containerSize.width - ballSize / 2 - edgeInset)
        let minY = ballSize / 2 + 56
        let maxY = max(minY, containerSize.height - ballSize / 2 - 84)
        return CGPoint(
            x: minX + CGFloat(min(1.0, max(0.0, xr))) * (maxX - minX),
            y: minY + CGFloat(min(1.0, max(0.0, yr))) * (maxY - minY)
        )
    }

    var body: some View {
        let center = resolvedCenter
        Image(systemName: systemImage)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: ballSize, height: ballSize)
            .background(Circle().fill(Color.accentColor.opacity(isDragging ? 1.0 : 0.88)))
            .shadow(color: .black.opacity(isDragging ? 0.36 : 0.24), radius: isDragging ? 12 : 8, y: 3)
            .scaleEffect(isDragging ? 1.08 : 1.0)
            .contentShape(Circle())
            .accessibilityLabel(accessibilityLabel)
            .position(center)
            .highPriorityGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("readerFloatingBallSpace"))
                    .onChanged { value in
                        isDragging = true
                        dragPosition = value.location
                    }
                    .onEnded { value in
                        let raw = clampedPoint(value.location)
                        let minY = ballSize / 2 + 56
                        let maxY = max(minY, containerSize.height - ballSize / 2 - 84)
                        let snapRight = raw.x >= containerSize.width / 2
                        let nextX: Double = snapRight ? 1.0 : 0.0
                        let nextY: Double = maxY > minY ? Double((raw.y - minY) / (maxY - minY)) : defaultYRatio
                        UserDefaults.standard.set(nextX, forKey: savedXKey)
                        UserDefaults.standard.set(nextY, forKey: savedYKey)
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            xRatio = nextX
                            yRatio = nextY
                            dragPosition = nil
                            isDragging = false
                        }
                    }
            )
            .onTapGesture {
                guard !isDragging else { return }
                onTap()
            }
            .onLongPressGesture(minimumDuration: 0.45) {
                guard !isDragging else { return }
                onLongPress()
            }
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct ReaderVoiceConfigSheetView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var values: [String: JSONValue]
    @Binding var showVoiceFloatingBall: Bool

    @State private var voiceModels: [AIModelItemDTO] = []
    @State private var isLoadingModels = true
    @State private var showAdvanced = false
    @State private var isRefAudioImporterPresented = false
    @State private var isTranscribingRefAudio = false
    @State private var transcribeError: String?
    @State private var inferenceDeviceId: String = ""

    private var targetVoiceDeviceId: String? {
        let connected = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
        if !inferenceDeviceId.isEmpty && connected.contains(where: { $0.deviceId == inferenceDeviceId }) {
            return inferenceDeviceId
        }
        #if os(iOS)
        return connected.first?.deviceId
        #else
        return nil
        #endif
    }

    private var selectedModelId: String {
        if let raw = values["selectedModelId"]?.stringValue, !raw.isEmpty {
            return raw
        }
        if let selected = voiceModels.first(where: \.isSelected)?.id, !selected.isEmpty {
            return selected
        }
        if let installed = voiceModels.first(where: \.isInstalled)?.id, !installed.isEmpty {
            return installed
        }
        return ""
    }

    private var isDrama3: Bool {
        selectedModelId.contains("drama-3")
    }

    /// vlmScript has no implementation; a stored value shows as translatedFirst.
    private var textSourceBinding: Binding<String> {
        let stored = stringBinding("textSource", defaultValue: "translatedFirst")
        return Binding(
            get: { stored.wrappedValue == "vlmScript" ? "translatedFirst" : stored.wrappedValue },
            set: { stored.wrappedValue = $0 }
        )
    }

    private var isS2Pro: Bool {
        selectedModelId.contains("s2-pro")
    }

    var body: some View {
        let l10n = client.l10n
        let lanPeers = client.cachedLanStatus?.peers ?? []
        let trustedConnected = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }

        JHSettingsForm {
            Section {
                Toggle(l10n.t("aiVoiceFloatingBallShow"), isOn: $showVoiceFloatingBall)
                Toggle(l10n.t("aiVoiceAutoSpeak"), isOn: boolBinding("autoSpeakOnPageTurn", defaultValue: false))
                Picker(l10n.t("aiVoiceDebounce"), selection: intBinding("pageTurnDebounceMs", defaultValue: 300)) {
                    ForEach([0, 300, 600, 1000], id: \.self) { ms in
                        Text("\(ms)ms").tag(ms)
                    }
                }
                Toggle(l10n.t("aiVoicePrefetchNext"), isOn: boolBinding("prefetchNextPage", defaultValue: true))
                Toggle(l10n.t("aiVoiceInterruptOnTurn"), isOn: boolBinding("interruptOnPageTurn", defaultValue: true))
                VStack(alignment: .leading) {
                    Text("\(l10n.t("aiVoiceSpeed")): \(String(format: "%.2fx", values["speechSpeed"]?.doubleValue ?? 1.0))")
                        .font(.caption)
                    Slider(value: doubleBinding("speechSpeed", defaultValue: 1.0), in: 0.75...1.5, step: 0.05)
                }
                VStack(alignment: .leading) {
                    Text("\(l10n.t("aiVoiceVolume")): \(Int(((values["speechVolume"]?.doubleValue ?? 1.0) * 100).rounded()))%")
                        .font(.caption)
                    Slider(value: doubleBinding("speechVolume", defaultValue: 1.0), in: 0.0...1.0, step: 0.05)
                }
            }

            Section(l10n.t("aiVoiceModelSection")) {
                if !trustedConnected.isEmpty || !lanPeers.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(l10n.t("aiVoiceLanHosts"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(trustedConnected) { dev in
                            Label(dev.name, systemImage: "desktopcomputer")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                        ForEach(lanPeers) { peer in
                            Label("\(peer.name) (\(peer.host))", systemImage: "network")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if isLoadingModels && voiceModels.isEmpty {
                    ProgressView()
                } else {
                    ForEach(voiceModels) { model in
                        voiceModelSelectorRow(model, l10n: l10n)
                    }
                }
            }

            if isDrama3 {
                Section(l10n.t("aiVoiceDrama3Config")) {
                    Picker(l10n.t("aiVoiceEmotionStyle"), selection: stringBinding("emotionStyle", defaultValue: "natural")) {
                        Text(l10n.t("aiVoiceEmotionOff")).tag("off")
                        Text(l10n.t("aiVoiceEmotionNatural")).tag("natural")
                        Text(l10n.t("aiVoiceEmotionDramatic")).tag("dramatic")
                    }
                }
            }

            if isS2Pro || !isDrama3 {
                Section(l10n.t("aiVoiceS2Config")) {
                    let refPath = values["referenceAudioPath"]?.stringValue ?? ""
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("referenceAudio"))
                                .font(.subheadline)
                            Text(refPath.isEmpty ? l10n.t("referenceAudioNone") : URL(fileURLWithPath: refPath).lastPathComponent)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if !refPath.isEmpty {
                            Button(l10n.t("clear"), role: .destructive) {
                                let prev = values["referenceAudioPath"]
                                SettingsWrite.commit(
                                    client: client,
                                    apply: { values.removeValue(forKey: "referenceAudioPath") },
                                    restore: { values["referenceAudioPath"] = prev },
                                    save: { try await client.updateAIConfig(area: "fishAudio", values: ["referenceAudioPath": .null]) }
                                )
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Button(l10n.t("chooseAudio")) {
                            isRefAudioImporterPresented = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    HStack(spacing: 8) {
                        draftField(l10n.t("aiVoiceReferenceText"), key: "referenceAudioText")
                        Button {
                            Task { await runAutoTranscribe(path: refPath) }
                        } label: {
                            if isTranscribingRefAudio {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text(l10n.t("autoTranscribe"))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(refPath.isEmpty || isTranscribingRefAudio)
                    }
                    if let transcribeError, !transcribeError.isEmpty {
                        Text(transcribeError)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                    let activeVoiceModel = values["selectedModelId"]?.stringValue ?? ""
                    let refTextValue = values["referenceAudioText"]?.stringValue ?? ""
                    if activeVoiceModel.lowercased().hasPrefix("ming3"),
                       !refPath.isEmpty,
                       refTextValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(l10n.t("ming3ReferenceHint"))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    Picker(l10n.t("aiVoiceToneMode"), selection: stringBinding("toneMode", defaultValue: "adaptive")) {
                        Text(l10n.t("aiVoiceToneAdaptive")).tag("adaptive")
                        Text(l10n.t("aiVoiceToneOff")).tag("off")
                    }
                    if (values["toneMode"]?.stringValue ?? "adaptive") != "off" {
                        Picker(l10n.t("aiVoiceEmotionStyle"), selection: stringBinding("emotionStyle", defaultValue: "natural")) {
                            Text(l10n.t("aiVoiceEmotionOff")).tag("off")
                            Text(l10n.t("aiVoiceEmotionNatural")).tag("natural")
                            Text(l10n.t("aiVoiceEmotionDramatic")).tag("dramatic")
                        }
                    }
                    draftField(l10n.t("aiVoiceCustomInstructPlaceholder"), key: "customToneInstruct")
                }
            }

            Section(l10n.t("aiVoice")) {
                Picker(l10n.t("aiVoiceTextSource"), selection: textSourceBinding) {
                    Text(l10n.t("aiVoiceSourceTranslated")).tag("translatedFirst")
                    Text(l10n.t("aiVoiceSourceOcr")).tag("ocrOriginal")
                }
                Toggle(l10n.t("aiVoiceSkipSfx"), isOn: boolBinding("skipOnomatopoeia", defaultValue: true))
                Toggle(l10n.t("aiVoiceAudioCache"), isOn: boolBinding("enableAudioCache", defaultValue: true))
                Toggle(l10n.t("aiVoiceStreaming"), isOn: boolBinding("enableStreaming", defaultValue: true))
            }

            Section {
                DisclosureGroup(isExpanded: $showAdvanced) {
                    VStack(alignment: .leading) {
                        Text("Temperature: \(String(format: "%.2f", values["temperature"]?.doubleValue ?? 0.7))")
                            .font(.caption)
                        Slider(value: doubleBinding("temperature", defaultValue: 0.7), in: 0.1...1.5, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        Text("Top-P: \(String(format: "%.2f", values["topP"]?.doubleValue ?? 0.8))")
                            .font(.caption)
                        Slider(value: doubleBinding("topP", defaultValue: 0.8), in: 0.1...1.0, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        Text("Repetition Penalty: \(String(format: "%.2f", values["repetitionPenalty"]?.doubleValue ?? 1.1))")
                            .font(.caption)
                        Slider(value: doubleBinding("repetitionPenalty", defaultValue: 1.1), in: 0.8...1.6, step: 0.05)
                    }
                } label: {
                    Text(l10n.t("aiVoiceAdvancedParams"))
                }
            }
        }
        .navigationTitle(l10n.t("aiVoiceSettings"))
        .fileImporter(
            isPresented: $isRefAudioImporterPresented,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let savedPath: String
            let absPathForAsr: String
            if let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                let refDir = docsDir.appendingPathComponent("JHTData/voice_refs", isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: refDir, withIntermediateDirectories: true)
                    if let prevRaw = values["referenceAudioPath"]?.stringValue, !prevRaw.isEmpty {
                        let prevURL = prevRaw.hasPrefix("/")
                            ? URL(fileURLWithPath: prevRaw)
                            : docsDir.appendingPathComponent("JHTData/\(prevRaw)")
                        if prevURL.deletingLastPathComponent().standardizedFileURL == refDir.standardizedFileURL {
                            try? FileManager.default.removeItem(at: prevURL)
                        }
                    }
                    let safeName = url.lastPathComponent.replacingOccurrences(of: "/", with: "_")
                    let fileName = "ref_\(Int(Date().timeIntervalSince1970 * 1000))_\(safeName)"
                    let destURL = refDir.appendingPathComponent(fileName)
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        try? FileManager.default.removeItem(at: destURL)
                    }
                    do {
                        try FileManager.default.copyItem(at: url, to: destURL)
                    } catch {
                        let data = try Data(contentsOf: url)
                        try data.write(to: destURL, options: .atomic)
                    }
                    savedPath = "voice_refs/\(fileName)"
                    absPathForAsr = destURL.path
                } catch {
                    savedPath = url.path
                    absPathForAsr = url.path
                }
            } else {
                savedPath = url.path
                absPathForAsr = url.path
            }
            let prev = values["referenceAudioPath"]
            SettingsWrite.commit(
                client: client,
                apply: { values["referenceAudioPath"] = .string(savedPath) },
                restore: { values["referenceAudioPath"] = prev },
                save: { try await client.updateAIConfig(area: "fishAudio", values: ["referenceAudioPath": .string(savedPath)]) }
            )
            let existingText = (values["referenceAudioText"]?.stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if existingText.isEmpty {
                Task { await runAutoTranscribe(path: absPathForAsr, autoDownload: false) }
            }
        }
        .task {
            await client.refreshLanStatus()
            if let aiStatus = try? await client.getAIStatus() {
                values = aiStatus.fishAudio
                inferenceDeviceId = aiStatus.inference["inferenceDeviceId"]?.stringValue ?? ""
            }
            await reloadModels()
        }
        .onChange(of: client.aiModelProgress) { oldValue, newValue in
            guard targetVoiceDeviceId == nil else { return }
            let changed = newValue.contains { key, event in
                ["installed", "failed", "not_installed"].contains(event.status)
                    && oldValue[key]?.status != event.status
            }
            if changed {
                Task { await reloadModels() }
            }
        }
        .jhUnavailableInLite(client, title: l10n.t("aiVoiceSettings"))
    }

    @ViewBuilder
    private func voiceModelSelectorRow(_ model: AIModelItemDTO, l10n: JHL10n) -> some View {
        let targetId = targetVoiceDeviceId
        let live = targetId == nil ? client.aiModelProgress["\(model.area):\(model.id)"] : nil
        let isInstalled: Bool = {
            if let live {
                if live.status == "installed" { return true }
                if live.status == "not_installed" { return false }
            }
            return model.isInstalled
        }()
        let isDownloading = live?.isActive ?? model.isDownloading
        let progress = live?.progress ?? model.progress
        let isSelected = selectedModelId == model.id

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: isInstalled ? (isSelected ? "checkmark.circle.fill" : "circle") : "arrow.down.circle")
                    .foregroundStyle(isInstalled && isSelected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.name)
                        .font(.subheadline.weight(.medium))
                    Text([model.sizeLabel, model.recommendationReason].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isDownloading {
                    AIModelDownloadProgressLabel(client: client, model: model, live: live, isLocal: targetId == nil)
                } else if isInstalled {
                    if isSelected {
                        Text(l10n.t("lanModelActiveBadge"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Button(l10n.t("lanModelUse")) {
                            useVoiceModel(model, targetDeviceId: targetId)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    Button(l10n.t("download")) {
                        Task {
                            _ = try? await client.downloadAIModel(id: model.id, area: model.area, deviceId: targetId)
                            await reloadModels()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            if isDownloading {
                ProgressView(value: min(1.0, max(0.0, progress)))
            }
            if isInstalled && !isDownloading {
                AIModelRuntimeHint(client: client, model: model, targetDeviceId: targetId) {
                    await reloadModels()
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard isInstalled, !isSelected else { return }
            useVoiceModel(model, targetDeviceId: targetId)
        }
    }

    private func useVoiceModel(_ model: AIModelItemDTO, targetDeviceId: String?) {
        let previousId = values["selectedModelId"]
        let previousModels = voiceModels
        values["selectedModelId"] = .string(model.id)
        voiceModels = voiceModels.map { $0.withSelected($0.id == model.id) }
        Task {
            do {
                _ = try await client.selectAIModel(id: model.id, area: model.area, deviceId: targetDeviceId)
            } catch {
                if values["selectedModelId"] == .string(model.id) {
                    values["selectedModelId"] = previousId
                    voiceModels = previousModels
                }
                client.showLocalToast(error.localizedDescription)
            }
            await reloadModels()
        }
    }

    /// With `autoDownload` off (a file was just picked) a missing model is not
    /// an error: the button next to the transcript downloads it on request.
    private func runAutoTranscribe(path: String, autoDownload: Bool = true) async {
        guard !path.isEmpty, !isTranscribingRefAudio else { return }
        isTranscribingRefAudio = true
        transcribeError = nil
        defer { isTranscribingRefAudio = false }
        do {
            let result = try await client.transcribeReferenceAudio(path: path, autoDownload: autoDownload)
            if !result.text.isEmpty {
                values["referenceAudioText"] = .string(result.text)
            }
        } catch {
            if autoDownload { transcribeError = error.localizedDescription }
        }
    }

    private func reloadModels() async {
        defer { isLoadingModels = false }
        if let all = try? await client.listAIModels(deviceId: targetVoiceDeviceId) {
            voiceModels = all.filter { $0.area == "voice" }
        }
    }

    private func draftField(_ title: String, key: String) -> some View {
        let binding = stringBinding(key, defaultValue: "")
        return JHDraftTextField(title: title, value: binding.wrappedValue) {
            binding.wrappedValue = $0
        }
    }

    private func boolBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { values[key]?.boolValue ?? defaultValue },
            set: { next in
                let prev = values[key]
                SettingsWrite.commit(
                    id: "fishAudio.\(key)",
                    client: client,
                    apply: { values[key] = .bool(next) },
                    restore: { values[key] = prev },
                    save: { try await client.updateAIConfig(area: "fishAudio", values: [key: .bool(next)]) }
                )
            }
        )
    }

    private func stringBinding(_ key: String, defaultValue: String) -> Binding<String> {
        Binding(
            get: { values[key]?.stringValue ?? defaultValue },
            set: { next in
                let prev = values[key]
                SettingsWrite.commit(
                    id: "fishAudio.\(key)",
                    client: client,
                    apply: { values[key] = .string(next) },
                    restore: { values[key] = prev },
                    save: { try await client.updateAIConfig(area: "fishAudio", values: [key: .string(next)]) }
                )
            }
        )
    }

    private func intBinding(_ key: String, defaultValue: Int) -> Binding<Int> {
        Binding(
            get: { values[key]?.intValue ?? defaultValue },
            set: { next in
                let prev = values[key]
                SettingsWrite.commit(
                    id: "fishAudio.\(key)",
                    client: client,
                    apply: { values[key] = .int(next) },
                    restore: { values[key] = prev },
                    save: { try await client.updateAIConfig(area: "fishAudio", values: [key: .int(next)]) }
                )
            }
        )
    }

    private func doubleBinding(_ key: String, defaultValue: Double) -> Binding<Double> {
        Binding(
            get: { values[key]?.doubleValue ?? defaultValue },
            set: { next in
                let prev = values[key]
                SettingsWrite.commit(
                    id: "fishAudio.\(key)",
                    client: client,
                    apply: { values[key] = .double(next) },
                    restore: { values[key] = prev },
                    save: { try await client.updateAIConfig(area: "fishAudio", values: [key: .double(next)]) }
                )
            }
        )
    }
}

/// Computes which thumbnail strip indices are fully visible and decides whether
/// selecting a target page should scroll the strip at all.
public enum ReaderThumbnailStripScroll {
    public static func visibleIndexRange(
        contentOffsetX: CGFloat,
        viewportWidth: CGFloat,
        totalPages: Int,
        itemWidth: CGFloat = 44,
        spacing: CGFloat = 8,
        leadingPadding: CGFloat = 4
    ) -> ClosedRange<Int>? {
        let stride = itemWidth + spacing
        guard totalPages > 0, viewportWidth > 0, stride > 0 else { return nil }
        let startX = max(0, contentOffsetX)
        let firstVisible = max(0, Int(ceil((startX - leadingPadding) / stride)))
        let lastVisible = min(
            totalPages - 1,
            Int(floor((startX + viewportWidth - leadingPadding - itemWidth) / stride))
        )
        guard firstVisible <= lastVisible else { return nil }
        return firstVisible...lastVisible
    }

    public static func scrollAnchor(
        for targetPage: Int,
        visibleRange: ClosedRange<Int>?
    ) -> UnitPoint? {
        guard let visibleRange else { return .center }
        if visibleRange.contains(targetPage) {
            return nil
        }
        if targetPage < visibleRange.lowerBound {
            return (visibleRange.lowerBound - targetPage <= 2) ? .leading : .center
        }
        return (targetPage - visibleRange.upperBound <= 2) ? .trailing : .center
    }
}
