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
    let onOpen: (GalleryDTO) -> Void
    let onAppear: (GalleryDTO) -> Void
    @State private var availableWidth: CGFloat = 600

    var body: some View {
        Group {
            if mode.isList {
                let count = mode.listColumnCount(availableWidth: availableWidth)
                let columns = Array(
                    repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                    count: count
                )
                LazyVGrid(columns: columns, spacing: mode.isFlat ? 0 : 12) {
                    ForEach(galleries) { gallery in
                        GalleryRowCard(gallery: gallery, mode: mode)
                            .galleryZoomSource(id: gallery.id, cornerRadius: mode.isFlat ? 0 : 16)
                            .scrollTransition { content, phase in
                                content
                                    .opacity(phase.isIdentity ? 1 : 0.72)
                                    .scaleEffect(phase.isIdentity ? 1 : 0.98)
                            }
                            .onTapGesture { onOpen(gallery) }
                            .onAppear { onAppear(gallery) }
                    }
                }
            } else {
                let count = mode.columnCount(availableWidth: availableWidth)
                let width = (availableWidth - CGFloat(count - 1) * 12) / CGFloat(count)
                let columns = NativeGalleryWaterfall.columns(galleries, count: count, cardWidth: width)
                HStack(alignment: .top, spacing: 12) {
                    ForEach(columns.indices, id: \.self) { index in
                        LazyVStack(spacing: 14) {
                            ForEach(columns[index]) { gallery in
                                GalleryGridCard(gallery: gallery)
                                    .galleryZoomSource(id: gallery.id, cornerRadius: 18)
                                    .scrollTransition { content, phase in
                                        content
                                            .opacity(phase.isIdentity ? 1 : 0.72)
                                            .scaleEffect(phase.isIdentity ? 1 : 0.98)
                                    }
                                    .onTapGesture { onOpen(gallery) }
                                    .onAppear { onAppear(gallery) }
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: mode)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
    }
}
