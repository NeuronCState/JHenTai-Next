import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Flow-wrapping tag layout for Gallery Details tags.
@available(iOS 16.0, macOS 14.0, *)
struct TagFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let proposedWidth = proposal.width ?? .infinity
        let maxWidth = proposedWidth > 0 ? proposedWidth : .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxLineWidth: CGFloat = 0

        for subview in subviews {
            let rawSize = subview.sizeThatFits(.unspecified)
            let width = maxWidth.isFinite ? min(rawSize.width, maxWidth) : rawSize.width
            if currentX > 0 && currentX + width > maxWidth {
                maxLineWidth = max(maxLineWidth, currentX - horizontalSpacing)
                currentX = 0
                currentY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            currentX += width + horizontalSpacing
            lineHeight = max(lineHeight, rawSize.height)
        }
        maxLineWidth = max(maxLineWidth, max(0, currentX - horizontalSpacing))
        return CGSize(width: maxWidth.isFinite ? maxWidth : maxLineWidth, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let availableWidth = max(0, bounds.width)
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let rawSize = subview.sizeThatFits(.unspecified)
            let width = availableWidth > 0 ? min(rawSize.width, availableWidth) : rawSize.width
            if currentX > bounds.minX && currentX + width > bounds.maxX {
                currentX = bounds.minX
                currentY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(width: width, height: rawSize.height))
            currentX += width + horizontalSpacing
            lineHeight = max(lineHeight, rawSize.height)
        }
    }
}

/// Native Gallery Detail page with edge-to-edge hero backdrop extending under iPhone Duo's
/// vertical bar, safe-area-aligned Liquid Glass chrome, Reader launch, single-image cover viewer,
/// rating sheet, Download / Archive / ArchiveBot triggers, flow-wrapped tags, and interactive comments.
@available(iOS 26.0, macOS 26.0, *)
public struct GalleryDetailView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let gallery: GalleryDTO
    public let onOpenReader: (ReaderLaunchRequest) -> Void
    public let onTagSelected: (String) -> Void
    public let onBack: () -> Void

    @Environment(\.duoLayoutMetrics) private var duo
    @Namespace private var detailGlassNamespace

    @State private var detail: GalleryDetailDTO?
    @State private var thumbnails: [ThumbnailDTO] = []
    @State private var thumbnailsByPage: [Int: [ThumbnailDTO]] = [:]
    @State private var thumbnailsPerPage: Int = 20
    @State private var comments: [CommentDTO] = []
    @State private var currentThumbPage: Int = 0
    @State private var nextForwardThumbPage: Int = 1
    @State private var nextReverseThumbPage: Int = -1
    @State private var isThumbnailsReversed: Bool = false
    @State private var isLoading: Bool = true
    @State private var isLoadingMoreThumbs: Bool = false
    @State private var isTogglingFavorite: Bool = false
    @State private var isFavorite: Bool
    private enum ActiveSheet: String, Identifiable {
        case comments
        case favoritePicker
        case rating
        case coverViewer
        case archive
        case hhDownload
        case torrents

        var id: String { rawValue }
    }

    @State private var favoriteTagIndex: Int?
    @State private var favoriteTagName: String?
    @State private var displayedRating: Double
    @State private var hasRated: Bool
    @State private var ratingCount: Int?
    @State private var errorMessage: String?
    @State private var loadMoreThumbsError: String?
    @State private var favoriteCountDelta: Int = 0
    @State private var detailGeneration = SearchRequestGeneration()
    @State private var thumbPageGeneration = SearchRequestGeneration()

    @State private var activeSheet: ActiveSheet?
    @State private var pendingRating: Double?
    @State private var isSubmittingRating: Bool = false

    public init(
        client: JHenTaiBridgeClient,
        gallery: GalleryDTO,
        onOpenReader: @escaping (ReaderLaunchRequest) -> Void = { _ in },
        onTagSelected: @escaping (String) -> Void,
        onBack: @escaping () -> Void
    ) {
        self.client = client
        self.gallery = gallery
        self.onOpenReader = onOpenReader
        self.onTagSelected = onTagSelected
        self.onBack = onBack
        _isFavorite = State(initialValue: gallery.isFavorite)
        _favoriteTagIndex = State(initialValue: gallery.favoriteTagIndex)
        _favoriteTagName = State(initialValue: gallery.favoriteTagName)
        _displayedRating = State(initialValue: gallery.rating)
        _hasRated = State(initialValue: gallery.hasRated)
        _pendingRating = State(initialValue: gallery.hasRated ? Self.normalizedRating(gallery.rating) : nil)
    }

    private static func normalizedRating(_ value: Double) -> Double {
        min(5, max(0.5, (value * 2).rounded() / 2))
    }

    private var shownFavoriteCount: Int? {
        guard let base = detail?.favoriteCount else { return nil }
        return max(0, base + favoriteCountDelta)
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                headerCard

                actionBar

                if let errorMessage {
                    HStack(alignment: .top, spacing: 10) {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if detail != nil {
                            Button {
                                self.errorMessage = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.secondary)
                                    .jhTouchTarget()
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(client.t("dismiss"))
                        }
                    }
                    .padding()
                    .jhGlassCard(cornerRadius: 16)
                }

                if let detail {
                    if !detail.tags.isEmpty {
                        tagsSection(detail.tags)
                    }

                    thumbnailsSection(detail)
                } else if isLoading {
                    HStack {
                        Spacer()
                        ProgressView(client.t("loadingDetails"))
                        Spacer()
                    }
                    .padding(.vertical, 32)
                }
            }
            .frame(maxWidth: detailContentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        }
        .refreshable {
            guard gallery.sourceDeviceId == nil else { return }
            await Task { @MainActor in
                await loadDetail(useCacheIfAvailable: false)
            }.value
        }
        .background(alignment: .top) {
            // Edge-to-edge ambient hero background that never widens the ScrollView.
            heroBackdrop
                #if os(macOS)
                .ignoresSafeArea(edges: .horizontal)
                .backgroundExtensionEffect()
                #else
                .ignoresSafeArea(edges: [.top, .horizontal])
                #endif
        }
        .navigationTitle(detail?.rawTitle ?? gallery.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #else
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        #endif
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Menu {
                    Button {
                        searchSimilarGalleries()
                    } label: {
                        Label(client.t("searchSimilarGalleries"), systemImage: "sparkle.magnifyingglass")
                    }

                    if let shareURL = URL(string: detail?.galleryUrl ?? gallery.galleryUrl) {
                        ShareLink(item: shareURL) {
                            Label(client.t("shareGalleryLink"), systemImage: "square.and.arrow.up")
                        }
                    }

                    Button {
                        copyGalleryURL()
                    } label: {
                        Label(client.t("copyGalleryLink"), systemImage: "doc.on.doc")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(client.t("moreActions"))
            }
        }
        .sheet(item: $activeSheet.gated(by: client.isLocked)) { sheet in
            switch sheet {
            case .comments:
                CommentsSheetView(
                    client: client,
                    gid: gallery.gid,
                    token: gallery.token,
                    galleryUrl: gallery.galleryUrl,
                    initialComments: comments
                )
            case .favoritePicker:
                favoritePickerSheet
            case .rating:
                ratingSheet
            case .coverViewer:
                SingleImageView(
                    title: detail?.rawTitle ?? gallery.title,
                    url: detail?.coverUrl ?? gallery.coverUrl,
                    localPath: gallery.coverPath,
                    galleryId: gallery.gid
                )
            case .archive:
                ArchiveDownloadOptionsSheet(
                    client: client,
                    gallery: gallery,
                    initialTotalCredits: detail?.totalAvailableCredits,
                    initialTotalGp: detail?.totalAvailableGp,
                    initialPreferredAccount: detail?.preferredArchiveAccount,
                    onSelect: { isOriginal, useArchiveBot in
                        activeSheet = nil
                        Task { await triggerArchiveDownload(isOriginal: isOriginal, useArchiveBot: useArchiveBot) }
                    }
                )
            case .hhDownload:
                NavigationStack {
                    HHDownloadContentView(client: client, gallery: gallery) {
                        activeSheet = nil
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(client.t("cancel")) { activeSheet = nil }
                        }
                    }
                }
                .jhSettingsSheet()
                .presentationDetents([.medium])
            case .torrents:
                GalleryTorrentsSheet(client: client, gallery: gallery)
            }
        }
        .task { await client.refreshLanStatus() }
        .task(id: gallery.gid) {
            await loadDetail()
        }
    }

    // MARK: - Hero Backdrop

    private var heroBackdrop: some View {
        EHNativeImage(
            url: detail?.coverUrl ?? gallery.coverUrl,
            localPath: gallery.coverPath,
            galleryId: gallery.gid,
            maxPixelSize: 400
        )
        .frame(maxWidth: .infinity)
        .frame(height: 420)
        .clipped()
        .blur(radius: 40)
        .opacity(0.32)
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.0),
                    .init(color: .black.opacity(0.55), location: 0.45),
                    .init(color: .clear, location: 0.90),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
    }

    private var platformBackground: Color {
        #if os(macOS)
        return Color(nsColor: .windowBackgroundColor)
        #else
        return Color(uiColor: .systemBackground)
        #endif
    }

    private var detailContentMaxWidth: CGFloat {
        #if os(macOS)
        return 980
        #else
        return .infinity
        #endif
    }

    private var readButtonMaxWidth: CGFloat {
        #if os(macOS)
        return 280
        #else
        return .infinity
        #endif
    }

    // MARK: - Header Card

    private var headerCard: some View {
        HStack(alignment: .top, spacing: 16) {
            Button {
                activeSheet = .coverViewer
            } label: {
                EHNativeImage(
                    url: detail?.coverUrl ?? gallery.coverUrl,
                    localPath: gallery.coverPath,
                    galleryId: gallery.gid,
                    maxPixelSize: 720
                )
                .frame(width: 118, height: 168)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                .galleryCoverEntrance()
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 8) {
                CategoryBadge(category: detail?.category ?? gallery.category)

                NativeTranslatedText(detail?.rawTitle ?? gallery.title, client: client)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)

                if let jp = detail?.japaneseTitle, !jp.isEmpty, jp != detail?.rawTitle {
                    Text(jp)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if let uploader = detail?.uploader ?? gallery.uploader, !uploader.isEmpty {
                    if gallery.sourceDeviceId != nil {
                        HStack(spacing: 4) {
                            Image(systemName: "desktopcomputer")
                                .font(.caption)
                            Text(uploader)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                    } else {
                        Button {
                            onTagSelected("uploader:\"\(uploader)\"")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "person.circle")
                                    .font(.caption)
                                Text(uploader)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !conciseMetadataLine.isEmpty {
                    Text(conciseMetadataLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if let detail {
                    HStack(spacing: 10) {
                        if !detail.size.isEmpty {
                            Label(detail.size, systemImage: "internaldrive")
                        }
                        Label("\(shownFavoriteCount ?? detail.favoriteCount)", systemImage: "heart")
                        if !detail.torrentCount.isEmpty && detail.torrentCount != "0" {
                            Button {
                                activeSheet = .torrents
                            } label: {
                                Label(detail.torrentCount, systemImage: "arrow.down.doc")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                Button {
                    activeSheet = .rating
                } label: {
                    HStack(spacing: 6) {
                        RatingBadgeView(rating: displayedRating, hasRated: hasRated)
                        if let ratingCount {
                            Text("(\(ratingCount))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(client.t("rateGallery"))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var resolvedFavoriteTagNames: [String] {
        if let names = detail?.favoriteTagNames, names.count >= 10 {
            return names
        }
        if let names = client.bootstrapState.favoriteTagNames, names.count >= 10 {
            return names
        }
        return (0..<10).map { "\(client.t("favoriteSlot")) \($0)" }
    }

    private var conciseMetadataLine: String {
        var parts: [String] = []
        if let pages = detail?.pageCount ?? gallery.pageCount {
            parts.append("\(pages)P")
        }
        if let lang = detail?.language ?? gallery.language, !lang.isEmpty {
            parts.append(lang)
        }
        let published = detail?.publishTime ?? gallery.publishTime
        if !published.isEmpty {
            parts.append(published)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Action Bar

    private var actionBar: some View {
        HStack(spacing: 10) {
            Button {
                launchReader(at: nil)
            } label: {
                Label(client.t("read"), systemImage: "book.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: readButtonMaxWidth, minHeight: 44)
                    .padding(.horizontal, 14)
                    .background(Color.accentColor, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            #if os(macOS)
            Spacer(minLength: 0)
            #endif

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        activeSheet = .favoritePicker
                    } label: {
                        Image(systemName: isFavorite ? "heart.fill" : "heart")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(isFavorite ? .pink : .primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isTogglingFavorite)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .glassEffectID("favorite", in: detailGlassNamespace)
                    .glassEffectTransition(.matchedGeometry)
                    .accessibilityLabel(isFavorite ? client.t("favorited") : client.t("favorite"))

                    Menu {
                        #if os(iOS)
                        if let lan = client.cachedLanStatus,
                           lan.enabled, lan.hostRoleEnabled == false, lan.hasActiveHost == true,
                           let hostId = lan.downloadHostDeviceId {
                            Button {
                                Task { await triggerRemoteDownload(original: false, hostId: hostId) }
                            } label: {
                                Label(client.t("lanDownloadToHost"), systemImage: "externaldrive.badge.plus")
                            }
                            Button {
                                Task { await triggerRemoteDownload(original: true, hostId: hostId) }
                            } label: {
                                Label(client.t("lanDownloadOriginalToHost"), systemImage: "externaldrive.badge.plus")
                            }
                        } else {
                            Button {
                                Task { await triggerGalleryDownload(original: false) }
                            } label: {
                                Label(client.t("downloadGallery"), systemImage: "arrow.down.circle")
                            }
                            Button {
                                Task { await triggerGalleryDownload(original: true) }
                            } label: {
                                Label(client.t("downloadOriginalImages"), systemImage: "arrow.down.circle.fill")
                            }
                        }
                        #else
                        Button {
                            Task { await triggerGalleryDownload(original: false) }
                        } label: {
                            Label(client.t("downloadGallery"), systemImage: "arrow.down.circle")
                        }
                        Button {
                            Task { await triggerGalleryDownload(original: true) }
                        } label: {
                            Label(client.t("downloadOriginalImages"), systemImage: "arrow.down.circle.fill")
                        }
                        if let lan = client.cachedLanStatus,
                           lan.enabled, lan.hostRoleEnabled == false, lan.hasActiveHost == true,
                           let hostId = lan.downloadHostDeviceId {
                            Divider()
                            Button {
                                Task { await triggerRemoteDownload(original: false, hostId: hostId) }
                            } label: {
                                Label(client.t("lanDownloadToHost"), systemImage: "externaldrive.badge.plus")
                            }
                            Button {
                                Task { await triggerRemoteDownload(original: true, hostId: hostId) }
                            } label: {
                                Label(client.t("lanDownloadOriginalToHost"), systemImage: "externaldrive.badge.plus")
                            }
                        }
                        #endif
                        Divider()
                        Button {
                            activeSheet = .hhDownload
                        } label: {
                            Label(client.t("hhDownload"), systemImage: "server.rack")
                        }
                        if let detail, !detail.torrentCount.isEmpty && detail.torrentCount != "0" {
                            Button {
                                activeSheet = .torrents
                            } label: {
                                Label("\(client.t("torrentsCount")) (\(detail.torrentCount))", systemImage: "arrow.down.doc")
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .glassEffectID("download", in: detailGlassNamespace)
                    .glassEffectTransition(.matchedGeometry)
                    .accessibilityLabel(client.t("download"))

                    #if os(iOS)
                    let hideLocalArchive = (client.cachedLanStatus?.enabled == true &&
                        client.cachedLanStatus?.hostRoleEnabled == false &&
                        client.cachedLanStatus?.hasActiveHost == true)
                    #else
                    let hideLocalArchive = false
                    #endif
                    if !hideLocalArchive {
                    Button {
                        activeSheet = .archive
                    } label: {
                        Image(systemName: "archivebox")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .glassEffectID("archive", in: detailGlassNamespace)
                    .glassEffectTransition(.matchedGeometry)
                    .accessibilityLabel(client.t("archive"))
                    }

                    Button {
                        activeSheet = .comments
                    } label: {
                        Image(systemName: "bubble.right")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .glassEffectID("comments", in: detailGlassNamespace)
                    .glassEffectTransition(.matchedGeometry)
                    .accessibilityLabel(client.t("comments"))
                }
            }
        }
        .zIndex(1)
    }

    // MARK: - Tags Section

    private func tagsSection(_ tagGroups: [String: [TagDTO]]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(client.t("tags"))
                .font(.title3.weight(.semibold))

            ForEach(tagGroups.keys.sorted(), id: \.self) { namespace in
                if let tags = tagGroups[namespace], !tags.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(tags.first?.translatedNamespace ?? namespace)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        TagFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                            ForEach(tags) { tag in
                                Button {
                                    let query = tag.key.contains(" ")
                                        ? "\(tag.namespace):\"\(tag.key)$\""
                                        : "\(tag.namespace):\(tag.key)$"
                                    onTagSelected(query)
                                } label: {
                                    TagPillView(tag: tag)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Thumbnails Grid

    private func thumbnailsSection(_ detail: GalleryDetailDTO) -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            let displayThumbnails = displayThumbnailEntries(detail: detail)
            let loadedCount = thumbnailsByPage.values.reduce(0) { $0 + $1.count }
            HStack {
                Text(client.t("thumbnails"))
                    .font(.title3.weight(.semibold))
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isThumbnailsReversed.toggle()
                    }
                    if isThumbnailsReversed {
                        let lastPage = max(0, detail.thumbnailsPageCount - 1)
                        if thumbnailsByPage[lastPage] == nil {
                            Task { await loadThumbnailsPage(lastPage) }
                        }
                    }
                } label: {
                    Label(client.t(isThumbnailsReversed ? "thumbnailsReversed" : "thumbnailsForward"), systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(isThumbnailsReversed ? .accentColor : .secondary)
                Text("\(max(thumbnails.count, loadedCount)) / \(detail.pageCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            let columns = Array(
                repeating: GridItem(.flexible(), spacing: 10),
                count: max(3, duo.recommendedGridColumns + 1)
            )
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(Array(displayThumbnails.enumerated()), id: \.element.thumb.id) { displayPos, item in
                    let index = item.globalIndex
                    let thumb = item.thumb
                    Button {
                        launchReader(at: index)
                    } label: {
                        VStack(spacing: 4) {
                            EHNativeImage(
                                url: thumb.thumbUrl,
                                maxPixelSize: ReaderThumbnailSource.detailPixelSize,
                                spriteCropRect: spriteRect(for: thumb),
                                contentMode: .fill
                            )
                            .frame(height: 140)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            Text("\(index + 1)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        triggerLoadMoreThumbsIfNeeded(
                            displayPosition: displayPos,
                            displayCount: displayThumbnails.count,
                            detail: detail
                        )
                    }
                }
            }

            if hasMoreThumbsToLoad(detail: detail) {
                if isLoadingMoreThumbs {
                    HStack(spacing: 8) {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                        Text(client.t("loadingMoreThumbnails"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                } else if let loadMoreThumbsError {
                    VStack(spacing: 6) {
                        Text(loadMoreThumbsError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            self.loadMoreThumbsError = nil
                            Task { await loadNextThumbnailsPage() }
                        } label: {
                            Label(client.t("retry"), systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        .jhGlassCapsule(interactive: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                } else {
                    Color.clear
                        .frame(height: 1)
                        .onAppear {
                            Task { await loadNextThumbnailsPage() }
                        }
                }
            }
        }
    }

    // MARK: - Favorite Picker & Rating Sheets

    private var favoritePickerSheet: some View {
        NavigationStack {
            List {
                let tagNames = resolvedFavoriteTagNames
                ForEach(0..<10, id: \.self) { index in
                    Button {
                        activeSheet = nil
                        Task { await performToggleFavorite(favIndex: index) }
                    } label: {
                        HStack {
                            Text(tagNames.indices.contains(index) ? tagNames[index] : "\(client.t("favoriteSlot")) \(index)")
                                .foregroundStyle(.primary)
                            Spacer()
                            if isFavorite && favoriteTagIndex == index {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.pink)
                                    .fontWeight(.semibold)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if isFavorite {
                    Section {
                        Button(role: .destructive) {
                            activeSheet = nil
                            Task { await performToggleFavorite(favIndex: nil) }
                        } label: {
                            Label(client.t("removeFromFavorites"), systemImage: "heart.slash")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                    }
                }
            }
            .navigationTitle(client.t("chooseFavoriteCategory"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(client.t("cancel")) { activeSheet = nil }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
    }

    private var ratingSheet: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text(pendingRating.map { String(format: "%.1f ★", $0) } ?? "—")
                    .font(.largeTitle.weight(.bold).monospacedDigit())
                    .foregroundStyle(.orange)

                Slider(
                    value: Binding(
                        get: { pendingRating ?? 0.5 },
                        set: { pendingRating = $0 }
                    ),
                    in: 0.5...5.0,
                    step: 0.5
                )
                .padding(.horizontal, 24)

                Button {
                    Task { await submitRating() }
                } label: {
                    if isSubmittingRating {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(client.t("submitRating"))
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmittingRating || pendingRating == nil)
                .padding(.horizontal, 24)
            }
            .padding(.vertical, 24)
            .navigationTitle(client.t("rateGallery"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(client.t("cancel")) { activeSheet = nil }
                }
            }
        }
        .presentationDetents([.height(260)])
    }

    private func spriteRect(for thumb: ThumbnailDTO) -> CGRect? {
        guard !thumb.isLarge,
              let offset = thumb.offset,
              let width = thumb.thumbWidth,
              let height = thumb.thumbHeight,
              width > 0, height > 0 else {
            return nil
        }
        return CGRect(x: offset, y: 0, width: width, height: height)
    }

    // MARK: - Actions & Networking

    private func launchReader(at index: Int?) {
        var thumbMap: [Int: ThumbnailDTO] = [:]
        if let detail {
            let lastPage = max(0, detail.thumbnailsPageCount - 1)
            for (page, pageThumbs) in thumbnailsByPage {
                let start = page == lastPage
                    ? max(0, detail.pageCount - pageThumbs.count)
                    : page * thumbnailsPerPage
                for (offset, thumb) in pageThumbs.enumerated() where !thumb.thumbUrl.isEmpty {
                    thumbMap[start + offset] = thumb
                }
            }
        }
        if thumbMap.isEmpty {
            for (idx, thumb) in thumbnails.enumerated() where !thumb.thumbUrl.isEmpty {
                thumbMap[idx] = thumb
            }
        }
        let sourceKind: ReaderSourceKind = (gallery.sourceDeviceId != nil) ? .lan : .online
        onOpenReader(
            ReaderLaunchRequest(
                source: sourceKind,
                sourceDeviceId: gallery.sourceDeviceId,
                gid: gallery.gid,
                token: gallery.token,
                galleryUrl: detail?.galleryUrl ?? gallery.galleryUrl,
                title: detail?.rawTitle ?? gallery.title,
                initialIndex: index,
                pageCount: detail?.pageCount ?? gallery.pageCount,
                thumbnails: thumbMap,
                thumbnailsPerPage: detail?.thumbnails.count
            )
        )
    }

    private func loadDetail(useCacheIfAvailable: Bool = true) async {
        // LAN-downloaded galleries come from a paired peer and may be viewed without
        // direct access to e-hentai.org; skip automatic online detail fetches so they
        // open immediately without a timeout error banner.
        if gallery.sourceDeviceId != nil && useCacheIfAvailable {
            isLoading = false
            errorMessage = nil
            return
        }
        let generation = detailGeneration.begin()
        _ = thumbPageGeneration.begin()
        isLoading = true
        isLoadingMoreThumbs = false
        errorMessage = nil
        defer { if detailGeneration.accepts(generation) { isLoading = false } }

        do {
            let fetched = try await client.fetchGalleryDetail(
                gid: gallery.gid,
                token: gallery.token,
                galleryUrl: gallery.galleryUrl,
                useCacheIfAvailable: useCacheIfAvailable
            )
            guard detailGeneration.accepts(generation), !Task.isCancelled else { return }
            _ = thumbPageGeneration.begin()
            detail = fetched
            thumbnails = fetched.thumbnails
            thumbnailsByPage = [0: fetched.thumbnails]
            thumbnailsPerPage = max(1, fetched.thumbnails.count)
            nextForwardThumbPage = 1
            nextReverseThumbPage = max(0, fetched.thumbnailsPageCount - 1)
            comments = fetched.comments
            isFavorite = fetched.isFavorite
            favoriteTagIndex = fetched.favoriteTagIndex
            favoriteTagName = fetched.favoriteTagName
            displayedRating = fetched.realRating
            hasRated = fetched.hasRated
            ratingCount = fetched.ratingCount
            favoriteCountDelta = 0
            if fetched.hasRated, pendingRating == nil {
                pendingRating = Self.normalizedRating(fetched.realRating)
            }
            currentThumbPage = 0
            loadMoreThumbsError = nil
            // Do not publish `realRating`/`hasRated` here: the list DTO's `rating` comes
            // from the 0.5-step star parser (`_parseGalleryRating`), while `realRating`
            // is the precise average from `#rating_label` (4.76 vs 4.5). Opening a detail
            // must not silently change the list card's rating scale. Rating actions still
            // publish through `submitRating()` below.
            publishGalleryStatus(
                isFavorite: fetched.isFavorite,
                rating: nil,
                hasRated: nil,
                favoriteCount: fetched.favoriteCount,
                favoriteTagIndex: fetched.favoriteTagIndex,
                favoriteTagName: fetched.favoriteTagName
            )
        } catch {
            guard detailGeneration.accepts(generation), !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
            if detail != nil {
                client.showLocalToast("\(client.t("unableToLoad")): \(error.localizedDescription)")
            }
        }
    }

    private func searchSimilarGalleries() {
        let raw = detail?.rawTitle ?? gallery.title
        // Strip bracketed metadata prefixes/suffixes like [Artist] or (C103) for cleaner similarity search.
        let cleaned = raw
            .replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\([^\)]*\)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\{[^\}]*\}"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        onTagSelected(cleaned.isEmpty ? raw : cleaned)
    }

    private func copyGalleryURL() {
        let urlStr = detail?.galleryUrl ?? gallery.galleryUrl
        #if canImport(UIKit)
        UIPasteboard.general.string = urlStr
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urlStr, forType: .string)
        #endif
        client.showLocalToast(client.t("copiedGalleryLink"))
    }

    private func displayThumbnailEntries(detail: GalleryDetailDTO) -> [(globalIndex: Int, thumb: ThumbnailDTO)] {
        let lastPage = max(0, detail.thumbnailsPageCount - 1)
        var entries: [(globalIndex: Int, thumb: ThumbnailDTO)] = []
        if isThumbnailsReversed {
            for page in stride(from: lastPage, through: 0, by: -1) {
                guard let pageThumbs = thumbnailsByPage[page] else { break }
                let pageStart = page == lastPage
                    ? max(0, detail.pageCount - pageThumbs.count)
                    : page * thumbnailsPerPage
                for (offset, thumb) in pageThumbs.enumerated().reversed() {
                    entries.append((globalIndex: pageStart + offset, thumb: thumb))
                }
            }
        } else {
            for page in 0..<detail.thumbnailsPageCount {
                guard let pageThumbs = thumbnailsByPage[page] else { break }
                let pageStart = page == lastPage
                    ? max(0, detail.pageCount - pageThumbs.count)
                    : page * thumbnailsPerPage
                for (offset, thumb) in pageThumbs.enumerated() {
                    entries.append((globalIndex: pageStart + offset, thumb: thumb))
                }
            }
        }
        return entries
    }

    private func nextThumbPageToLoad(detail: GalleryDetailDTO) -> Int? {
        if isThumbnailsReversed {
            var page = min(nextReverseThumbPage, max(0, detail.thumbnailsPageCount - 1))
            while page >= 0 && thumbnailsByPage[page] != nil {
                page -= 1
            }
            return page >= 0 ? page : nil
        } else {
            var page = nextForwardThumbPage
            while page < detail.thumbnailsPageCount && thumbnailsByPage[page] != nil {
                page += 1
            }
            return page < detail.thumbnailsPageCount ? page : nil
        }
    }

    private func hasMoreThumbsToLoad(detail: GalleryDetailDTO) -> Bool {
        nextThumbPageToLoad(detail: detail) != nil
    }

    private func triggerLoadMoreThumbsIfNeeded(
        displayPosition: Int,
        displayCount: Int,
        detail: GalleryDetailDTO
    ) {
        let hasMoreThumbs = hasMoreThumbsToLoad(detail: detail)
        guard NativePaginationTrigger.shouldAutoLoadMore(
            visibleIndex: displayPosition,
            totalCount: displayCount,
            hasMore: hasMoreThumbs,
            isLoading: isLoadingMoreThumbs,
            hasError: loadMoreThumbsError != nil,
            threshold: 8
        ) else {
            return
        }
        Task { await loadNextThumbnailsPage() }
    }

    private func loadNextThumbnailsPage() async {
        guard let detail, let targetPage = nextThumbPageToLoad(detail: detail) else { return }
        await loadThumbnailsPage(targetPage)
    }

    private func loadThumbnailsPage(_ targetPage: Int) async {
        guard !isLoadingMoreThumbs, thumbnailsByPage[targetPage] == nil else { return }
        let detailToken = detailGeneration.current
        let pageToken = thumbPageGeneration.current
        isLoadingMoreThumbs = true
        loadMoreThumbsError = nil
        defer {
            if detailGeneration.accepts(detailToken), thumbPageGeneration.accepts(pageToken) {
                isLoadingMoreThumbs = false
            }
        }

        do {
            let response = try await client.fetchThumbnails(
                gid: gallery.gid,
                token: gallery.token,
                pageIndex: targetPage,
                galleryUrl: gallery.galleryUrl
            )
            guard detailGeneration.accepts(detailToken), thumbPageGeneration.accepts(pageToken),
                  !Task.isCancelled else { return }
            thumbnailsByPage[response.pageIndex] = response.thumbnails
            if response.pageIndex == 0 && !response.thumbnails.isEmpty {
                thumbnailsPerPage = response.thumbnails.count
            }
            if isThumbnailsReversed {
                nextReverseThumbPage = min(nextReverseThumbPage, response.pageIndex - 1)
            } else {
                nextForwardThumbPage = max(nextForwardThumbPage, response.pageIndex + 1)
                currentThumbPage = max(currentThumbPage, response.pageIndex)
                let existing = Set(thumbnails.map(\.href))
                let newThumbs = response.thumbnails.filter { !existing.contains($0.href) }
                thumbnails.append(contentsOf: newThumbs)
            }
        } catch {
            guard detailGeneration.accepts(detailToken), thumbPageGeneration.accepts(pageToken),
                  !Task.isCancelled else { return }
            let message = localizedBridgeErrorMessage(error)
            loadMoreThumbsError = message
            client.showLocalToast("\(client.t("unableToLoad")): \(message)")
        }
    }

    private func performToggleFavorite(favIndex: Int?) async {
        isTogglingFavorite = true
        defer { isTogglingFavorite = false }
        // Capture before yielding: a concurrent detail refresh may change `isFavorite`
        // while the toggle request is in flight.
        let wasFavorite = isFavorite
        do {
            let response = try await client.toggleFavorite(
                gid: gallery.gid,
                token: gallery.token,
                favIndex: favIndex,
                galleryUrl: detail?.galleryUrl ?? gallery.galleryUrl
            )
            isFavorite = response.isFavorite
            favoriteTagIndex = response.favoriteTagIndex
            favoriteTagName = response.favoriteTagName
            if wasFavorite != response.isFavorite {
                favoriteCountDelta += response.isFavorite ? 1 : -1
            }
            let count = shownFavoriteCount
            publishGalleryStatus(
                isFavorite: response.isFavorite,
                rating: nil,
                hasRated: nil,
                favoriteCount: count,
                favoriteTagIndex: response.favoriteTagIndex,
                favoriteTagName: response.favoriteTagName
            )
            client.showLocalToast(response.isFavorite ? client.t("favoriteAdded") : client.t("favoriteRemoved"))
        } catch {
            client.showLocalToast("\(client.t("favoriteFailed")): \(localizedBridgeErrorMessage(error))")
        }
    }

    private func submitRating() async {
        guard let selectedRating = pendingRating else { return }
        isSubmittingRating = true
        defer { isSubmittingRating = false }
        do {
            let response = try await client.rateGallery(
                gid: gallery.gid,
                token: gallery.token,
                rating: selectedRating,
                galleryUrl: detail?.galleryUrl ?? gallery.galleryUrl
            )
            displayedRating = response.rating
            hasRated = response.hasRated
            if let count = response.ratingCount {
                ratingCount = count
            }
            publishGalleryStatus(
                isFavorite: nil,
                rating: response.rating,
                hasRated: response.hasRated,
                favoriteCount: nil,
                favoriteTagIndex: nil,
                favoriteTagName: nil,
                replaceFavoriteTag: false
            )
            activeSheet = nil
            client.showLocalToast("\(client.t("ratedGallery")) \(String(format: "%.1f", selectedRating)) ★")
        } catch {
            client.showLocalToast("\(client.t("ratingFailed")): \(localizedBridgeErrorMessage(error))")
        }
    }

    private func publishGalleryStatus(
        isFavorite: Bool?,
        rating: Double?,
        hasRated: Bool?,
        favoriteCount: Int?,
        favoriteTagIndex: Int?,
        favoriteTagName: String?,
        replaceFavoriteTag: Bool = true
    ) {
        GalleryStatusBroadcast.apply(gid: gallery.gid) { overlay in
            if let isFavorite { overlay.isFavorite = isFavorite }
            if let rating { overlay.rating = rating }
            if let hasRated { overlay.hasRated = hasRated }
            if let favoriteCount { overlay.favoriteCount = favoriteCount }
            if replaceFavoriteTag {
                overlay.replacesFavoriteTag = true
                overlay.favoriteTagIndex = favoriteTagIndex
                overlay.favoriteTagName = favoriteTagName
            }
        }
    }

    private func triggerRemoteDownload(original: Bool, hostId: String) async {
        do {
            let response = try await client.remoteDownloadGallery(
                gid: gallery.gid,
                token: gallery.token,
                galleryUrl: detail?.galleryUrl ?? gallery.galleryUrl,
                title: detail?.rawTitle ?? gallery.title,
                category: detail?.category ?? gallery.category,
                pageCount: detail?.pageCount ?? gallery.pageCount,
                uploader: detail?.uploader ?? gallery.uploader,
                publishTime: detail?.publishTime ?? gallery.publishTime,
                tags: detail.map { $0.tags.values.flatMap { $0 }.map { $0.id }.sorted() }
                    ?? gallery.tags.map { $0.id },
                downloadOriginalImage: original,
                targetDeviceId: hostId
            )
            if response.ok, let name = response.deviceName {
                client.showLocalToast(client.l10n.lanDownloadSent(to: name))
            } else {
                client.showLocalToast(client.t(response.error ?? "lanDownloadRejected"))
                await client.refreshLanStatus()
            }
        } catch {
            client.showLocalToast(client.t("lanDownloadRejected"))
            await client.refreshLanStatus()
        }
    }

    private func triggerGalleryDownload(original: Bool) async {
        do {
            let response = try await client.startGalleryDownload(
                gid: gallery.gid,
                token: gallery.token,
                galleryUrl: detail?.galleryUrl ?? gallery.galleryUrl,
                title: detail?.rawTitle ?? gallery.title,
                category: detail?.category ?? gallery.category,
                pageCount: detail?.pageCount ?? gallery.pageCount,
                downloadOriginal: original
            )
            if response.alreadyExists == true {
                client.showLocalToast(client.t("alreadyInDownloads"))
            } else {
                client.showLocalToast(
                    response.started
                        ? "\(client.t("downloadStarted")) (\(response.group))"
                        : client.t("downloadStarted")
                )
            }
        } catch {
            client.showLocalToast("\(client.t("downloadFailed")): \(localizedBridgeErrorMessage(error))")
        }
    }

    private func triggerArchiveDownload(isOriginal: Bool, useArchiveBot: Bool = false) async {
        do {
            let response = try await client.startArchiveDownload(
                gid: gallery.gid,
                token: gallery.token,
                galleryUrl: detail?.galleryUrl ?? gallery.galleryUrl,
                title: detail?.rawTitle ?? gallery.title,
                category: detail?.category ?? gallery.category,
                pageCount: detail?.pageCount ?? gallery.pageCount,
                isOriginal: isOriginal,
                useArchiveBot: useArchiveBot ? true : nil
            )
            if response.alreadyExists == true {
                client.showLocalToast(client.t("alreadyInDownloads"))
            } else {
                client.showLocalToast(
                    response.started
                        ? client.t("archiveDownloadStarted")
                        : client.t("downloadStarted")
                )
            }
        } catch {
            client.showLocalToast("\(client.t("downloadFailed")): \(localizedBridgeErrorMessage(error))")
        }
    }

    private func localizedBridgeErrorMessage(_ error: Error) -> String {
        if case NativeBridgeError.remoteError(let code, _) = error {
            switch code {
            case "AUTH_REQUIRED":
                return client.t("loginRequired")
            case "ARCHIVE_BOT_NOT_READY":
                return client.t("archiveBotNotConfigured")
            default:
                return error.localizedDescription
            }
        }
        return error.localizedDescription
    }
}

/// Interactive comments sheet supporting `details.fetchComments`, `details.postComment`,
/// and `details.voteComment`.
@available(iOS 26.0, macOS 26.0, *)
public struct CommentsSheetView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let gid: Int
    let token: String
    let galleryUrl: String
    @State private var comments: [CommentDTO]
    @State private var isRefreshing = false
    @State private var commentsError: String?
    @State private var newCommentText = ""
    @State private var isPosting = false

    @Environment(\.dismiss) private var dismiss

    public init(
        client: JHenTaiBridgeClient,
        gid: Int,
        token: String,
        galleryUrl: String,
        initialComments: [CommentDTO]
    ) {
        self.client = client
        self.gid = gid
        self.token = token
        self.galleryUrl = galleryUrl
        _comments = State(initialValue: initialComments)
    }

    public var body: some View {
        let trimmed = newCommentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let canSend = !trimmed.isEmpty && !isPosting

        NavigationStack {
            Group {
                if comments.isEmpty && isRefreshing {
                    ProgressView(client.t("loadingComments"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let commentsError, comments.isEmpty {
                    ContentUnavailableView {
                        Label(client.t("unableToLoad"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(commentsError)
                    } actions: {
                        Button(client.t("retry")) {
                            Task { await refreshComments() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if comments.isEmpty {
                    ContentUnavailableView(
                        client.t("noComments"),
                        systemImage: "bubble.left",
                        description: Text(client.t("noCommentsHint"))
                    )
                } else {
                    List {
                        if let commentsError {
                            Section {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(commentsError)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Button(client.t("retry")) {
                                        Task { await refreshComments() }
                                    }
                                }
                            }
                        }
                        ForEach(comments) { comment in
                            commentRow(comment)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                GlassEffectContainer(spacing: 10) {
                    HStack(alignment: .bottom, spacing: 10) {
                        TextField(client.t("writeComment"), text: $newCommentText, axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(1...4)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .jhGlassCapsule(interactive: true)

                        Button {
                            Task { await submitComment() }
                        } label: {
                            Group {
                                if isPosting {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.up")
                                        .font(.body.weight(.semibold))
                                }
                            }
                            .foregroundStyle(canSend ? .white : .secondary)
                            .frame(width: 38, height: 38)
                            .background(canSend ? Color.accentColor : Color.clear, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: Circle())
                        .disabled(!canSend)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .padding(.top, 6)
            }
            .navigationTitle("\(client.t("comments")) (\(comments.count))")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(client.t("done")) { dismiss() }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .overlay {
            ToastSnackOverlayView(client: client)
        }
        #endif
        .task {
            await refreshComments()
        }
    }

    private func commentRow(_ comment: CommentDTO) -> some View {
        let commentSourceText = comment.contentText.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(comment.username ?? client.t("anonymous"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                HStack(spacing: 10) {
                    Button {
                        Task { await vote(comment: comment, isUp: true) }
                    } label: {
                        Image(systemName: comment.votedUp ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .font(.caption)
                            .foregroundStyle(comment.votedUp ? Color.accentColor : Color.secondary)
                            .jhTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(client.t("voteUp"))

                    Text(comment.score)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Button {
                        Task { await vote(comment: comment, isUp: false) }
                    } label: {
                        Image(systemName: comment.votedDown ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                            .font(.caption)
                            .foregroundStyle(comment.votedDown ? Color.red : Color.secondary)
                            .jhTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(client.t("voteDown"))
                }
            }
            CommentTranslatedBodyView(
                client: client,
                commentId: comment.id,
                sourceText: commentSourceText,
                fallbackAttributed: { renderedCommentAttributedString(for: comment) }
            )
            HStack(spacing: 8) {
                Text(comment.time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if let edited = comment.lastEditTime, !edited.isEmpty {
                    Text("· \(client.t("editedAt")) \(edited)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private struct CommentTranslatedBodyView: View {
        let client: JHenTaiBridgeClient
        let commentId: Int
        let sourceText: String
        let fallbackAttributed: () -> AttributedString
        @State private var autoTranslateEnabled: Bool
        @State private var translatedText: String?

        init(
            client: JHenTaiBridgeClient,
            commentId: Int,
            sourceText: String,
            fallbackAttributed: @escaping () -> AttributedString
        ) {
            self.client = client
            self.commentId = commentId
            self.sourceText = sourceText
            self.fallbackAttributed = fallbackAttributed
            let enabled = client.isGalleryTextAutoTranslateEnabled
            _autoTranslateEnabled = State(initialValue: enabled)
            _translatedText = State(
                initialValue: enabled ? client.galleryTextTranslations[sourceText] : nil
            )
        }

        var body: some View {
            Group {
                if autoTranslateEnabled,
                   let translated = translatedText ?? client.galleryTextTranslations[sourceText],
                   !translated.isEmpty {
                    Text(translated)
                        .font(.body)
                } else {
                    Text(fallbackAttributed())
                        .font(.body)
                }
            }
            .onReceive(client.$isGalleryTextAutoTranslateEnabled) { enabled in
                autoTranslateEnabled = enabled
                if !enabled {
                    translatedText = nil
                }
            }
            .task(id: "\(autoTranslateEnabled)|\(commentId)|\(sourceText)") {
                guard autoTranslateEnabled, !sourceText.isEmpty else { return }
                if let cached = client.galleryTextTranslations[sourceText], !cached.isEmpty {
                    translatedText = cached
                    return
                }
                let result = await client.translateGalleryText(sourceText)
                guard !Task.isCancelled, autoTranslateEnabled else { return }
                if !result.isEmpty, result != sourceText {
                    translatedText = result
                }
            }
        }
    }

    private func renderedCommentAttributedString(for comment: CommentDTO) -> AttributedString {
        let html = comment.contentHtml.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !html.isEmpty else {
            return AttributedString(comment.contentText)
        }
        // Convert <br> to newlines and <a href="url">label</a> to markdown links so
        // SwiftUI renders clickable links cleanly without raw HTML tags.
        var md = html
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<a\s+[^>]*href=\"([^\"]+)\"[^>]*>(.*?)</a>"#, with: "[$2]($1)", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if md.isEmpty {
            md = comment.contentText
        }
        if let parsed = try? AttributedString(
            markdown: md,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return parsed
        }
        return AttributedString(comment.contentText)
    }

    private func refreshComments() async {
        isRefreshing = true
        commentsError = nil
        defer { isRefreshing = false }
        do {
            comments = try await client.fetchComments(
                gid: gid,
                token: token,
                galleryUrl: galleryUrl,
                useCacheIfAvailable: false
            )
        } catch {
            commentsError = error.localizedDescription
        }
    }

    private func submitComment() async {
        let trimmed = newCommentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isPosting = true
        defer { isPosting = false }
        do {
            let response = try await client.postComment(
                gid: gid,
                token: token,
                content: trimmed,
                galleryUrl: galleryUrl
            )
            if response.ok {
                newCommentText = ""
                await refreshComments()
                client.showLocalToast(client.t("commentPosted"))
            } else {
                client.showLocalToast(response.errorMessage ?? client.t("commentFailed"))
            }
        } catch {
            client.showLocalToast("\(client.t("commentFailed")): \(error.localizedDescription)")
        }
    }

    private func vote(comment: CommentDTO, isUp: Bool) async {
        do {
            let response = try await client.voteComment(
                gid: gid,
                token: token,
                commentId: comment.id,
                isVoteUp: isUp,
                galleryUrl: galleryUrl
            )
            if let idx = comments.firstIndex(where: { $0.id == comment.id }) {
                let old = comments[idx]
                let newScore = response.score.map { $0 >= 0 ? "+\($0)" : "\($0)" } ?? old.score
                comments[idx] = CommentDTO(
                    id: old.id,
                    username: old.username,
                    score: newScore,
                    contentText: old.contentText,
                    contentHtml: old.contentHtml,
                    time: old.time,
                    lastEditTime: old.lastEditTime,
                    fromMe: old.fromMe,
                    votedUp: response.votedUp,
                    votedDown: response.votedDown
                )
            }
        } catch {
            client.showLocalToast("\(client.t("voteFailed")): \(error.localizedDescription)")
        }
    }
}

/// Native Archive download confirmation & options sheet displaying total spendable
/// Credits & GP across the Account Pool and which account slot will be used first.
@available(iOS 26.0, macOS 26.0, *)
private struct ArchiveDownloadOptionsSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let gallery: GalleryDTO
    let initialTotalCredits: Int?
    let initialTotalGp: Int?
    let initialPreferredAccount: String?
    let onSelect: (Bool, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pool: AccountPoolSnapshotDTO?

    private var totalCredits: Int? {
        pool?.totalAvailableCredits ?? initialTotalCredits
    }

    private var totalGp: Int? {
        pool?.totalAvailableGp ?? initialTotalGp
    }

    private var preferredAccount: String? {
        pool?.preferredArchiveAccount ?? initialPreferredAccount
    }

    var body: some View {
        let l10n = client.l10n
        NavigationStack {
            JHSettingsForm {
                Section(l10n.t("accountPool")) {
                    LabeledContent(l10n.t("accountPoolTotalSpendable")) {
                        Text("\(totalCredits.map { $0.formatted() } ?? "—") \(l10n.t("accountPoolCredits")) · \(totalGp.map { $0.formatted() } ?? "—") \(l10n.t("accountPoolGP"))")
                            .font(.subheadline.monospacedDigit())
                    }
                    if let preferred = preferredAccount, !preferred.isEmpty {
                        LabeledContent(l10n.t("accountPoolPreferredArchiveAccount"), value: preferred)
                    }
                }

                Section(l10n.t("archive")) {
                    Button {
                        onSelect(true, false)
                    } label: {
                        Label(l10n.t("downloadArchiveOriginal"), systemImage: "archivebox.fill")
                    }

                    Button {
                        onSelect(false, false)
                    } label: {
                        Label(l10n.t("downloadArchiveResample"), systemImage: "archivebox")
                    }

                    Button {
                        onSelect(true, true)
                    } label: {
                        Label(l10n.t("downloadArchiveBot"), systemImage: "bolt.circle")
                    }

                    NavigationLink {
                        HHDownloadContentView(client: client, gallery: gallery) {
                            dismiss()
                        }
                    } label: {
                        Label(l10n.t("hhDownload"), systemImage: "server.rack")
                    }
                }
            }
            .navigationTitle(l10n.t("archive"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { dismiss() }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium])
        .task {
            if let loaded = try? await client.getAccountPool() {
                pool = loaded
            }
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct HHDownloadContentView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let gallery: GalleryDTO
    let onDone: () -> Void

    @State private var hhInfo: GalleryHHInfoDTO?
    @State private var isLoading = true
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        let l10n = client.l10n
        Group {
            if isLoading && hhInfo == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, hhInfo == nil {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button(l10n.t("retry")) {
                        Task { await loadHHInfo() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let hhInfo {
                JHSettingsForm {
                    if hhInfo.gpCount != nil || hhInfo.creditCount != nil {
                        Section(l10n.t("accountPool")) {
                            LabeledContent(l10n.t("accountPoolTotalSpendable")) {
                                Text("\(hhInfo.creditCount.map { $0.formatted() } ?? "—") \(l10n.t("accountPoolCredits")) · \(hhInfo.gpCount.map { $0.formatted() } ?? "—") \(l10n.t("accountPoolGP"))")
                                    .font(.subheadline.monospacedDigit())
                            }
                        }
                    }

                    Section {
                        ForEach(hhInfo.archives) { archive in
                            Button {
                                guard let resolution = archive.resolution else { return }
                                Task { await startDownload(archivePageUrl: hhInfo.archivePageUrl, resolution: resolution) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(archive.resolutionDesc)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(archive.resolution == nil ? .secondary : .primary)
                                        Text(archive.size.replacingOccurrences(of: " ", with: ""))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(archive.resolution == nil ? l10n.t("hhResolutionUnavailable") : archive.cost)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(archive.resolution == nil || isSubmitting)
                        }
                    } header: {
                        Text(l10n.t("hhDownload"))
                    } footer: {
                        Text(l10n.t("hhDownloadHint"))
                    }
                }
            }
        }
        .navigationTitle(l10n.t("hhDownload"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await loadHHInfo()
        }
    }

    private func loadHHInfo() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            hhInfo = try await client.getGalleryHHInfo(
                gid: gallery.gid,
                token: gallery.token,
                galleryUrl: gallery.galleryUrl
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startDownload(archivePageUrl: String, resolution: String) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result = try await client.startGalleryHHDownload(
                archivePageUrl: archivePageUrl,
                resolution: resolution
            )
            client.showLocalToast(result.message)
            onDone()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct GalleryTorrentsSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let gallery: GalleryDTO

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var torrents: [GalleryTorrentDTO] = []
    @State private var tasks: [Aria2TorrentTaskDTO] = []
    @State private var aria2Available: Bool = false
    @State private var isLoading: Bool = true
    @State private var busyKey: String?
    @State private var errorMessage: String?

    private var latestTorrents: [GalleryTorrentDTO] {
        torrents.filter { !$0.outdated }
    }

    private var outdatedTorrents: [GalleryTorrentDTO] {
        torrents.filter(\.outdated)
    }

    var body: some View {
        let l10n = client.l10n
        NavigationStack {
            Group {
                if isLoading && torrents.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, torrents.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button(l10n.t("retry")) {
                            Task { await loadAll() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if torrents.isEmpty && tasks.isEmpty {
                    ContentUnavailableView(l10n.t("noTorrents"), systemImage: "arrow.down.doc")
                } else {
                    JHSettingsForm {
                        #if os(macOS)
                        if !aria2Available {
                            Section {
                                Label(l10n.t("aria2UnavailableHint"), systemImage: "info.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        #endif

                        if !tasks.isEmpty {
                            Section(l10n.t("torrentTasks")) {
                                ForEach(tasks) { task in
                                    torrentTaskRow(task, l10n: l10n)
                                }
                            }
                        }

                        if !latestTorrents.isEmpty {
                            Section(l10n.t("latestTorrents")) {
                                ForEach(latestTorrents) { torrent in
                                    torrentRow(torrent, l10n: l10n)
                                }
                            }
                        }

                        if !outdatedTorrents.isEmpty {
                            Section(l10n.t("outdatedTorrents")) {
                                ForEach(outdatedTorrents) { torrent in
                                    torrentRow(torrent, l10n: l10n)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(l10n.t("torrentsCount"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await loadAll() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium, .large])
        .task {
            await loadAll()
        }
        .task(id: tasks.map { "\($0.gid):\($0.status)" }.joined(separator: ",")) {
            guard tasks.contains(where: { $0.status == "active" || $0.status == "waiting" }) else {
                return
            }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await refreshTasks()
        }
    }

    private func torrentTaskRow(_ task: Aria2TorrentTaskDTO, l10n: JHL10n) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(task.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Text(task.status)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            if task.totalBytes > 0 {
                ProgressView(value: task.progress)
            }

            HStack(spacing: 8) {
                Text("\(formatBytes(task.completedBytes)) / \(formatBytes(task.totalBytes))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                if task.downloadSpeed > 0 {
                    Text("\(formatBytes(task.downloadSpeed))/s")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tint)
                }
                Spacer()
                if task.status == "active" || task.status == "waiting" {
                    Button {
                        Task { await controlTask(task.gid, action: "pause") }
                    } label: {
                        Image(systemName: "pause.circle")
                    }
                    .buttonStyle(.borderless)
                } else if task.status == "paused" {
                    Button {
                        Task { await controlTask(task.gid, action: "resume") }
                    } label: {
                        Image(systemName: "play.circle")
                    }
                    .buttonStyle(.borderless)
                }
                #if os(macOS)
                if !task.saveDir.isEmpty {
                    Button {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: task.saveDir)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .help(l10n.t("revealInFinder"))
                }
                #endif
                Button(role: .destructive) {
                    Task { await controlTask(task.gid, action: "remove") }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }

            if let errorMessage = task.errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private func torrentRow(_ torrent: GalleryTorrentDTO, l10n: JHL10n) -> some View {
        let isBusy = busyKey == torrent.id
        return VStack(alignment: .leading, spacing: 6) {
            Text(torrent.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(torrent.outdated ? .secondary : .primary)

            HStack(spacing: 10) {
                Label("\(torrent.seeds)/\(torrent.peers)", systemImage: "person.2")
                Label("\(torrent.downloads)", systemImage: "arrow.down")
                Text(torrent.size)
                if !torrent.postTime.isEmpty {
                    Text(torrent.postTime)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            HStack(spacing: 8) {
                #if os(macOS)
                if aria2Available {
                    Button {
                        Task { await startAria2ContentDownload(torrent) }
                    } label: {
                        Label(l10n.t("downloadTorrentResources"), systemImage: "bolt.horizontal.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isBusy)
                }
                #endif

                Button {
                    Task { await downloadTorrentFile(torrent) }
                } label: {
                    Label(l10n.t("downloadTorrentFile"), systemImage: "arrow.down.doc")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)

                Button {
                    copyMagnet(torrent.magnetUrl)
                } label: {
                    Label(l10n.t("copyMagnetLink"), systemImage: "link")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let url = URL(string: torrent.normalizedTorrentUrl) {
                    Button {
                        openURL(url)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel(l10n.t("openExternally"))
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func loadAll() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let res = try await client.getGalleryTorrents(gid: gallery.gid, token: gallery.token)
            torrents = res.torrents
            aria2Available = res.aria2Available
        } catch {
            errorMessage = error.localizedDescription
        }
        await refreshTasks()
    }

    private func refreshTasks() async {
        if let res = try? await client.listTorrentTasks() {
            aria2Available = res.aria2Available
            tasks = res.tasks
        }
    }

    private func downloadTorrentFile(_ torrent: GalleryTorrentDTO) async {
        busyKey = torrent.id
        defer { busyKey = nil }
        do {
            let res = try await client.downloadTorrentFile(
                torrentUrl: torrent.torrentUrl,
                title: torrent.title,
                gid: gallery.gid
            )
            client.showLocalToast("\(client.t("torrentFileSaved")): \((res.filePath as NSString).lastPathComponent)")
            #if os(macOS)
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: res.filePath)])
            #endif
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func startAria2ContentDownload(_ torrent: GalleryTorrentDTO) async {
        busyKey = torrent.id
        defer { busyKey = nil }
        do {
            _ = try await client.downloadTorrentContent(
                title: torrent.title,
                torrentUrl: torrent.torrentUrl,
                magnetUrl: torrent.magnetUrl,
                gid: gallery.gid
            )
            client.showLocalToast(client.t("torrentTaskStarted"))
            await refreshTasks()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func controlTask(_ gid: String, action: String) async {
        do {
            _ = try await client.controlTorrentTask(gid: gid, action: action)
            await refreshTasks()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func copyMagnet(_ magnet: String) {
        guard !magnet.isEmpty else { return }
        #if os(iOS)
        UIPasteboard.general.string = magnet
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(magnet, forType: .string)
        #endif
        client.showLocalToast(client.t("magnetCopied"))
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}
