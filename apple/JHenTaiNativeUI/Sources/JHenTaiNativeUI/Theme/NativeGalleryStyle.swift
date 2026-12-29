import Foundation

/// Raw values and routes match Dart's StyleSetting so both UIs share preferences.
public enum NativeGalleryListMode: String, CaseIterable, Identifiable, Sendable {
    case flat, flatWithoutTags, listWithTags, listWithoutTags
    case waterfallFlowBig, waterfallFlowMedium, waterfallFlowSmall
    case timeline

    public static func availableModes(for source: GallerySource) -> [NativeGalleryListMode] {
        let base: [NativeGalleryListMode] = [
            .flat, .flatWithoutTags, .listWithTags, .listWithoutTags,
            .waterfallFlowBig, .waterfallFlowMedium, .waterfallFlowSmall,
        ]
        if source == .history {
            return [.timeline] + base
        }
        return base
    }

    public var id: String { rawValue }
    public var isList: Bool {
        switch self {
        case .flat, .flatWithoutTags, .listWithTags, .listWithoutTags: return true
        default: return false
        }
    }
    public var showsTags: Bool { self == .flat || self == .listWithTags }
    public var isFlat: Bool { self == .flat || self == .flatWithoutTags }
    public var minimumCardWidth: CGFloat {
        switch self {
        case .waterfallFlowSmall: return 125
        case .waterfallFlowMedium: return 175
        default: return 240
        }
    }
    public var titleKey: String {
        switch self {
        case .waterfallFlowBig: return "waterfallLarge"
        case .waterfallFlowMedium: return "waterfallMedium"
        case .waterfallFlowSmall: return "waterfallSmall"
        case .timeline: return "historyTimelineMode"
        default: return rawValue
        }
    }
    public func columnCount(availableWidth: CGFloat) -> Int {
        max(1, Int((max(0, availableWidth) + 12) / (minimumCardWidth + 12)))
    }

    /// List rows stay single-column on narrow panes and split into multiple
    /// columns once the detail area is wide enough for another readable row.
    public var minimumListColumnWidth: CGFloat {
        showsTags ? 420 : 340
    }

    public func listColumnCount(availableWidth: CGFloat) -> Int {
        max(1, Int((max(0, availableWidth) + 12) / (minimumListColumnWidth + 12)))
    }
}

public extension GallerySource {
    var styleRoute: String {
        switch self {
        case .gallery:
            #if os(macOS)
            return "/gallery"
            #else
            return "/dashboard"
            #endif
        case .search:
            #if os(macOS)
            return "/desktop_search"
            #else
            return "/mobile_v2_search"
            #endif
        default: return "/\(rawValue)"
        }
    }
}

public extension NativeBootstrapState {
    func galleryListMode(for source: GallerySource) -> NativeGalleryListMode {
        if let override = pageListMode?[source.styleRoute],
           let mode = NativeGalleryListMode(rawValue: override),
           (source == .history || mode != .timeline) {
            return mode
        }
        if source == .history {
            return .timeline
        }
        return NativeGalleryListMode(rawValue: listMode) ?? .waterfallFlowBig
    }
}

/// All nine persisted ReadDirection cases, including the desktop default.
public enum NativeReadDirection: String, CaseIterable, Identifiable, Sendable {
    case top2bottomList, left2rightSinglePage, left2rightSinglePageFitWidth
    case left2rightDoubleColumn, left2rightList, right2leftSinglePage
    case right2leftSinglePageFitWidth, right2leftDoubleColumn, right2leftList
    public var id: String { rawValue }
}
