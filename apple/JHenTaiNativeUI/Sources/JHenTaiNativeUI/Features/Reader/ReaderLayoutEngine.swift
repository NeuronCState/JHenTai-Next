import CoreGraphics
import Foundation

/// Reading modes supported by the native SwiftUI Reader.
public enum ReaderMode: String, Sendable, CaseIterable, Identifiable, Equatable {
    case horizontalLTR
    case horizontalRTL
    case horizontalContinuousLTR
    case horizontalContinuousRTL
    case vertical
    case doublePageLTR
    case doublePageRTL

    /// User-selectable reading modes (dual-page modes have been removed).
    public static let selectableCases: [ReaderMode] = [
        .horizontalLTR,
        .horizontalRTL,
        .horizontalContinuousLTR,
        .horizontalContinuousRTL,
        .vertical,
    ]

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .horizontalLTR: return "Left to Right"
        case .horizontalRTL: return "Right to Left (Manga)"
        case .horizontalContinuousLTR: return "Left to Right (Continuous)"
        case .horizontalContinuousRTL: return "Right to Left (Continuous)"
        case .vertical: return "Vertical Continuous"
        case .doublePageLTR: return "Double Page (LTR)"
        case .doublePageRTL: return "Double Page (RTL)"
        }
    }

    public var systemImage: String {
        switch self {
        case .horizontalLTR: return "arrow.right.square"
        case .horizontalRTL: return "arrow.left.square"
        case .horizontalContinuousLTR: return "arrow.right.to.line"
        case .horizontalContinuousRTL: return "arrow.left.to.line"
        case .vertical: return "arrow.down.square"
        case .doublePageLTR: return "book.pages"
        case .doublePageRTL: return "book.pages.fill"
        }
    }

    public var isRTL: Bool {
        self == .horizontalRTL || self == .horizontalContinuousRTL || self == .doublePageRTL
    }

    public var isDoublePage: Bool {
        self == .doublePageLTR || self == .doublePageRTL
    }

    public var isSinglePageHorizontal: Bool {
        self == .horizontalLTR || self == .horizontalRTL
    }

    public var isHorizontalContinuous: Bool {
        self == .horizontalContinuousLTR || self == .horizontalContinuousRTL
    }

    /// Maps native `ReaderMode` back to Dart's `ReadDirection` enum name for persistence.
    public var dartReadDirection: String {
        switch self {
        case .horizontalLTR: return "left2rightSinglePage"
        case .horizontalRTL: return "right2leftSinglePage"
        case .horizontalContinuousLTR: return "left2rightList"
        case .horizontalContinuousRTL: return "right2leftList"
        case .vertical: return "top2bottomList"
        case .doublePageLTR: return "left2rightDoubleColumn"
        case .doublePageRTL: return "right2leftDoubleColumn"
        }
    }

    /// Maps Dart's `ReadDirection` enum name to a native `ReaderMode`.
    public static func from(readDirection: String) -> ReaderMode {
        let lower = readDirection.lowercased()
        if lower.contains("top2bottom") || lower.contains("vertical") {
            return .vertical
        }
        if lower.contains("list") || lower.contains("continuous") {
            return lower.contains("right2left") ? .horizontalContinuousRTL : .horizontalContinuousLTR
        }
        if lower.contains("double") {
            return lower.contains("right2left") ? .horizontalRTL : .horizontalLTR
        }
        if lower.contains("right2left") {
            return .horizontalRTL
        }
        return .horizontalLTR
    }

    /// Dual-page mode has been removed; normalize any legacy double-page mode to single-page.
    public func effectiveMode(for duo: DuoLayoutMetrics, smartAutoSpread: Bool) -> ReaderMode {
        switch self {
        case .doublePageLTR: return .horizontalLTR
        case .doublePageRTL: return .horizontalRTL
        case .horizontalLTR, .horizontalRTL, .vertical, .horizontalContinuousLTR, .horizontalContinuousRTL:
            return self
        }
    }
}

/// Pure helper computing double-page spreads and page-to-spread indices.
public enum ReaderSpreadLayout {
    /// Returns ordered spreads (each spread holds 1 or 2 zero-based page indices).
    /// For RTL spreads, pages inside a pair are ordered `[rightPage, leftPage]` visually
    /// as `[higherIndex, lowerIndex]` so reading flows right-to-left.
    public static func computeSpreads(
        totalPages: Int,
        displayFirstPageAlone: Bool,
        isRTL: Bool
    ) -> [[Int]] {
        guard totalPages > 0 else { return [] }
        var spreads: [[Int]] = []
        var cursor = 0

        if displayFirstPageAlone {
            spreads.append([0])
            cursor = 1
        }

        while cursor < totalPages {
            if cursor + 1 < totalPages {
                if isRTL {
                    spreads.append([cursor + 1, cursor])
                } else {
                    spreads.append([cursor, cursor + 1])
                }
                cursor += 2
            } else {
                spreads.append([cursor])
                cursor += 1
            }
        }
        return spreads
    }

    /// Finds the spread index containing `pageIndex`.
    public static func spreadIndex(forPage pageIndex: Int, in spreads: [[Int]]) -> Int {
        guard !spreads.isEmpty else { return 0 }
        if let idx = spreads.firstIndex(where: { $0.contains(pageIndex) }) {
            return idx
        }
        return max(0, min(spreads.count - 1, pageIndex / 2))
    }

    /// Double-page progress, bookmarks, and the title all use the spread's lead
    /// (lowest page index). Jumping to either page of a pair lands on that lead.
    public static func normalizedLeadPage(
        pageIndex: Int,
        totalPages: Int,
        displayFirstPageAlone: Bool,
        isRTL: Bool
    ) -> Int {
        guard totalPages > 0 else { return 0 }
        let clamped = max(0, min(totalPages - 1, pageIndex))
        let spreads = computeSpreads(
            totalPages: totalPages,
            displayFirstPageAlone: displayFirstPageAlone,
            isRTL: isRTL
        )
        let index = spreadIndex(forPage: clamped, in: spreads)
        return spreads[index].min() ?? clamped
    }
}

/// Blocks paging when any visible page is zoomed past the resting scale.
public enum ReaderPageTurnGuard {
    public static let zoomedScale: CGFloat = 1.05

    public static func shouldBlockPageTurn(visibleScales: [CGFloat]) -> Bool {
        visibleScales.contains { $0 > zoomedScale }
    }
}

/// Hit-tests a spread from a pointer x in the canvas that lays those pages out.
public enum ReaderSpreadHitTesting {
    /// `placesFirstItemOnRight` is true when the HStack's layout direction puts
    /// `hstackOrder[0]` on the trailing (right) edge.
    public static func leftToRightPages(hstackOrder: [Int], placesFirstItemOnRight: Bool) -> [Int] {
        placesFirstItemOnRight ? Array(hstackOrder.reversed()) : hstackOrder
    }

    /// Visual left-to-right page order for a paged spread surface.
    ///
    /// On iOS every paged spread is wrapped in
    /// `.environment(\.layoutDirection, .leftToRight)` (both the `TabView` page and the
    /// manual-swipe branch), so the HStack order is already the visual order. On macOS the
    /// HStack follows the ambient layout direction.
    public static func visualPages(
        hstackOrder: [Int],
        forcedLeftToRight: Bool,
        ambientIsRightToLeft: Bool
    ) -> [Int] {
        if forcedLeftToRight { return hstackOrder }
        return ambientIsRightToLeft ? Array(hstackOrder.reversed()) : hstackOrder
    }

    public static func pageIndex(x: CGFloat, width: CGFloat, pagesLeftToRight: [Int]) -> Int? {
        guard !pagesLeftToRight.isEmpty, width > 0, x.isFinite else { return nil }
        if pagesLeftToRight.count == 1 { return pagesLeftToRight[0] }
        let fraction = min(max(0, x / width), 0.999)
        let slot = min(pagesLeftToRight.count - 1, Int(fraction * CGFloat(pagesLeftToRight.count)))
        return pagesLeftToRight[slot]
    }
}

/// Whether `loadPage` may reuse an already-loaded page without requesting it again.
public enum ReaderPageLoadPolicy {
    /// `retranslate` is a deliberate re-request after the image-translation
    /// configuration changed, so an existing translation must not short-circuit it.
    public static func shouldReuseLoaded(
        fileExists: Bool,
        isTranslated: Bool,
        isSuperResolved: Bool,
        forceRefresh: Bool,
        useTranslation: Bool,
        useSuperRes: Bool,
        retranslate: Bool = false,
        discardSuperResolution: Bool = false
    ) -> Bool {
        guard !forceRefresh, !retranslate, fileExists else { return false }
        if discardSuperResolution && isSuperResolved { return false }
        return (!useTranslation || isTranslated) && (!useSuperRes || isSuperResolved)
    }
}

/// Auto-turn advance decision: the last spread may contain two pages (or the last
/// page may already be the lead of a two-page spread), so a raw `currentPage + 1`
/// check would keep looping forever without moving.
public enum ReaderAutoTurnAdvance {
    public static func hasForwardTarget(
        pageIndex: Int,
        totalPages: Int,
        mode: ReaderMode,
        displayFirstPageAlone: Bool
    ) -> Bool {
        guard totalPages > 1 else { return false }
        if mode.isDoublePage {
            let spreads = ReaderSpreadLayout.computeSpreads(
                totalPages: totalPages,
                displayFirstPageAlone: displayFirstPageAlone,
                isRTL: mode.isRTL
            )
            guard !spreads.isEmpty else { return false }
            let index = ReaderSpreadLayout.spreadIndex(forPage: pageIndex, in: spreads)
            return index < spreads.count - 1
        }
        return pageIndex + 1 < totalPages
    }
}

/// Decides which read-setting writes are real user edits versus display normalization.
public enum ReaderReadSettingWriteback {
    public static func isFitWidthDirection(_ readDirection: String) -> Bool {
        readDirection.lowercased().contains("fitwidth")
    }

    /// FitWidth directions have no native round-trip. Persisting the single-page
    /// mode they display as would overwrite the stored FitWidth value.
    public static func shouldPersistReadDirection(stored: String?, candidate: String) -> Bool {
        guard let stored, isFitWidthDirection(stored) else { return true }
        let downgraded = ReaderMode.from(readDirection: stored).dartReadDirection
        if candidate == downgraded, candidate != stored { return false }
        return true
    }

    /// A stepper clamped to `displayMin` must not be written back when the stored
    /// interval was below that minimum (Flutter allows 0.5s).
    public static func shouldPersistAutoModeInterval(
        stored: Double?,
        candidate: Double,
        displayMin: Double = 1.0,
        displayMax: Double = 15.0
    ) -> Bool {
        guard let stored else { return true }
        let displayed = min(displayMax, max(displayMin, stored))
        if abs(candidate - displayed) < 0.001, abs(stored - displayed) > 0.001 {
            return false
        }
        return true
    }
}

/// Keeps translation metadata when a super-resolution refetch returns an untranslated DTO.
public enum ReaderPageTranslationMerge {
    /// Overlay blocks are normalized to the page, so they fit any resolution of
    /// it. A repaired image is tied to the pixels it was made from.
    public static func canReuseOnOtherImage(_ page: ReaderPageImageDTO) -> Bool {
        page.isTranslated && page.translatedImagePath == nil && !(page.translatedBlocks ?? []).isEmpty
    }

    public static func merged(_ incoming: ReaderPageImageDTO, preserving existing: ReaderPageImageDTO?) -> ReaderPageImageDTO {
        guard let existing, existing.isTranslated, !incoming.isTranslated else { return incoming }
        return ReaderPageImageDTO(
            pageIndex: incoming.pageIndex,
            filePath: incoming.filePath,
            width: incoming.width,
            height: incoming.height,
            imageWidth: incoming.imageWidth,
            imageHeight: incoming.imageHeight,
            imageUrl: incoming.imageUrl,
            isSuperResolved: incoming.isSuperResolved,
            isTranslated: true,
            source: incoming.source,
            mimeType: incoming.mimeType,
            translatedBlocks: existing.translatedBlocks,
            // Keep the new failure (if any) so the caller can toast it and report
            // failure instead of showing a stale translation as a success.
            translationError: incoming.translationError ?? existing.translationError,
            translatedImagePath: existing.translatedImagePath,
            translationImageEmbedded: existing.translationImageEmbedded,
            ocrText: existing.ocrText,
            superResolutionError: incoming.superResolutionError,
            imageBase64: incoming.imageBase64,
            translatedImageBase64: existing.translatedImageBase64
        )
    }
}

/// Tap-zone action resolved from a normalized horizontal tap position (`0.0 ... 1.0`).
public enum ReaderTapZone: Sendable, Equatable {
    case previous
    case toggleHUD
    case next

    public static func resolve(
        normalizedX: CGFloat,
        mode: ReaderMode,
        enableTappingToTurnPage: Bool = true,
        reverseTurnPageDirection: Bool = false
    ) -> ReaderTapZone {
        guard enableTappingToTurnPage else {
            return .toggleHUD
        }
        let base: ReaderTapZone
        if normalizedX < 0.30 {
            base = mode.isRTL ? .next : .previous
        } else if normalizedX > 0.70 {
            base = mode.isRTL ? .previous : .next
        } else {
            return .toggleHUD
        }
        if reverseTurnPageDirection {
            return base == .next ? .previous : .next
        }
        return base
    }
}

/// Shared validation used by bookmark buttons, thumbnail jumps, and tests.
public enum ReaderBookmarkNavigation {
    public static func targetPage(_ index: Int, totalPages: Int) -> Int? {
        guard index >= 0, index < totalPages else { return nil }
        return index
    }

    public static func normalizedProgress(for page: Int, totalPages: Int) -> CGFloat {
        guard totalPages > 1 else { return 0 }
        let last = totalPages - 1
        return CGFloat(min(max(0, page), last)) / CGFloat(last)
    }

    public static func sortedPages(_ pages: Set<Int>, totalPages: Int) -> [Int] {
        pages.filter { targetPage($0, totalPages: totalPages) != nil }.sorted()
    }
}

extension ReaderBookmarkNavigation {
    static func forwardPrefetchPages(after page: Int, totalPages: Int) -> [Int] {
        guard page >= 0, page < totalPages - 1 else { return [] }
        let count = min(3, totalPages - page - 1)
        return Array((page + 1)..<(page + 1 + count))
    }

    /// `page` first, then its neighbours in both directions: +1, -1, +2, -2, ...
    static func outwardPages(around page: Int, totalPages: Int, radius: Int) -> [Int] {
        guard page >= 0, page < totalPages else { return [] }
        var pages = [page]
        for distance in 1...max(1, radius) {
            if page + distance < totalPages { pages.append(page + distance) }
            if page - distance >= 0 { pages.append(page - distance) }
        }
        return pages
    }

    /// The next previews to ask the LAN device for: a few at a time next to the
    /// page being read, so a jump takes effect quickly, and more once it is far.
    static func nextLanThumbnails(around page: Int, totalPages: Int, skipping: (Int) -> Bool) -> [Int] {
        let missing = outwardPages(around: page, totalPages: totalPages, radius: 100).filter { !skipping($0) }
        guard let nearest = missing.first else { return [] }
        return Array(missing.prefix(abs(nearest - page) <= 8 ? 4 : 10))
    }
}

/// Resolves which pages are visible in the active reader canvas and which pages
/// toolbar actions (progress display, bookmark, translation) should target.
public enum ReaderVisiblePageResolver {
    /// Returns overlapping page indices sorted by index using frames in viewport coordinates.
    public static func visiblePages(
        frames: [Int: CGRect],
        viewportLength: CGFloat,
        isVertical: Bool,
        viewportOrigin: CGFloat = 0
    ) -> [Int] {
        let length = max(1, viewportLength)
        let start = viewportOrigin
        let end = start + length

        let overlapping: [Int] = frames.compactMap { page, rect in
            let minEdge = isVertical ? rect.minY : rect.minX
            let maxEdge = isVertical ? rect.maxY : rect.maxX
            let overlap = min(end, maxEdge) - max(start, minEdge)
            return overlap > 1 ? page : nil
        }
        return overlapping.sorted()
    }

    /// Resolves the dominant (active/current) page in a continuous scroll viewport.
    public static func dominantPage(
        frames: [Int: CGRect],
        viewportLength: CGFloat,
        isVertical: Bool,
        isAtStart: Bool = false,
        isAtEnd: Bool = false,
        viewportOrigin: CGFloat = 0,
        totalPages: Int? = nil
    ) -> Int? {
        let length = max(1, viewportLength)
        let start = viewportOrigin
        let end = start + length
        let midpoint = start + length / 2

        let overlapping: [(page: Int, minEdge: CGFloat, maxEdge: CGFloat, overlap: CGFloat, centerDistance: CGFloat)] = frames.compactMap { page, rect in
            let minEdge = isVertical ? rect.minY : rect.minX
            let maxEdge = isVertical ? rect.maxY : rect.maxX
            let overlap = min(end, maxEdge) - max(start, minEdge)
            guard overlap > 0 else { return nil }
            let itemMid = (minEdge + maxEdge) / 2
            return (page: page, minEdge: minEdge, maxEdge: maxEdge, overlap: overlap, centerDistance: abs(itemMid - midpoint))
        }

        guard !overlapping.isEmpty else { return nil }

        // Flutter `continuousListReadIndex`: a short final page that is fully on
        // screen is the read position even when a taller previous page still
        // covers the midpoint and the scroll view has not reached the absolute end.
        if let totalPages, totalPages > 0, let lastRect = frames[totalPages - 1] {
            let minEdge = isVertical ? lastRect.minY : lastRect.minX
            let maxEdge = isVertical ? lastRect.maxY : lastRect.maxX
            let tolerance: CGFloat = 1
            if minEdge >= start - tolerance, maxEdge <= end + tolerance {
                return totalPages - 1
            }
        }

        if isAtStart, let first = overlapping.min(by: { $0.page < $1.page }) {
            return first.page
        }
        if isAtEnd, let last = overlapping.max(by: { $0.page < $1.page }) {
            return last.page
        }

        return overlapping.max { lhs, rhs in
            let lhsCoversCenter = lhs.minEdge <= midpoint && lhs.maxEdge >= midpoint
            let rhsCoversCenter = rhs.minEdge <= midpoint && rhs.maxEdge >= midpoint
            if lhsCoversCenter != rhsCoversCenter {
                return !lhsCoversCenter && rhsCoversCenter
            }
            if abs(lhs.overlap - rhs.overlap) > 1 {
                return lhs.overlap < rhs.overlap
            }
            if abs(lhs.centerDistance - rhs.centerDistance) > 1 {
                return lhs.centerDistance > rhs.centerDistance
            }
            return lhs.page > rhs.page
        }?.page
    }

    /// Resolves the ordered list of currently visible pages for the active mode.
    public static func visiblePages(
        currentPage: Int,
        mode: ReaderMode,
        totalPages: Int,
        displayFirstPageAlone: Bool,
        continuousFrames: [Int: CGRect] = [:],
        viewportLength: CGFloat = 0
    ) -> [Int] {
        guard totalPages > 0 else { return [] }
        let clampedCurrent = max(0, min(totalPages - 1, currentPage))

        if mode.isDoublePage {
            let spreads = ReaderSpreadLayout.computeSpreads(
                totalPages: totalPages,
                displayFirstPageAlone: displayFirstPageAlone,
                isRTL: mode.isRTL
            )
            let spreadIndex = ReaderSpreadLayout.spreadIndex(forPage: clampedCurrent, in: spreads)
            if spreads.indices.contains(spreadIndex) {
                return spreads[spreadIndex].sorted()
            }
        }

        if (mode == .vertical || mode.isHorizontalContinuous), viewportLength > 0, !continuousFrames.isEmpty {
            let visible = visiblePages(
                frames: continuousFrames,
                viewportLength: viewportLength,
                isVertical: mode == .vertical
            )
            if !visible.isEmpty {
                return visible
            }
        }

        return [clampedCurrent]
    }

    /// Builds ordered translation target page indices starting with `visiblePages`
    /// and expanding forward up to `batchCount` total pages from the highest visible page.
    ///
    /// When `alreadyTranslated` is provided, pages within the target window that
    /// are already translated are skipped and subtracted from the remaining budget
    /// (e.g. if pages 1–5 are translated and the user triggers at page 4 with
    /// `batchCount = 5`, it skips pages 4–5 and returns pages 6–8).
    public static func translationTargets(
        visiblePages: [Int],
        totalPages: Int,
        batchCount: Int,
        alreadyTranslated: Set<Int> = []
    ) -> [Int] {
        guard totalPages > 0 else { return [] }
        var seen: Set<Int> = []
        var window: [Int] = []

        for page in visiblePages where page >= 0 && page < totalPages {
            if seen.insert(page).inserted {
                window.append(page)
            }
        }
        guard !window.isEmpty else { return [] }

        let targetTotal = max(window.count, max(1, batchCount))
        if let anchor = window.max() {
            var next = anchor + 1
            while window.count < targetTotal && next < totalPages {
                if seen.insert(next).inserted {
                    window.append(next)
                }
                next += 1
            }
        }
        if alreadyTranslated.isEmpty {
            return window
        }
        return window.filter { !alreadyTranslated.contains($0) }
    }
}

/// Preserves the active page and relative reading position across viewport
/// resizes and device rotations in continuous scroll readers.
public struct ReaderContinuousResizeAnchor: Equatable, Sendable {
    public let pageIndex: Int
    /// Fraction of the anchored page scrolled past the leading edge (`0 ... 0.95`)
    /// when the page started at or before the leading edge.
    public let leadingFraction: CGFloat?
    /// Leading edge of the anchored page as a fraction of the viewport length
    /// (`0 ... 0.95`) when the page started after the leading edge.
    public let viewportFraction: CGFloat?
    public let isAtStart: Bool
    public let isAtEnd: Bool

    public init(
        pageIndex: Int,
        leadingFraction: CGFloat? = nil,
        viewportFraction: CGFloat? = nil,
        isAtStart: Bool = false,
        isAtEnd: Bool = false
    ) {
        self.pageIndex = pageIndex
        self.leadingFraction = leadingFraction
        self.viewportFraction = viewportFraction
        self.isAtStart = isAtStart
        self.isAtEnd = isAtEnd
    }

    public static func sizeChanged(from oldSize: CGSize, to newSize: CGSize, tolerance: CGFloat = 1.0) -> Bool {
        guard oldSize.width > 1, oldSize.height > 1, newSize.width > 1, newSize.height > 1 else {
            return false
        }
        return abs(newSize.width - oldSize.width) > tolerance
            || abs(newSize.height - oldSize.height) > tolerance
    }

    /// True when an item-size change came from the viewport resizing rather than
    /// an individual page image resolving its aspect ratio.
    public static func shouldSkipSingleItemCompensation(
        isViewportResizing: Bool,
        previousCrossAxisLength: CGFloat?,
        currentCrossAxisLength: CGFloat,
        expectedViewportCrossAxisLength: CGFloat,
        tolerance: CGFloat = 1.5
    ) -> Bool {
        if isViewportResizing { return true }
        if let previousCrossAxisLength,
           abs(currentCrossAxisLength - previousCrossAxisLength) > tolerance {
            return true
        }
        if expectedViewportCrossAxisLength > 1,
           abs(currentCrossAxisLength - expectedViewportCrossAxisLength) > tolerance {
            return true
        }
        return false
    }

    public static func capture(
        pageIndex: Int,
        frame: CGRect?,
        viewportLength: CGFloat,
        isVertical: Bool,
        isAtStart: Bool,
        isAtEnd: Bool
    ) -> ReaderContinuousResizeAnchor {
        if isAtStart {
            return ReaderContinuousResizeAnchor(pageIndex: pageIndex, isAtStart: true)
        }
        if isAtEnd {
            return ReaderContinuousResizeAnchor(pageIndex: pageIndex, isAtEnd: true)
        }
        guard let frame, viewportLength > 1 else {
            return ReaderContinuousResizeAnchor(pageIndex: pageIndex, leadingFraction: 0)
        }
        let minEdge = isVertical ? frame.minY : frame.minX
        let itemLength = isVertical ? frame.height : frame.width
        guard itemLength > 1 else {
            return ReaderContinuousResizeAnchor(pageIndex: pageIndex, leadingFraction: 0)
        }
        if minEdge <= 0 {
            let fraction = min(0.95, max(0, -minEdge / itemLength))
            return ReaderContinuousResizeAnchor(pageIndex: pageIndex, leadingFraction: fraction)
        }
        let fraction = min(0.95, max(0, minEdge / viewportLength))
        return ReaderContinuousResizeAnchor(pageIndex: pageIndex, viewportFraction: fraction)
    }

    /// Computes the clamped primary-axis scroll offset that keeps the anchored
    /// page at the same relative position after a viewport resize.
    /// Returns `nil` when no adjustment is needed or the delta is within tolerance.
    public func targetOffset(
        currentOffset: CGFloat,
        contentLength: CGFloat,
        viewportLength: CGFloat,
        leadingInset: CGFloat = 0,
        trailingInset: CGFloat = 0,
        itemFrame: CGRect,
        isVertical: Bool,
        tolerance: CGFloat = 2.0
    ) -> CGFloat? {
        guard viewportLength > 1 else { return nil }
        let minOffset = -leadingInset
        let maxOffset = max(minOffset, contentLength + trailingInset - viewportLength)

        let rawTarget: CGFloat
        if isAtStart {
            rawTarget = minOffset
        } else if isAtEnd {
            rawTarget = maxOffset
        } else {
            let currentMinEdge = isVertical ? itemFrame.minY : itemFrame.minX
            let itemLength = isVertical ? itemFrame.height : itemFrame.width
            let desiredMinEdge: CGFloat
            if let leadingFraction {
                desiredMinEdge = -leadingFraction * itemLength
            } else if let viewportFraction {
                desiredMinEdge = viewportFraction * viewportLength
            } else {
                desiredMinEdge = 0
            }
            rawTarget = currentOffset + (currentMinEdge - desiredMinEdge)
        }

        let clamped = min(maxOffset, max(minOffset, rawTarget))
        return abs(clamped - currentOffset) > tolerance ? clamped : nil
    }
}

/// Decides which pages continuous translation still tries, and when to stop.
struct ReaderTranslationAttempts: Equatable {
    enum Verdict: Equatable {
        case proceed
        /// No engine can translate; every other page would fail as well.
        case setupRequired
        case repeatedFailure
    }

    static let maxAttempts = 3
    static let maxConsecutiveFailures = 3
    static let setupErrors: Set<String> = [
        "OCR_NOT_CONFIGURED", "OCR_UNSUPPORTED_PLATFORM", "TRANSLATOR_NOT_CONFIGURED",
        "API_CONFIGURATION_REQUIRED", "HOST_TRANSLATION_NOT_READY", "ENGINE_NOT_READY",
        "TRANSLATION_UNAVAILABLE", "TRANSLATION_NOT_INSTALLED", "UNSUPPORTED_COMBINATION",
    ]

    private var attempts: [Int: Int] = [:]
    private var consecutiveFailures = 0

    /// Pages which are not tried again.
    var settledPages: Set<Int> {
        Set(attempts.filter { $0.value >= Self.maxAttempts }.keys)
    }

    /// `error` is nil when the page image itself could not be loaded.
    mutating func record(page: Int, translated: Bool, error: String?) -> Verdict {
        if translated {
            attempts[page] = nil
            consecutiveFailures = 0
            return .proceed
        }
        switch error {
        case "NO_TEXT":
            attempts[page] = Self.maxAttempts
            consecutiveFailures = 0
            return .proceed
        case "CANCELED", "OCR_CANCELLED":
            attempts[page, default: 0] += 1
            return .proceed
        case .some(let code) where Self.setupErrors.contains(code):
            return .setupRequired
        case nil:
            attempts[page, default: 0] += 1
            if attempts[page, default: 0] < Self.maxAttempts { return .proceed }
        default:
            attempts[page] = Self.maxAttempts
        }
        consecutiveFailures += 1
        return consecutiveFailures >= Self.maxConsecutiveFailures ? .repeatedFailure : .proceed
    }
}

/// Uses the same inputs for background decoding and the visible thumbnail.
struct ReaderThumbnailSource: Equatable {
    let url: String?
    let localPath: String?
    let spriteCropRect: CGRect?
    static let maxPixelSize = 220
    static let detailPixelSize = 360

    var isAvailable: Bool { localPath?.isEmpty == false || url?.isEmpty == false }

    init(loadedFilePath: String?, entry: ReaderThumbnailDTO?, fallback: ThumbnailDTO?) {
        localPath = loadedFilePath ?? entry?.localPath
        let thumb = localPath == nil ? entry?.thumbnail ?? fallback : nil
        url = thumb?.thumbUrl
        if let thumb, !thumb.isLarge, let offset = thumb.offset,
           let width = thumb.thumbWidth, let height = thumb.thumbHeight, width > 0, height > 0 {
            spriteCropRect = CGRect(x: offset, y: 0, width: width, height: height)
        } else {
            spriteCropRect = nil
        }
    }
}
