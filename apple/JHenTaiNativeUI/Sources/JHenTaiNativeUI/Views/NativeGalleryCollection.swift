import SwiftUI

public enum NativePaginationTrigger {
    public static func shouldAutoLoadMore(
        visibleIndex: Int,
        totalCount: Int,
        hasMore: Bool,
        isLoading: Bool,
        hasError: Bool = false,
        threshold: Int = 6
    ) -> Bool {
        guard hasMore, !isLoading, !hasError, totalCount > 0, visibleIndex >= 0 else {
            return false
        }
        let triggerStart = max(0, totalCount - max(1, threshold))
        return visibleIndex >= triggerStart
    }
}

extension Array where Element == GalleryDTO {
    func uniqueGalleries(excluding existingIDs: Set<GalleryDTO.ID> = []) -> [GalleryDTO] {
        var seen = existingIDs
        return filter { seen.insert($0.id).inserted }
    }
}

/// Keeps each waterfall column independent so covers retain their aspect ratio.
/// Assigning to the shortest estimated column also preserves placement on append.
enum NativeGalleryWaterfall {
    /// Placement uses this instead of the real width, so that resizing the window does not
    /// move cards between columns while the column count stays the same.
    static let nominalCardWidth: CGFloat = 220

    static func columns(_ galleries: [GalleryDTO], count: Int, cardWidth: CGFloat) -> [[GalleryDTO]] {
        var columns = Array(repeating: [GalleryDTO](), count: max(1, count))
        var heights = Array(repeating: CGFloat.zero, count: columns.count)
        for gallery in galleries {
            let index = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            columns[index].append(gallery)
            heights[index] += max(1, cardWidth - 20) / coverAspectRatio(gallery) + 100
        }
        return columns
    }

    static func coverAspectRatio(_ gallery: GalleryDTO) -> CGFloat {
        guard let width = gallery.coverWidth, let height = gallery.coverHeight,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return 0.72 }
        return min(2, max(0.35, width / height))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct NativeGalleryCollection: View {
    let galleries: [GalleryDTO]
    let mode: NativeGalleryListMode
    var l10n: JHL10n? = nil
    let onOpen: (GalleryDTO) -> Void
    let onAppear: (GalleryDTO) -> Void
    /// Long-press on iOS and right-click on macOS. Used by history to delete one item.
    var onDelete: ((GalleryDTO) -> Void)? = nil
    /// Measured per view instance so narrow/wide windows never overwrite each other.
    @State private var availableWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if availableWidth <= 0 {
                // Tall enough that nothing below it scrolls in and asks for more pages.
                Color.clear.frame(height: 4000)
            } else if mode.isList {
                let count = mode.listColumnCount(availableWidth: availableWidth)
                let columns = Array(
                    repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                    count: count
                )
                LazyVGrid(columns: columns, spacing: mode.isFlat ? 0 : 12) {
                    ForEach(galleries) { gallery in
                        GalleryRowCard(gallery: gallery, mode: mode)
                            .galleryZoomSource(id: gallery.id, cornerRadius: mode.isFlat ? 0 : 16)
                            .galleryCardInteractiveMotion()
                            .scrollTransition { [reduceMotion] content, phase in
                                content
                                    .opacity(phase.isIdentity || reduceMotion ? 1 : 0.72)
                                    .scaleEffect(phase.isIdentity || reduceMotion ? 1 : 0.98)
                            }
                            .onTapGesture { onOpen(gallery) }
                            .onAppear { onAppear(gallery) }
                            .modifier(GalleryDeleteContextMenu(gallery: gallery, l10n: l10n, onDelete: onDelete))
                    }
                }
            } else {
                let count = mode.columnCount(availableWidth: availableWidth)
                let columns = NativeGalleryWaterfall.columns(
                    galleries, count: count, cardWidth: NativeGalleryWaterfall.nominalCardWidth
                )
                HStack(alignment: .top, spacing: 12) {
                    ForEach(columns.indices, id: \.self) { index in
                        LazyVStack(spacing: 14) {
                            ForEach(columns[index]) { gallery in
                                GalleryGridCard(gallery: gallery)
                                    .galleryZoomSource(id: gallery.id, cornerRadius: 18)
                                    .galleryCardInteractiveMotion()
                                    .scrollTransition { [reduceMotion] content, phase in
                                        content
                                            .opacity(phase.isIdentity || reduceMotion ? 1 : 0.72)
                                            .scaleEffect(phase.isIdentity || reduceMotion ? 1 : 0.98)
                                    }
                                    .onTapGesture { onOpen(gallery) }
                                    .onAppear { onAppear(gallery) }
                                    .modifier(GalleryDeleteContextMenu(gallery: gallery, l10n: l10n, onDelete: onDelete))
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .snappy, value: mode)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            guard width > 0 else { return }
            if needsUpdate(for: width) { availableWidth = width }
        }
    }

    /// The width only decides the column count; ignoring other changes keeps window
    /// resizing from re-rendering every card.
    private func needsUpdate(for width: CGFloat) -> Bool {
        availableWidth <= 0 || NativeGalleryListMode.availableModes(for: .gallery).contains {
            $0.columnCount(availableWidth: width) != $0.columnCount(availableWidth: availableWidth)
                || $0.listColumnCount(availableWidth: width) != $0.listColumnCount(availableWidth: availableWidth)
        }
    }
}

/// Long-press on iOS and right-click on macOS. No-ops when delete is unavailable.
@available(iOS 26.0, macOS 26.0, *)
private struct GalleryDeleteContextMenu: ViewModifier {
    let gallery: GalleryDTO
    let l10n: JHL10n?
    let onDelete: ((GalleryDTO) -> Void)?

    func body(content: Content) -> some View {
        if let onDelete, let l10n {
            content.contextMenu {
                Button(role: .destructive) {
                    onDelete(gallery)
                } label: {
                    Label(l10n.t("delete"), systemImage: "trash")
                }
            }
        } else {
            content
        }
    }
}
