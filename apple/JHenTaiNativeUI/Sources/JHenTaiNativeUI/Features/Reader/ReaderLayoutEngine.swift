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
            return lower.contains("right2left") ? .doublePageRTL : .doublePageLTR
        }
        if lower.contains("right2left") {
            return .horizontalRTL
        }
        return .horizontalLTR
    }

    /// Smart automatic spread upgrade when running on iPhone Duo unfolded, iPadOS, or macOS.
    public func effectiveMode(for duo: DuoLayoutMetrics, smartAutoSpread: Bool) -> ReaderMode {
        guard smartAutoSpread else { return self }
        let isWide = duo.layoutMode == .duoSplit || duo.layoutMode == .regularSplit
        guard isWide else { return self }
        switch self {
        case .horizontalLTR: return .doublePageLTR
        case .horizontalRTL: return .doublePageRTL
        case .vertical, .horizontalContinuousLTR, .horizontalContinuousRTL, .doublePageLTR, .doublePageRTL:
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
}

/// Uses the same inputs for background decoding and the visible thumbnail.
struct ReaderThumbnailSource: Equatable {
    let url: String?
    let localPath: String?
    let spriteCropRect: CGRect?
    static let maxPixelSize = 220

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
