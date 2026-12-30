import SwiftUI

/// Segmented Downloads manager (Galleries + Local + LAN / Archives / Bookmarks) with live progress updates,
/// group filters, pause/resume/retry/redownload/delete/move-group actions, local refresh,
/// Reader launch, and dedicated `DownloadSearchView`.
@available(iOS 26.0, macOS 26.0, *)
public struct DownloadsView: View {
    public enum Segment: String, CaseIterable, Identifiable {
        case galleries = "Galleries"
        case archives = "Archives"
        case bookmarks = "Bookmarks"

        public var id: String { rawValue }
    }

    public enum SortOrder: String, CaseIterable, Identifiable {
        case newest
        case title
        case pages

        public var id: String { rawValue }
    }

    private enum ReadFilter: String, CaseIterable {
        case all, read, unread
    }

    private enum LocalSort: String, CaseIterable {
        case name, lastModified
    }

    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var bookmarkGalleries: [BookmarkGalleryDTO] = []
    @State private var bookmarkError = false
    @State private var summaryLoad = DownloadsRequestGeneration()
    @State private var bookmarkLoad = DownloadsRequestGeneration()
    @State private var lanLoad = DownloadsRequestGeneration()
    @State private var lanGroups: [LanDownloadGroup] = []
    @State private var lanEnabled = false
    @State private var hasTrustedLanPeers = false
    @State private var lanError = false

    private struct LanDownloadGroup: Identifiable {
        let id: String
        let name: String
        let galleries: [GalleryDTO]
    }

    @State private var segment: Segment = .galleries
    @State private var sortOrder: SortOrder = .newest
    @State private var readFilter: ReadFilter = .all
    @State private var localSort: LocalSort = .name
    @State private var summary: DownloadSummaryDTO = .empty
    @State private var availableGroups: [String] = []
    @State private var selectedGroup: String? = nil
    @State private var isLoading: Bool = true
    @State private var isRefreshingLocal: Bool = false
    @State private var isChangingGroup: Bool = false
    @State private var errorMessage: String?

    @State private var moveGroupTarget: DownloadedGalleryDTO?
    @State private var customGroupName: String = ""
    @State private var pendingDeleteGallery: DownloadedGalleryDTO?
    @State private var pendingReDownloadGallery: DownloadedGalleryDTO?
    @State private var pendingDeleteArchive: DownloadedArchiveDTO?
    @State private var materializingCachedGids: Set<Int> = []

    public init(client: JHenTaiBridgeClient, navModel: JHenTaiNavigationModel) {
        self.client = client
        self.navModel = navModel
    }

    public var body: some View {
        let l10n = client.l10n
        let groups = availableGroups.isEmpty ? summary.groups : availableGroups

        VStack(spacing: 0) {
            Picker(l10n.t("download"), selection: $segment) {
                Text(l10n.t("galleries")).tag(Segment.galleries)
                Text(l10n.t("archives")).tag(Segment.archives)
                Text(l10n.t("bookmarks")).tag(Segment.bookmarks)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Group {
                if isLoading && summary == .empty && segment != .bookmarks {
                    ProgressView(l10n.t("loading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, summary == .empty, segment != .bookmarks {
                    ContentUnavailableView {
                        Label(l10n.t("unableToLoad"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button(l10n.t("retry")) {
                            Task { await loadSummary() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    segmentContent
                        .transition(.opacity)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: segment)
                }
            }
        }
        .navigationTitle(selectedGroup.map { "\(l10n.t("download")) · \($0)" } ?? l10n.t("download"))
        .toolbar {
            #if os(macOS)
            let showsDownloadsToolbar = navModel.activeReaderRequest == nil && navModel.detailPath.isEmpty
            #else
            let showsDownloadsToolbar = true
            #endif
            if showsDownloadsToolbar {
                ToolbarItemGroup(placement: .automatic) {
                    NavigationLink {
                        DownloadSearchView(client: client, navModel: navModel)
                    } label: {
                        Label(l10n.t("searchDownloads"), systemImage: "magnifyingglass")
                    }

                    if segment == .galleries || segment == .archives {
                        Menu {
                            Button {
                                Task { await pauseAll() }
                            } label: {
                                Label(l10n.t("pauseAll"), systemImage: "pause.circle")
                            }
                            Button {
                                Task { await resumeAll() }
                            } label: {
                                Label(l10n.t("resumeAll"), systemImage: "play.circle")
                            }

                            Divider()

                            Picker(l10n.t("sortBy"), selection: $sortOrder) {
                                Text(l10n.t("sortNewest")).tag(SortOrder.newest)
                                Text(l10n.t("sortTitle")).tag(SortOrder.title)
                                Text(l10n.t("sortPages")).tag(SortOrder.pages)
                            }

                            if segment == .galleries {
                                Picker(l10n.t("readingProgressFilter"), selection: $readFilter) {
                                    ForEach(ReadFilter.allCases, id: \.self) { filter in
                                        Text(l10n.t("downloadReadFilter_\(filter.rawValue)")).tag(filter)
                                    }
                                }
                                if !summary.localGalleries.isEmpty {
                                    Picker(l10n.t("sortBy"), selection: $localSort) {
                                        Text(l10n.t("sortByName")).tag(LocalSort.name)
                                        Text(l10n.t("sortByLastModified")).tag(LocalSort.lastModified)
                                    }
                                }
                                Button {
                                    Task { await refreshLocal() }
                                } label: {
                                    Label(l10n.t("scanLocalGalleries"), systemImage: "arrow.clockwise")
                                }
                                .disabled(isRefreshingLocal)
                            }

                            if !groups.isEmpty {
                                Divider()
                                Picker(l10n.t("group"), selection: $selectedGroup) {
                                    Text(l10n.t("allGroups")).tag(String?.none)
                                    ForEach(groups, id: \.self) { group in
                                        Text(group).tag(String?.some(group))
                                    }
                                }
                            }
                        } label: {
                            Label(
                                selectedGroup ?? l10n.t("filter"),
                                systemImage: selectedGroup == nil
                                    ? "ellipsis.circle"
                                    : "line.3.horizontal.decrease.circle.fill"
                            )
                        }
                    }
                }
            }
        }
        .sheet(item: $moveGroupTarget.gated(by: client.isLocked)) { gallery in
            moveGroupSheet(for: gallery)
        }
        .confirmationDialog(
            l10n.t("confirmDeleteTitle"),
            isPresented: Binding(
                get: { !client.isLocked && (pendingDeleteGallery != nil || pendingDeleteArchive != nil) },
                set: { if !$0 { pendingDeleteGallery = nil; pendingDeleteArchive = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(l10n.t("delete"), role: .destructive) {
                if let g = pendingDeleteGallery {
                    pendingDeleteGallery = nil
                    Task { await deleteGallery(g) }
                } else if let a = pendingDeleteArchive {
                    pendingDeleteArchive = nil
                    Task { await deleteArchive(a) }
                }
            }
            Button(l10n.t("cancel"), role: .cancel) {
                pendingDeleteGallery = nil
                pendingDeleteArchive = nil
            }
        } message: {
            Text(l10n.t("confirmDeleteMessage"))
        }
        .confirmationDialog(
            l10n.t("reDownload"),
            isPresented: Binding(
                get: { !client.isLocked && pendingReDownloadGallery != nil },
                set: { if !$0 { pendingReDownloadGallery = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingReDownloadGallery
        ) { item in
            Button(l10n.t("reDownload"), role: .destructive) {
                pendingReDownloadGallery = nil
                Task { await reDownloadGallery(item) }
            }
            Button(l10n.t("cancel"), role: .cancel) {
                pendingReDownloadGallery = nil
            }
        } message: { _ in
            Text(l10n.t("reDownloadConfirm"))
        }
        .task { await loadSummary() }
        .task(id: segment) {
            if segment == .galleries { await loadLanGalleries() }
            if segment == .bookmarks { await loadBookmarkGalleries() }
        }
        .onReceive(client.$lastSettingsChange) { change in
            guard change?.section == "lan" else { return }
            _ = lanLoad.begin()
            lanGroups = []
            lanEnabled = false
            hasTrustedLanPeers = false
            lanError = false
            if segment == .galleries { Task { await loadLanGalleries() } }
        }
        .onChange(of: navModel.activeReaderRequest?.id) { _, requestID in
            guard requestID == nil else { return }
            if segment == .bookmarks {
                Task { await loadBookmarkGalleries() }
            } else if segment == .galleries {
                Task { await loadSummary() }
            }
        }
    }

    @ViewBuilder
    private var segmentContent: some View {
        let l10n = client.l10n
        switch segment {
        case .galleries:
            let downloadedItems = sortedGalleries(summary.galleries.filter { item in
                guard selectedGroup == nil || item.group == selectedGroup else { return false }
                guard readFilter != .all else { return true }
                let status = client.liveDownloadProgress(kind: "gallery", gid: item.gid, summaryStatus: item.status)?.status ?? item.status
                return status == "downloaded" && ((item.readIndex != nil) == (readFilter == .read))
            })
            let localItems = summary.localGalleries.sorted { lhs, rhs in
                let left = lhs.modifiedMillis ?? 0
                let right = rhs.modifiedMillis ?? 0
                if localSort == .lastModified && left != right { return left > right }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            let cachedItems = summary.cachedGalleries ?? []
            let hasOtherSections = !localItems.isEmpty || !cachedItems.isEmpty || !lanGroups.isEmpty || lanError

            if downloadedItems.isEmpty && localItems.isEmpty && cachedItems.isEmpty && lanGroups.isEmpty && !lanError {
                ScrollView {
                    ContentUnavailableView(
                        l10n.t("noDownloadedGalleries"),
                        systemImage: "arrow.down.circle",
                        description: Text(l10n.t("noDownloadedGalleriesHint"))
                    )
                    .padding(.top, 48)
                }
                .refreshable {
                    await loadSummary()
                    await loadLanGalleries()
                }
            } else {
                List {
                    if !downloadedItems.isEmpty {
                        Section {
                            ForEach(downloadedItems) { item in
                                downloadedGalleryRow(item)
                                    .galleryZoomSource(id: item.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        navModel.openReader(
                                            ReaderLaunchRequest(
                                                source: .downloaded,
                                                gid: item.gid,
                                                token: item.token,
                                                title: item.title,
                                                pageCount: item.pageCount
                                            )
                                        )
                                    }
                                    .contextMenu {
                                        galleryContextMenu(item)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button(role: .destructive) {
                                            pendingDeleteGallery = item
                                        } label: {
                                            Label(l10n.t("delete"), systemImage: "trash")
                                        }
                                        Button {
                                            customGroupName = item.group
                                            moveGroupTarget = item
                                        } label: {
                                            Label(l10n.t("group"), systemImage: "folder")
                                        }
                                        .tint(.indigo)
                                    }
                            }
                        } header: {
                            if hasOtherSections {
                                Text("\(l10n.t("galleries")) (\(downloadedItems.count))")
                            }
                        }
                    }

                    if !localItems.isEmpty {
                        Section("\(l10n.t("localDeviceGalleries")) (\(localItems.count))") {
                            ForEach(localItems) { item in
                                Button {
                                    navModel.openReader(ReaderLaunchRequest(
                                        source: .local, localPath: item.path,
                                        title: item.title, pageCount: item.pageCount
                                    ))
                                } label: {
                                    HStack(spacing: 12) {
                                        EHNativeImage(url: nil, localPath: item.coverPath, maxPixelSize: 220)
                                            .frame(width: 64, height: 90)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                            Text(item.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        .foregroundStyle(.primary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !cachedItems.isEmpty {
                        Section("\(l10n.t("cachedGalleries")) (\(cachedItems.count))") {
                            ForEach(cachedItems) { item in
                                cachedGalleryRow(item)
                            }
                        }
                    }

                    ForEach(lanGroups) { group in
                        Section("\(client.t("lanSharedGalleries")) · \(group.name)") {
                            ForEach(group.galleries) { gallery in
                                Button {
                                    navModel.openReader(ReaderLaunchRequest(
                                        source: .lan, sourceDeviceId: gallery.sourceDeviceId ?? group.id,
                                        gid: gallery.gid, token: gallery.token, galleryUrl: gallery.galleryUrl,
                                        title: gallery.title, pageCount: gallery.pageCount
                                    ))
                                } label: {
                                    HStack(spacing: 12) {
                                        EHNativeImage(url: gallery.coverUrl, localPath: gallery.coverPath, galleryId: gallery.gid, maxPixelSize: 220)
                                            .frame(width: 64, height: 90)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(gallery.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                            Text("\(gallery.pageCount ?? 0) \(client.t("pagesUnit"))")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        .foregroundStyle(.primary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if lanError {
                        Section {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(client.t("unableToLoad"))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                Button(client.t("retry")) {
                                    Task { await loadLanGalleries() }
                                }
                            }
                        }
                    } else if lanEnabled && lanGroups.isEmpty {
                        Section {
                            Text(client.t(hasTrustedLanPeers ? "lanNoSharedGalleries" : "lanNoConnectedPeers"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .refreshable {
                    await loadSummary()
                    await loadLanGalleries()
                }
            }

        case .archives:
            let items = sortedArchives(summary.archives.filter { selectedGroup == nil || $0.group == selectedGroup })
            if items.isEmpty {
                ScrollView {
                    ContentUnavailableView(
                        l10n.t("noDownloadedArchives"),
                        systemImage: "archivebox",
                        description: Text(l10n.t("noDownloadedArchivesHint"))
                    )
                    .padding(.top, 48)
                }
                .refreshable { await loadSummary() }
            } else {
                List(items) { item in
                    downloadedArchiveRow(item)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            navModel.openReader(
                                ReaderLaunchRequest(
                                    source: .archive,
                                    gid: item.gid,
                                    token: item.token,
                                    title: item.title,
                                    pageCount: item.pageCount
                                )
                            )
                        }
                        .contextMenu {
                            archiveContextMenu(item)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDeleteArchive = item
                            } label: {
                                Label(l10n.t("delete"), systemImage: "trash")
                            }
                        }
                }
                .refreshable { await loadSummary() }
            }

        case .bookmarks:
            bookmarksContent
        }
    }

    private var bookmarksContent: some View {
        Group {
            if bookmarkError {
                ContentUnavailableView {
                    Label(client.t("unableToLoad"), systemImage: "exclamationmark.triangle")
                } actions: {
                    Button(client.t("retry")) { Task { await loadBookmarkGalleries() } }
                        .buttonStyle(.borderedProminent)
                }
            } else if bookmarkGalleries.isEmpty {
                ContentUnavailableView(client.t("noBookmarks"), systemImage: "bookmark")
            } else {
                bookmarkList
            }
        }
    }

    private var bookmarkList: some View {
        List {
            ForEach(bookmarkGalleries) { gallery in
                VStack(alignment: .leading, spacing: 10) {
                    Button { openBookmarkedGallery(gallery) } label: {
                        HStack(spacing: 12) {
                            EHNativeImage(url: gallery.coverUrl, localPath: gallery.coverPath, galleryId: gallery.gid, maxPixelSize: 220)
                                .frame(width: 64, height: 90)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(gallery.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text(client.t("bookmarkCount").replacingOccurrences(of: "{count}", with: String(gallery.pageIndices.count)))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(gallery.pageIndices, id: \.self) { page in
                                Button(client.l10n.pageLabel(page)) { openBookmarkedGallery(gallery, pageIndex: page) }
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .refreshable { await loadBookmarkGalleries() }
    }

    private func openBookmarkedGallery(_ gallery: BookmarkGalleryDTO, pageIndex: Int? = nil) {
        guard let request = gallery.launchRequest(pageIndex: pageIndex) else {
            client.showLocalToast(client.t("bookmarkUnavailable"))
            return
        }
        navModel.openReader(request)
    }

    private func loadBookmarkGalleries() async {
        let generation = bookmarkLoad.begin()
        do {
            let response = try await client.getBookmarkGalleries()
            guard bookmarkLoad.accepts(generation), !Task.isCancelled else { return }
            bookmarkGalleries = response.galleries
            bookmarkError = false
        } catch {
            if bookmarkLoad.accepts(generation), !Task.isCancelled {
                bookmarkGalleries = []
                bookmarkError = true
            }
        }
    }

    private func loadLanGalleries() async {
        let generation = lanLoad.begin()
        do {
            let status = try await client.getLanStatus()
            guard lanLoad.accepts(generation), !Task.isCancelled else { return }
            var groups: [LanDownloadGroup] = []
            var hadError = false
            if status.enabled {
                for peer in status.peers where peer.trusted {
                    do {
                        let result = try await client.fetchLanPeerGalleries(peerId: peer.peerId)
                        if !result.galleries.isEmpty {
                            groups.append(LanDownloadGroup(id: peer.peerId, name: peer.name, galleries: result.galleries))
                        }
                    } catch { hadError = true }
                    guard lanLoad.accepts(generation), !Task.isCancelled else { return }
                }
            }
            lanEnabled = status.enabled
            hasTrustedLanPeers = status.peers.contains { $0.trusted }
            lanGroups = groups
            lanError = hadError
        } catch {
            if lanLoad.accepts(generation), !Task.isCancelled {
                lanGroups = []
                lanError = true
            }
        }
    }

    // MARK: - Context Menus

    @ViewBuilder
    private func galleryContextMenu(_ item: DownloadedGalleryDTO) -> some View {
        let l10n = client.l10n
        Button {
            navModel.openReader(
                ReaderLaunchRequest(
                    source: .downloaded,
                    gid: item.gid,
                    token: item.token,
                    title: item.title,
                    pageCount: item.pageCount
                )
            )
        } label: {
            Label(l10n.t("readNow"), systemImage: "book.fill")
        }

        Button {
            let host = client.bootstrapState.site == "EX" ? "https://exhentai.org" : "https://e-hentai.org"
            navModel.openGallery(
                GalleryDTO(
                    gid: item.gid,
                    token: item.token,
                    galleryUrl: "\(host)/g/\(item.gid)/\(item.token)/",
                    title: item.title,
                    category: item.category,
                    coverUrl: item.coverUrl,
                    coverPath: item.coverPath,
                    pageCount: item.pageCount
                )
            )
        } label: {
            Label(l10n.t("galleryDetails"), systemImage: "info.circle")
        }

        Divider()

        let status = client.liveDownloadProgress(kind: "gallery", gid: item.gid, summaryStatus: item.status)?.status ?? item.status
        if status != "downloaded" {
            Button {
                Task { await pauseOrResumeGallery(item) }
            } label: {
                let isPaused = status.lowercased().contains("pause")
                Label(isPaused ? l10n.t("resume") : l10n.t("pause"), systemImage: isPaused ? "play.fill" : "pause.fill")
            }

            Button {
                Task { await retryGallery(item) }
            } label: {
                Label(l10n.t("retry"), systemImage: "arrow.clockwise")
            }
        }

        if status == "downloaded" {
            Button {
                Task {
                    do {
                        if let count = try await client.repairGallery(gid: item.gid) {
                            client.showLocalToast(count == 0 ? l10n.t("noBrokenImages")
                                : l10n.t("queuedBrokenImages").replacingOccurrences(of: "@count", with: String(count)))
                        }
                        await loadSummary()
                    } catch {
                        client.showLocalToast(error.localizedDescription)
                    }
                }
            } label: {
                Label(l10n.t("repairBrokenImages"), systemImage: "wrench")
            }
        }

        Button {
            pendingReDownloadGallery = item
        } label: {
            Label(l10n.t("reDownload"), systemImage: "arrow.triangle.2.circlepath")
        }

        Button {
            customGroupName = item.group
            moveGroupTarget = item
        } label: {
            Label(l10n.t("moveToGroup"), systemImage: "folder")
        }

        Divider()

        Button(role: .destructive) {
            pendingDeleteGallery = item
        } label: {
            Label(l10n.t("delete"), systemImage: "trash")
        }
    }

    @ViewBuilder
    private func archiveContextMenu(_ item: DownloadedArchiveDTO) -> some View {
        let l10n = client.l10n
        Button {
            navModel.openReader(
                ReaderLaunchRequest(
                    source: .archive,
                    gid: item.gid,
                    token: item.token,
                    title: item.title,
                    pageCount: item.pageCount
                )
            )
        } label: {
            Label(l10n.t("readArchive"), systemImage: "book.fill")
        }

        let live = client.liveDownloadProgress(kind: "archive", gid: item.gid, summaryStatus: item.status)
        let status = live?.status ?? item.status
        if (live?.progress ?? item.progress) < 1.0 && !status.lowercased().contains("completed") {
            Button {
                Task { await pauseOrResumeArchive(item) }
            } label: {
                let isPaused = status.lowercased().contains("pause")
                Label(isPaused ? l10n.t("resume") : l10n.t("pause"), systemImage: isPaused ? "play.fill" : "pause.fill")
            }
        }

        Divider()

        Button(role: .destructive) {
            pendingDeleteArchive = item
        } label: {
            Label(l10n.t("deleteArchive"), systemImage: "trash")
        }
    }

    // MARK: - Rows

    private func downloadedGalleryRow(_ item: DownloadedGalleryDTO) -> some View {
        let live = client.liveDownloadProgress(kind: "gallery", gid: item.gid, summaryStatus: item.status)
        let progress = live?.progress ?? item.progress
        let downloaded = live?.downloadedCount ?? item.downloadedCount
        let total = live?.totalCount ?? item.pageCount
        let status = live?.status ?? item.status
        let speed = live?.speed ?? item.speed
        let isPaused = status.lowercased().contains("pause")
        let isDone = status == "downloaded"
        let showGroupTag = !item.group.isEmpty && item.group.lowercased() != "default"

        return HStack(alignment: .top, spacing: 12) {
            EHNativeImage(
                url: item.coverUrl,
                localPath: item.coverPath,
                galleryId: item.gid,
                maxPixelSize: 360
            )
            .frame(width: 68, height: 96)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)

                if isDone {
                    HStack(spacing: 6) {
                        Text("\(item.category) · \(total) \(client.t("pagesUnit"))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if showGroupTag {
                            Text(item.group)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(item.readIndex.map { "\(min($0 + 1, total))/\(total)" } ?? client.t("downloadReadFilter_unread"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 6) {
                        CategoryBadge(category: item.category)
                        Text(client.l10n.downloadStatus(status))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let speed, !speed.isEmpty {
                            Text(speed)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            Task { await pauseOrResumeGallery(item) }
                        } label: {
                            Image(systemName: isPaused ? "play.circle.fill" : "pause.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.tint)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(client.t(isPaused ? "resumeDownload" : "pauseDownload"))
                    }

                    ProgressView(value: progress)
                        .tint(.accentColor)

                    HStack {
                        Text("\(downloaded) / \(total) \(client.t("pagesUnit"))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if showGroupTag {
                            Text(item.group)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func downloadedArchiveRow(_ item: DownloadedArchiveDTO) -> some View {
        let live = client.liveDownloadProgress(kind: "archive", gid: item.gid, summaryStatus: item.status)
        let progress = live?.progress ?? item.progress
        let status = live?.status ?? item.status
        let speed = live?.speed ?? item.speed
        let isPaused = status.lowercased().contains("pause")
        let isDone = progress >= 1.0 || status.lowercased().contains("completed")
        let showGroupTag = !item.group.isEmpty && item.group.lowercased() != "default"

        return HStack(alignment: .top, spacing: 12) {
            EHNativeImage(
                url: item.coverUrl,
                localPath: item.coverPath,
                galleryId: item.gid,
                maxPixelSize: 360
            )
            .frame(width: 68, height: 96)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)

                if isDone {
                    HStack(spacing: 6) {
                        Text("\(item.category) · \(item.pageCount) \(client.t("pagesUnit"))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if showGroupTag {
                            Text(item.group)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        CategoryBadge(category: item.category)
                        Text(client.l10n.downloadStatus(status))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let speed, !speed.isEmpty {
                            Text(speed)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            Task { await pauseOrResumeArchive(item) }
                        } label: {
                            Image(systemName: isPaused ? "play.circle.fill" : "pause.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.tint)
                                .jhTouchTarget(outset: 11)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(client.t(isPaused ? "resumeDownload" : "pauseDownload"))
                    }

                    ProgressView(value: progress)
                        .tint(.accentColor)

                    HStack {
                        let counts = ArchiveDownloadByteLabel.counts(
                            summaryDownloaded: item.downloadedBytes,
                            summaryTotal: item.size,
                            live: live
                        )
                        Text("\(ByteCountFormatter.string(fromByteCount: Int64(counts.downloaded), countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: Int64(counts.total), countStyle: .file))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if showGroupTag {
                            Text(item.group)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Move Group Sheet

    private func moveGroupSheet(for gallery: DownloadedGalleryDTO) -> some View {
        let l10n = client.l10n
        let groups = availableGroups.isEmpty ? summary.groups : availableGroups
        return NavigationStack {
            JHSettingsForm {
                if !groups.isEmpty {
                    Section(l10n.t("existingGroups")) {
                        ForEach(groups, id: \.self) { group in
                            Button {
                                Task { await performChangeGroup(gallery: gallery, group: group) }
                            } label: {
                                HStack {
                                    Text(group)
                                    Spacer()
                                    if group == gallery.group {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(isChangingGroup)
                        }
                    }
                }

                Section(l10n.t("newGroup")) {
                    TextField(l10n.t("groupName"), text: $customGroupName)
                    Button("\(l10n.t("moveToGroup")): \(customGroupName)") {
                        let trimmed = customGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        Task { await performChangeGroup(gallery: gallery, group: trimmed) }
                    }
                    .disabled(isChangingGroup || customGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle(l10n.t("moveToGroup"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { moveGroupTarget = nil }
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium])
    }

    // MARK: - Sorting & Bridge Mutations

    private func sortedGalleries(_ list: [DownloadedGalleryDTO]) -> [DownloadedGalleryDTO] {
        switch sortOrder {
        case .newest:
            return list.sorted { $0.insertTime > $1.insertTime }
        case .title:
            return list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .pages:
            return list.sorted { $0.pageCount > $1.pageCount }
        }
    }

    private func sortedArchives(_ list: [DownloadedArchiveDTO]) -> [DownloadedArchiveDTO] {
        switch sortOrder {
        case .newest:
            return list.sorted { $0.insertTime > $1.insertTime }
        case .title:
            return list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .pages:
            return list.sorted { $0.pageCount > $1.pageCount }
        }
    }

    private func pauseAll() async {
        do {
            _ = try await client.pauseAllDownloads()
            await loadSummary()
            client.showLocalToast(client.t("pausedAllDownloads"))
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func resumeAll() async {
        do {
            _ = try await client.resumeAllDownloads()
            await loadSummary()
            client.showLocalToast(client.t("resumedAllDownloads"))
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func loadSummary() async {
        let generation = summaryLoad.begin()
        isLoading = true
        errorMessage = nil
        defer { if summaryLoad.accepts(generation) { isLoading = false } }
        do {
            async let fetchedSummary = client.getDownloadSummary()
            async let fetchedGroups = try? client.getDownloadGroups()
            let (nextSummary, groups) = try await (fetchedSummary, fetchedGroups)
            guard summaryLoad.accepts(generation), !Task.isCancelled else { return }
            client.reconcileDownloadProgress(with: nextSummary)
            summary = nextSummary
            availableGroups = groups?.allGroups ?? nextSummary.groups
        } catch {
            if summaryLoad.accepts(generation), !Task.isCancelled {
                errorMessage = error.localizedDescription
                if summary != .empty {
                    client.showLocalToast("\(client.t("unableToLoad")): \(error.localizedDescription)")
                }
            }
        }
    }

    private func pauseOrResumeGallery(_ item: DownloadedGalleryDTO) async {
        let isPaused = (client.liveDownloadProgress(kind: "gallery", gid: item.gid, summaryStatus: item.status)?.status ?? item.status)
            .lowercased()
            .contains("pause")
        do {
            if isPaused {
                try await client.resumeGalleryDownload(gid: item.gid)
            } else {
                try await client.pauseGalleryDownload(gid: item.gid)
            }
            await loadSummary()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func retryGallery(_ item: DownloadedGalleryDTO) async {
        do {
            try await client.retryGalleryDownload(gid: item.gid)
            await loadSummary()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func reDownloadGallery(_ item: DownloadedGalleryDTO) async {
        do {
            try await client.reDownloadGallery(gid: item.gid)
            await loadSummary()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func deleteGallery(_ item: DownloadedGalleryDTO) async {
        do {
            try await client.deleteGalleryDownload(gid: item.gid, deleteImages: true)
            await loadSummary()
            client.showLocalToast(client.t("deletedDownload"))
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func performChangeGroup(gallery: DownloadedGalleryDTO, group: String) async {
        guard !isChangingGroup else { return }
        isChangingGroup = true
        defer { isChangingGroup = false }
        do {
            try await client.changeGalleryGroup(gid: gallery.gid, group: group)
            moveGroupTarget = nil
            await loadSummary()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func pauseOrResumeArchive(_ item: DownloadedArchiveDTO) async {
        let isPaused = (client.liveDownloadProgress(kind: "archive", gid: item.gid, summaryStatus: item.status)?.status ?? item.status)
            .lowercased()
            .contains("pause")
        do {
            if isPaused {
                try await client.resumeArchiveDownload(gid: item.gid)
            } else {
                try await client.pauseArchiveDownload(gid: item.gid)
            }
            await loadSummary()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func deleteArchive(_ item: DownloadedArchiveDTO) async {
        do {
            try await client.deleteArchiveDownload(gid: item.gid)
            await loadSummary()
            client.showLocalToast(client.t("deletedDownload"))
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func refreshLocal() async {
        isRefreshingLocal = true
        async let lanRefresh: Void = loadLanGalleries()
        defer { isRefreshingLocal = false }
        do {
            let res = try await client.refreshLocalGalleries()
            await loadSummary()
            client.showLocalToast("\(client.t("scannedLocalCount")): \(res.count)")
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
        await lanRefresh
    }

    @ViewBuilder
    private func cachedGalleryRow(_ item: CachedGalleryDTO) -> some View {
        let l10n = client.l10n
        let total = item.pageCount > 0 ? item.pageCount : item.cachedCount
        let isSaving = materializingCachedGids.contains(item.gid) || (item.isMaterializing ?? false)
        let sourceLabel: String = {
            switch item.source {
            case "lan": return l10n.t("cachedSourceLan")
            case "mixed": return l10n.t("cachedSourceMixed")
            default: return l10n.t("cachedSourceLocal")
            }
        }()

        HStack(spacing: 12) {
            EHNativeImage(
                url: item.coverUrl,
                localPath: item.coverPath,
                galleryId: item.gid,
                maxPixelSize: 220
            )
            .frame(width: 64, height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .foregroundStyle(.primary)

                HStack(spacing: 6) {
                    Text("\(item.cachedCount)/\(total)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(sourceLabel)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                    if item.expired == true {
                        Text(l10n.t("cacheExpired"))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else if let daysLeft = item.daysLeft {
                        Text(
                            l10n.t("cacheExpiresInDays")
                                .replacingOccurrences(of: "{days}", with: String(daysLeft))
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }

                if !item.isComplete && total > 0 {
                    ProgressView(value: Double(min(item.cachedCount, total)), total: Double(total))
                        .tint(.accentColor)
                }
            }

            Spacer(minLength: 4)

            Button {
                Task { await materializeCachedGallery(item) }
            } label: {
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label(l10n.t("saveCachedToLocal"), systemImage: "square.and.arrow.down")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .disabled(isSaving)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            navModel.openReader(
                ReaderLaunchRequest(
                    source: .online,
                    sourceDeviceId: item.lanDeviceId,
                    gid: item.gid,
                    token: item.token,
                    galleryUrl: item.galleryUrl,
                    title: item.title,
                    pageCount: total
                )
            )
        }
        .contextMenu {
            Button {
                Task { await materializeCachedGallery(item) }
            } label: {
                Label(
                    isSaving ? l10n.t("savingToLocal") : l10n.t("saveCachedToLocal"),
                    systemImage: "square.and.arrow.down"
                )
            }
            .disabled(isSaving)
        }
    }

    private func materializeCachedGallery(_ item: CachedGalleryDTO) async {
        guard !materializingCachedGids.contains(item.gid) else { return }
        materializingCachedGids.insert(item.gid)
        defer { materializingCachedGids.remove(item.gid) }
        do {
            let ok = try await client.materializeCachedGallery(gid: item.gid)
            if ok {
                client.showLocalToast(client.t("savedToLocal"))
            }
            await loadSummary()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}


enum ArchiveDownloadByteLabel {
    static func counts(
        summaryDownloaded: Int,
        summaryTotal: Int,
        live: DownloadProgressEvent?
    ) -> (downloaded: Int, total: Int) {
        let downloaded = live?.downloadedCount ?? summaryDownloaded
        let total = live.flatMap { $0.totalCount > 0 ? $0.totalCount : nil } ?? summaryTotal
        return (downloaded, total)
    }
}

struct DownloadsRequestGeneration {
    private var current = 0

    mutating func begin() -> Int {
        current += 1
        return current
    }

    func accepts(_ generation: Int) -> Bool { current == generation }
}
