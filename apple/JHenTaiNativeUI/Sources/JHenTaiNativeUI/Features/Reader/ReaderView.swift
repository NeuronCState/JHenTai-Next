import SwiftUI

#if canImport(UIKit)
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
    @ObservedObject var client: JHenTaiBridgeClient
    public let request: ReaderLaunchRequest
    public let onDismiss: () -> Void

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.nativeImageLoader) private var imageLoader
    @Environment(\.duoLayoutMetrics) private var duo
    @Environment(\.nativeReaderHostHooks) private var hostHooks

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
    @State private var thumbnailWarmingTask: Task<Void, Never>?
    @State private var jumpSerial = 0
    @State private var pendingVerticalJump: Int?
    @State private var verticalJumpTask: Task<Void, Never>?

    @State private var pageStates: [Int: ReaderPageLoadState] = [:]
    @State private var inFlightPages: [Int: Task<ReaderPageImageDTO, Error>] = [:]
    @State private var translationRevision = 0
    @State private var pageTransforms: [Int: ReaderPageTransform] = [:]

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
    @State private var pageTurnForward = true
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
    @State private var preferSuperResolution: Bool = false
    /// True only while a page or batch translation request is in flight.
    @State private var preferTranslation: Bool = false
    @State private var showTranslationOverlay: Bool = true
    @State private var translatingPages: Set<Int> = []
    @State private var translateBatchProgress: (completed: Int, total: Int)? = nil
    @State private var batchTranslateTask: Task<Void, Never>? = nil
    @AppStorage("jhentai.reader.translateBatchCount") private var translateBatchCount: Int = 3
    @State private var hasLoadedSessionSettings: Bool = false
    /// Stays true across the load assignment and the onChange that assignment schedules.
    @State private var suppressReadSettingPersistence = false
    @State private var sessionReadDirection: String?
    @State private var sessionAutoModeInterval: Double?
    @State private var pageLoadGeneration: [Int: UUID] = [:]
    @State private var translationBatchID = UUID()
    @State private var continuousScrollArmed = false
    @State private var continuousVisibleRevision = 0
    @State private var sessionLifetime = ReaderSessionLifetime()
    @State private var volumeKeyContext = ReaderVolumeKeyContext()

    @State private var isHUDVisible: Bool = true
    @State private var showThumbnailStrip: Bool = false
    @State private var isSettingsPopoverPresented: Bool = false
    @State private var isAITranslationSettingsPresented: Bool = false
    @State private var aiTranslationConfig: [String: JSONValue] = [:]
    @State private var isAutoTurnActive: Bool = false
    @State private var autoTurnInterval: Double = 3.0
    @State private var autoTurnTask: Task<Void, Never>?
    @State private var sliderValue: Double
    @State private var isScrubbingSlider: Bool = false
    @State private var lastGeometryResolvedPage: Int = -1
    @State private var scrollTracker = ContinuousScrollTracker()

    @State private var isLoadingSession: Bool = true
    @State private var sessionError: String?
    @State private var ocrResultText: String?
    @State private var isRunningOCR: Bool = false
    #if os(macOS)
    @FocusState private var keyboardFocused: Bool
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

    private var visiblePageZoomed: Bool {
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
                    readerCanvas
                        #if os(macOS)
                        .background {
                            ReaderInputMonitor(
                                reloadBindings: reloadImageBindings,
                                keyboardFocused: keyboardFocused && enableKeyboardNavigation,
                                reload: { location, viewSize, overReader in
                                    let pages = pointerTargetPages(location: location, viewSize: viewSize, overReader: overReader)
                                    for page in pages {
                                        Task { await loadPage(page, forceRefresh: true) }
                                    }
                                },
                                zoom: { factor, location, viewSize in
                                    let pages = pointerTargetPages(location: location, viewSize: viewSize, overReader: true)
                                    for page in pages {
                                        let transform = pageTransforms[page] ?? ReaderPageTransform()
                                        let scale = min(5, max(1, transform.scale * factor))
                                        pageTransforms[page] = scale <= 1.01
                                            ? ReaderPageTransform()
                                            : ReaderPageTransform(scale: scale, offset: transform.offset)
                                    }
                                }
                            )
                        }
                        #endif
                        .ignoresSafeArea()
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
                if let progress = translateBatchProgress {
                    VStack {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("\(client.t("translatingProgress")) \(progress.completed)/\(progress.total)…")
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
                }

                // Bottom scrubber HUD anchored cleanly at the bottom edge when visible.
                if isHUDVisible {
                    #if os(macOS)
                    Color.clear
                        .safeAreaBar(edge: .bottom) {
                            bottomHUDBar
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
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .toolbar(isHUDVisible ? .visible : .hidden, for: .navigationBar)
            .statusBarHidden(!isHUDVisible)
            #else
            .toolbar(isHUDVisible ? .visible : .hidden)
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
        .focused($keyboardFocused)
        .onKeyPress(.leftArrow) {
            guard enableKeyboardNavigation else { return .ignored }
            handleStep(activeMode.isRTL ? 1 : -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard enableKeyboardNavigation else { return .ignored }
            handleStep(activeMode.isRTL ? -1 : 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard enableKeyboardNavigation else { return .ignored }
            handleStep(-1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard enableKeyboardNavigation else { return .ignored }
            handleStep(1)
            return .handled
        }
        .onKeyPress(.space) {
            guard enableKeyboardNavigation else { return .ignored }
            handleStep(1)
            return .handled
        }
        .onKeyPress(.escape) {
            closeAndDismiss()
            return .handled
        }
        #endif
        .sheet(
            isPresented: Binding(
                get: { !client.isLocked && ocrResultText != nil },
                set: { if !$0 { ocrResultText = nil } }
            )
        ) {
            ocrSheet
        }
        .sheet(isPresented: $isBookmarkListPresented.gated(by: client.isLocked)) {
            bookmarkListSheet
        }
        .task(id: showThumbnailStrip) {
            if showThumbnailStrip { await prefetchThumbnails(around: currentPage) }
        }
        .sheet(isPresented: $isAITranslationSettingsPresented.gated(by: client.isLocked)) {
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
        .task {
            #if os(macOS)
            keyboardFocused = true
            #endif
            await openSession()
        }
        .onAppear {
            volumeKeyContext.duo = duo
        }
        .onChange(of: duo) { _, metrics in
            volumeKeyContext.duo = metrics
            guard hasLoadedSessionSettings, !suppressReadSettingPersistence else { return }
            normalizeCurrentPageIfNeeded()
        }
        .onDisappear {
            sessionLifetime.viewAlive = false
            sessionLifetime.openTask?.cancel()
            stopAutoTurn()
            verticalJumpTask?.cancel()
            pageWarmingTask?.cancel()
            pageWarmingTask = nil
            thumbnailWarmingTask?.cancel()
            thumbnailWarmingTask = nil
            loadedThumbnailRanges.removeAll()
            loadingThumbnailRanges.removeAll()
            thumbnails.removeAll()
            batchTranslateTask?.cancel()
            batchTranslateTask = nil
            translatingPages = []
            translateBatchProgress = nil
            preferTranslation = false
            applyKeepAwake(false)
            hostHooks?.setVolumeKeyPagingEnabled?(false, nil)
            if let sessionId = session?.sessionId {
                session = nil
                Task {
                    _ = try? await client.closeReaderSession(sessionId: sessionId)
                }
            }
        }
        .onReceive(client.$lastSettingsChange) { change in
            guard change?.section == "ai", change?.key == "imageTranslation" else { return }
            translationRevision += 1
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
                sliderValue = Double(newPage)
            }
            onPageChanged(to: newPage)
        }
        .onChange(of: preferSuperResolution) { _, enabled in
            if enabled {
                enhanceVisiblePagesInPlace()
            }
        }
        .onChange(of: baseMode) { _, newMode in
            scrollTracker.frames.removeAll()
            scrollTracker.geometry = nil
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
                    guard spreads.indices.contains(next),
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

    private var pageTurnTransition: AnyTransition {
        let insertion: Edge = pageTurnForward ? .trailing : .leading
        let removal: Edge = pageTurnForward ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: insertion).combined(with: .opacity),
            removal: .move(edge: removal).combined(with: .opacity)
        )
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
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(0..<totalPages, id: \.self) { index in
                        pageSurface(for: index, fitMode: .verticalContinuous)
                            .id(index)
                            .onGeometryChange(for: CGRect.self) { geo in
                                geo.frame(in: .named("readerContinuousViewport"))
                            } action: { frame in
                                scrollTracker.frames[index] = frame
                                reconcileContinuousCurrentPage()
                                publishContinuousVisiblePages()
                            }
                            .onAppear {
                                Task { await loadPage(index) }
                            }
                            .onDisappear {
                                scrollTracker.frames.removeValue(forKey: index)
                                publishContinuousVisiblePages()
                            }
                    }
                }
            }
            .coordinateSpace(name: "readerContinuousViewport")
            .onScrollGeometryChange(for: ScrollGeometrySnapshot.self) { geo in
                ScrollGeometrySnapshot(
                    contentOffset: geo.contentOffset,
                    contentSize: geo.contentSize,
                    containerSize: geo.containerSize,
                    contentInsets: geo.contentInsets
                )
            } action: { _, snapshot in
                scrollTracker.geometry = snapshot
                guard continuousScrollArmed else { return }
                reconcileContinuousCurrentPage()
                publishContinuousVisiblePages()
            }
            .scrollEdgeEffectHidden(true, for: [.top, .bottom])
            .onAppear {
                continuousScrollArmed = false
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
            .onChange(of: currentPage) { _, targetPage in
                // Only programmatically scroll when triggered by step/HUD rather than organic scrolling.
                if targetPage != lastGeometryResolvedPage {
                    lastGeometryResolvedPage = targetPage
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(targetPage, anchor: .top)
                    }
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
                                geo.frame(in: .named("readerContinuousViewport"))
                            } action: { frame in
                                scrollTracker.frames[index] = frame
                                reconcileContinuousCurrentPage()
                                publishContinuousVisiblePages()
                            }
                            .onAppear {
                                Task { await loadPage(index) }
                            }
                            .onDisappear {
                                scrollTracker.frames.removeValue(forKey: index)
                                publishContinuousVisiblePages()
                            }
                        }
                    }
                }
                .coordinateSpace(name: "readerContinuousViewport")
                .onScrollGeometryChange(for: ScrollGeometrySnapshot.self) { geo in
                    ScrollGeometrySnapshot(
                        contentOffset: geo.contentOffset,
                        contentSize: geo.contentSize,
                        containerSize: geo.containerSize,
                        contentInsets: geo.contentInsets
                    )
                } action: { _, snapshot in
                    scrollTracker.geometry = snapshot
                    guard continuousScrollArmed else { return }
                    reconcileContinuousCurrentPage()
                    publishContinuousVisiblePages()
                }
                .environment(\.layoutDirection, activeMode.isRTL ? .rightToLeft : .leftToRight)
                .scrollEdgeEffectHidden(true, for: [.leading, .trailing, .top, .bottom])
                .onAppear {
                    continuousScrollArmed = false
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
                .onChange(of: currentPage) { _, targetPage in
                    if targetPage != lastGeometryResolvedPage {
                        lastGeometryResolvedPage = targetPage
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(targetPage, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func pageSurface(for index: Int, fitMode: ReaderPageFitMode, handleTapLocally: Bool = true) -> some View {
        let tapHandler: ((ReaderTapZone) -> Void)? = handleTapLocally ? { zone in handleTapZone(zone) } : nil
        let source = thumbnailSource(for: index, includePageImage: false)
        let preview = source.isAvailable ? imageLoader?.cachedImage(
            url: source.url, localPath: source.localPath,
            maxPixelSize: ReaderThumbnailSource.detailPixelSize, spriteCropRect: source.spriteCropRect
        ) ?? imageLoader?.cachedImage(
            url: source.url, localPath: source.localPath,
            maxPixelSize: ReaderThumbnailSource.maxPixelSize, spriteCropRect: source.spriteCropRect
        ) : nil
        return ZoomableReaderPageView(
            pageIndex: index,
            pageState: pageStates[index] ?? .idle,
            transform: Binding(
                get: { pageTransforms[index] ?? ReaderPageTransform() },
                set: { pageTransforms[index] = $0 }
            ),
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
            }
        )
    }

    // MARK: - Native Liquid Glass Toolbar & Bottom HUD

    @ViewBuilder
    private var readerToolbarTrailingItems: some View {
        let visiblePages = currentVisibleActionPages
        let isCurrentTranslated: Bool = {
            guard !visiblePages.isEmpty else { return false }
            return showTranslationOverlay && visiblePages.allSatisfy { page in
                if case .loaded(let dto) = pageStates[page] {
                    return dto.isTranslated
                }
                return false
            }
        }()
        let isTranslatingNow = !translatingPages.isEmpty

        Button {
            handleTranslateButtonTap()
        } label: {
            Image(systemName: "translate")
                .foregroundStyle((isCurrentTranslated || isTranslatingNow) ? Color.accentColor : Color.primary)
        }
        .accessibilityLabel(client.t("aiImageTranslation"))
        .disabled(isTranslatingNow)

        Button {
            Task { await toggleBookmark() }
        } label: {
            Image(systemName: bookmarks.contains(currentPage) ? "bookmark.fill" : "bookmark")
                .foregroundStyle(bookmarks.contains(currentPage) ? .yellow : .primary)
        }
        .accessibilityLabel(client.t("bookmarks"))
        .contextMenu {
            Button(client.l10n.bookBookmarks(bookmarks.count)) { isBookmarkListPresented = true }
        }

        Menu {
            Button {
                isBookmarkListPresented = true
            } label: {
                Label(client.l10n.bookBookmarks(bookmarks.count), systemImage: "bookmark.circle")
            }
            Divider()
            Button {
                preferSuperResolution.toggle()
            } label: {
                Label(
                    client.t("superResolution"),
                    systemImage: preferSuperResolution ? "checkmark" : "wand.and.stars"
                )
            }

            Menu {
                ForEach([1, 3, 5, 10], id: \.self) { count in
                    Button {
                        translateBatchCount = count
                    } label: {
                        Label(
                            "\(count) \(client.t("pagesUnit"))",
                            systemImage: translateBatchCount == count ? "checkmark" : ""
                        )
                    }
                }
            } label: {
                Label(
                    "\(client.t("translateBatchCount")) (\(translateBatchCount) \(client.t("pagesUnit")))",
                    systemImage: "square.stack.3d.up"
                )
            }

            if hostHooks?.invokeLiveTextOCR != nil {
                Button {
                    Task { await runLiveTextOCR() }
                } label: {
                    Label(client.t("liveTextOCR"), systemImage: "text.viewfinder")
                }
                .disabled(isRunningOCR)
            }

            Divider()

            if let filePath = pageStates[currentPage]?.loadedFilePath {
                ShareLink(item: URL(fileURLWithPath: filePath)) {
                    Label(client.t("shareCurrentPage"), systemImage: "square.and.arrow.up")
                }
                Button {
                    saveImageToPhotos(filePath: filePath)
                } label: {
                    Label(client.t("saveImageToPhotos"), systemImage: "square.and.arrow.down")
                }
                Divider()
            }

            Button {
                isAITranslationSettingsPresented = true
            } label: {
                Label(client.t("aiTranslationSettings"), systemImage: "slider.horizontal.3")
            }
            .disabled(isTranslatingNow)

            if let toggleFullScreen = hostHooks?.toggleFullScreen {
                Divider()
                Button(action: toggleFullScreen) {
                    Label(client.t("toggleFullScreen"), systemImage: "arrow.up.left.and.arrow.down.right")
                }
            }
        } label: {
            if isRunningOCR {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "sparkles")
                    .foregroundStyle((preferSuperResolution || preferTranslation) ? .cyan : .primary)
            }
        }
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
                    withAnimation(.snappy) {
                        showThumbnailStrip.toggle()
                    }
                } label: {
                    Image(systemName: showThumbnailStrip ? "rectangle.grid.1x2.fill" : "rectangle.grid.1x2")
                        .foregroundStyle(showThumbnailStrip ? Color.accentColor : Color.primary)
                        .frame(width: controlWidth, height: controlWidth)
                }
                .buttonStyle(.plain)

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
                    .onChange(of: sliderValue) { _, newValue in
                        guard !isScrubbingSlider else { return }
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
                }
                .buttonStyle(.plain)
                .popover(isPresented: $isSettingsPopoverPresented.gated(by: client.isLocked)) {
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
                        .task(id: session?.sessionId) { await prefetchThumbnails(around: index) }
                    }
                }
                .padding(.horizontal, 4)
            }
            .frame(height: 62)
            .onAppear { stripProxy.scrollTo(currentPage, anchor: .center) }
            .onChange(of: session?.sessionId) { _, _ in
                stripProxy.scrollTo(currentPage, anchor: .center)
            }
            .onChange(of: currentPage) { _, page in
                withAnimation(.snappy) { stripProxy.scrollTo(page, anchor: .center) }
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
                    ForEach(ReaderMode.allCases) { mode in
                        Label(l10n.readerModeTitle(mode), systemImage: mode.systemImage).tag(mode)
                    }
                }

                if baseMode.isSinglePageHorizontal {
                    Toggle(l10n.t("smartAutoSpread"), isOn: $smartAutoSpread)
                }
                Toggle(l10n.t("displayFirstPageAlone"), isOn: $displayFirstPageAlone)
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
        .frame(minWidth: 300, minHeight: 360)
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
        ReaderThumbnailSource(loadedFilePath: includePageImage ? pageStates[index]?.loadedFilePath : nil,
                              entry: thumbnails[index], fallback: request.thumbnails[index])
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
                if bookmarks.isEmpty {
                    Text(client.t("noBookmarks")).foregroundStyle(.secondary)
                }
                ForEach(ReaderBookmarkNavigation.sortedPages(bookmarks, totalPages: totalPages), id: \.self) { index in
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
            .task {
                guard let session else { return }
                do {
                    let response = try await client.listReaderBookmarks(sessionId: session.sessionId)
                    bookmarks = Set(response.bookmarks.map(\.pageIndex))
                    bookmarkNotes = response.bookmarks.reduce(into: [:]) { $0[$1.pageIndex] = $1.note }
                } catch { client.showLocalToast(client.t("bookmarkFailed")) }
            }
        }
        .presentationDetents([.medium, .large])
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
        currentPage = target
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

    private func reconcileContinuousCurrentPage() {
        guard activeMode == .vertical || activeMode.isHorizontalContinuous,
              !isScrubbingSlider,
              let snapshot = scrollTracker.geometry,
              !scrollTracker.frames.isEmpty else {
            return
        }
        let isVertical = activeMode == .vertical
        let viewportLength = max(1, isVertical ? snapshot.containerSize.height : snapshot.containerSize.width)

        let isAtStart: Bool = {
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
        }()

        let isAtEnd: Bool = {
            guard totalPages > 1,
                  let lastFrame = scrollTracker.frames[totalPages - 1] else {
                return false
            }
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
        }()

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

            await loadVisibleAndPrefetch(for: currentPage)
            guard !Task.isCancelled, lifetime.viewAlive, session?.sessionId == opened.sessionId else {
                if !lifetime.viewAlive || Task.isCancelled {
                    await abandonOpenedSession(opened.sessionId, lifetime: lifetime)
                }
                return
            }
            let selectedPage = currentPage
            let savedPages = sortedBookmarkPages.filter { $0 != selectedPage }
            thumbnailWarmingTask = Task(priority: .utility) {
                await warmThumbnails(around: [selectedPage], sessionID: opened.sessionId)
                await warmThumbnails(around: savedPages, sessionID: opened.sessionId)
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
        guard let sessionId = session?.sessionId else { return }
        Task {
            await loadVisibleAndPrefetch(for: page)
            guard session?.sessionId == sessionId, page == currentPage else { return }
            _ = try? await client.saveReaderProgress(sessionId: sessionId, pageIndex: page)
        }
    }

    private func loadVisibleAndPrefetch(for page: Int) async {
        guard let sessionId = session?.sessionId else { return }
        var visible: [Int] = [page]
        if activeMode.isDoublePage {
            let spreads = ReaderSpreadLayout.computeSpreads(
                totalPages: totalPages,
                displayFirstPageAlone: displayFirstPageAlone,
                isRTL: activeMode.isRTL
            )
            let spreadIdx = ReaderSpreadLayout.spreadIndex(forPage: page, in: spreads)
            if spreads.indices.contains(spreadIdx) {
                visible = spreads[spreadIdx]
            }
        }

        let upcoming = ReaderBookmarkNavigation.forwardPrefetchPages(
            after: visible.max() ?? page, totalPages: totalPages
        )
        async let prefetch: Void = prefetchOnlinePages(upcoming, for: page, sessionID: sessionId)

        if visible.count == 2 {
            async let first = loadPage(visible[0])
            async let second = loadPage(visible[1])
            _ = await (first, second)
        } else {
            await loadPage(page)
        }

        await prefetch
        guard !Task.isCancelled, session?.sessionId == sessionId, currentPage == page else { return }
        pageWarmingTask?.cancel()
        let useSuperResolution = preferSuperResolution
        pageWarmingTask = Task(priority: .utility) {
            // Warm in reading order and keep only one speculative decode in flight.
            for idx in upcoming {
                guard !Task.isCancelled, session?.sessionId == sessionId else { return }
                let dto: ReaderPageImageDTO
                if case .loaded(let loaded) = pageStates[idx] {
                    dto = loaded
                } else {
                    guard let fetched = try? await client.getReaderPageImage(
                        sessionId: sessionId, pageIndex: idx, preferSuperResolution: useSuperResolution
                    ) else { continue }
                    dto = fetched
                }
                guard !Task.isCancelled, session?.sessionId == sessionId else { return }
                _ = await imageLoader?.loadImage(
                    url: nil, localPath: dto.filePath, maxPixelSize: ZoomableReaderPageView.decodePixelLimit
                )
            }
        }
    }

    private func prefetchOnlinePages(_ indices: [Int], for page: Int, sessionID: String) async {
        guard !Task.isCancelled, session?.sessionId == sessionID, session?.source == "online",
              page == currentPage, !indices.isEmpty else { return }
        _ = try? await client.prefetchReaderPages(sessionId: sessionID, pageIndices: indices)
    }

    @discardableResult
    private func loadPage(
        _ index: Int,
        forceRefresh: Bool = false,
        requestTranslation: Bool? = nil,
        requestSuperResolution: Bool? = nil,
        retranslate: Bool = false
    ) async -> Bool {
        guard let sessionId = session?.sessionId, index >= 0, index < totalPages else { return false }
        // `preferTranslation` only drives the AI progress label while a batch is in
        // flight. A page load outside the batch must not silently start translating
        // every page that appears (it would queue behind the batch on Dart's
        // serialized translation tail and translate non-target pages).
        let useTranslation = requestTranslation ?? false
        let useSuperRes = requestSuperResolution ?? preferSuperResolution
        while let existing = inFlightPages[index] {
            guard forceRefresh || useTranslation || useSuperRes else { return false }
            _ = try? await existing.value
            await Task.yield()
            guard !Task.isCancelled, session?.sessionId == sessionId else { return false }
        }
        let previous = pageStates[index]
        if case .loaded(let existing) = previous,
           ReaderPageLoadPolicy.shouldReuseLoaded(
               fileExists: FileManager.default.fileExists(atPath: existing.filePath),
               isTranslated: existing.isTranslated,
               isSuperResolved: existing.isSuperResolved,
               forceRefresh: forceRefresh,
               useTranslation: useTranslation,
               useSuperRes: useSuperRes,
               retranslate: retranslate
           ) {
            return true
        }
        if previous?.loadedFilePath == nil { pageStates[index] = .loading }
        let revision = translationRevision
        let task = Task {
            try await client.getReaderPageImage(
                sessionId: sessionId,
                pageIndex: index,
                preferSuperResolution: useSuperRes,
                preferTranslation: useTranslation,
                forceRefresh: forceRefresh
            )
        }
        let generation = UUID()
        pageLoadGeneration[index] = generation
        inFlightPages[index] = task
        defer {
            if pageLoadGeneration[index] == generation {
                pageLoadGeneration[index] = nil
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
                    _ = await loadPage(index, requestTranslation: true, requestSuperResolution: useSuperRes, retranslate: true)
                }
                return false
            }
            if useTranslation, case .loaded(let existing) = previous, existing.isTranslated, !dto.isTranslated {
                dto = ReaderPageTranslationMerge.merged(dto, preserving: existing)
            }
            if !useTranslation, case .loaded(let existing) = previous,
               existing.isTranslated, dto.filePath == existing.filePath {
                return true
            }
            guard !dto.filePath.isEmpty, FileManager.default.fileExists(atPath: dto.filePath) else {
                pageStates[index] = .failed(client.t("statusFailed"))
                return false
            }
            pageStates[index] = .loaded(dto)
            if let code = dto.translationError {
                client.showLocalToast(client.t(JHL10n.translationStatusKey(code)))
            }
            return !useTranslation || (dto.isTranslated && dto.translationError == nil)
        } catch {
            guard !Task.isCancelled, session?.sessionId == sessionId else { return false }
            let message: String
            if case NativeBridgeError.remoteError(let code, _) = error,
               code == "LAN_PAGE_UNAVAILABLE" {
                message = client.t("lanReaderUnavailable")
            } else {
                message = useTranslation ? client.t("translationFailed") : error.localizedDescription
            }
            if previous?.loadedFilePath == nil { pageStates[index] = .failed(message) }
            else { client.showLocalToast(message) }
            return false
        }
    }

    private func handleTranslateButtonTap() {
        reconcileContinuousCurrentPage()
        let visiblePages = currentVisibleActionPages
        guard !visiblePages.isEmpty else { return }

        let allTranslated = visiblePages.allSatisfy { page in
            if case .loaded(let dto) = pageStates[page] {
                return dto.isTranslated
            }
            return false
        }
        // If visible page(s) already have translations, toggle overlay visibility in-place without re-fetching.
        if allTranslated {
            showTranslationOverlay.toggle()
            client.showLocalToast(
                showTranslationOverlay ? client.t("translationShown") : client.t("translationHidden")
            )
            return
        }

        showTranslationOverlay = true
        let targets = ReaderVisiblePageResolver.translationTargets(
            visiblePages: visiblePages,
            totalPages: totalPages,
            batchCount: max(1, translateBatchCount)
        )
        startBatchTranslation(targets: targets)
    }

    private func startBatchTranslation(targets: [Int], retranslate: Bool = false) {
        guard batchTranslateTask == nil, let sessionId = session?.sessionId, !targets.isEmpty else { return }

        let batchID = UUID()
        translationBatchID = batchID
        preferTranslation = true
        batchTranslateTask = Task {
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

    private func retranslateAfterImageSettingsChange() {
        var targets: [Int] = []
        var seen: Set<Int> = []
        for page in currentVisibleActionPages where seen.insert(page).inserted {
            if case .loaded(let dto) = pageStates[page], dto.isTranslated {
                targets.append(page)
            }
        }
        for page in pageStates.keys.sorted() where seen.insert(page).inserted {
            if case .loaded(let dto) = pageStates[page], dto.isTranslated {
                targets.append(page)
            }
        }
        for page in translatingPages.sorted() where seen.insert(page).inserted {
            targets.append(page)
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

    private func enhanceVisiblePagesInPlace() {
        let visible = currentVisibleActionPages
        Task {
            for idx in visible {
                let wasTranslated: Bool = {
                    if case .loaded(let dto) = pageStates[idx] { return dto.isTranslated }
                    return translatingPages.contains(idx)
                }()
                await loadPage(
                    idx,
                    forceRefresh: false,
                    requestTranslation: wasTranslated,
                    requestSuperResolution: true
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

    private func saveImageToPhotos(filePath: String) {
        #if canImport(UIKit)
        if let image = UIImage(contentsOfFile: filePath) {
            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
            client.showLocalToast(client.t("savedImageToPhotos"))
        } else {
            client.showLocalToast(client.t("saveImageFailed"))
        }
        #elseif canImport(AppKit)
        let sourceURL = URL(fileURLWithPath: filePath)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = sourceURL.lastPathComponent
        panel.canCreateDirectories = true
        Task { @MainActor in
            if let settings = try? await client.getDetailedSettingsSection("download"),
               let path = settings.values["singleImageSavePath"]?.stringValue {
                panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
            }
            if panel.runModal() == .OK, let destURL = panel.url {
                do {
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        try FileManager.default.removeItem(at: destURL)
                    }
                    try FileManager.default.copyItem(at: sourceURL, to: destURL)
                    client.showLocalToast(client.t("savedImageToPhotos"))
                } catch {
                    client.showLocalToast("\(client.t("saveImageFailed")): \(error.localizedDescription)")
                }
            }
        }
        #endif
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
            }
            applyPageTurn(forward: delta > 0) {
                currentPage = target
                sliderValue = Double(target)
            }
        }
    }

    private func applyPageTurn(forward: Bool, _ update: () -> Void) {
        pageTurnForward = activeMode.isRTL ? !forward : forward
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

    private func toggleSpreadZoom(_ page: Int) {
        guard doubleTapZoomEnabled else { return }
        let current = pageTransforms[page] ?? ReaderPageTransform()
        withAnimation(.spring(duration: 0.25)) {
            pageTransforms[page] = current.scale > ReaderPageTurnGuard.zoomedScale
                ? ReaderPageTransform()
                : ReaderPageTransform(scale: min(5, max(1.5, doubleTapZoomScale)))
        }
    }

    private func closeAndDismiss() {
        stopAutoTurn()
        batchTranslateTask?.cancel()
        batchTranslateTask = nil
        onDismiss()
    }
}

private struct ScrollGeometrySnapshot: Equatable, Sendable {
    let contentOffset: CGPoint
    let contentSize: CGSize
    let containerSize: CGSize
    let contentInsets: EdgeInsets
}

@MainActor
private final class ContinuousScrollTracker {
    var frames: [Int: CGRect] = [:]
    var geometry: ScrollGeometrySnapshot?
    var publishedVisiblePages: [Int] = []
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

#if os(macOS)
@available(macOS 26.0, *)
private struct ReaderInputMonitor: NSViewRepresentable {
    let reloadBindings: [String]
    let keyboardFocused: Bool
    let reload: (CGPoint, CGSize, Bool) -> Void
    let zoom: (CGFloat, CGPoint, CGSize) -> Void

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
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            switch event.type {
            case .scrollWheel where overReader && !modifiers.intersection([.command, .control]).isEmpty && event.scrollingDeltaY != 0:
                zoom(exp(event.scrollingDeltaY * 0.008), location, viewSize)
                return true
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
