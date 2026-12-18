import SwiftUI

/// Dedicated search view for local & downloaded galleries and archives backed by
/// `download.searchDownloads`.
@available(iOS 26.0, macOS 26.0, *)
public struct DownloadSearchView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel

    @State private var query: String = ""
    @State private var selectedKind: String = "all"
    @State private var results: DownloadSearchResponse = .empty
    @State private var isSearching: Bool = false
    @State private var searchError: String?
    @State private var searchGeneration = SearchRequestGeneration()
    @State private var searchTask: Task<Void, Never>?

    public init(client: JHenTaiBridgeClient, navModel: JHenTaiNavigationModel) {
        self.client = client
        self.navModel = navModel
    }

    public var body: some View {
        let l10n = client.l10n
        VStack(spacing: 0) {
            Picker(l10n.t("kind"), selection: $selectedKind) {
                Text(l10n.t("all")).tag("all")
                Text(l10n.t("galleries")).tag("gallery")
                Text(l10n.t("archives")).tag("archive")
                Text(l10n.t("local")).tag("local")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Group {
                if isSearching && results.isEmpty && searchError == nil {
                    ProgressView(l10n.t("searching"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView(
                        l10n.t("searchDownloads"),
                        systemImage: "magnifyingglass",
                        description: Text(l10n.t("searchDownloadsHint"))
                    )
                } else if let searchError, results.isEmpty {
                    ContentUnavailableView {
                        Label(l10n.t("unableToLoad"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(searchError)
                    } actions: {
                        Button(l10n.t("retry")) { scheduleSearch() }
                            .buttonStyle(.borderedProminent)
                    }
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    List {
                        if !results.galleries.isEmpty {
                            Section("\(l10n.t("galleries")) (\(results.galleries.count))") {
                                ForEach(results.galleries) { item in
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
                                        HStack(spacing: 12) {
                                            EHNativeImage(
                                                url: item.coverUrl,
                                                localPath: item.coverPath,
                                                galleryId: item.gid,
                                                maxPixelSize: 280
                                            )
                                            .frame(width: 56, height: 80)
                                            .clipped()
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(item.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .lineLimit(2)
                                                HStack {
                                                    CategoryBadge(category: item.category)
                                                    Text("\(item.downloadedCount)/\(item.pageCount)P")
                                                        .font(.caption.monospacedDigit())
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if !results.archives.isEmpty {
                            Section("\(l10n.t("archives")) (\(results.archives.count))") {
                                ForEach(results.archives) { item in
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
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title)
                                                .font(.subheadline.weight(.semibold))
                                                .lineLimit(2)
                                            Text("\(item.status) · \(item.group)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if !results.localGalleries.isEmpty {
                            Section("\(l10n.t("local")) (\(results.localGalleries.count))") {
                                ForEach(results.localGalleries) { item in
                                    Button {
                                        navModel.openReader(
                                            ReaderLaunchRequest(
                                                source: .local,
                                                localPath: item.path,
                                                title: item.title,
                                                pageCount: item.pageCount
                                            )
                                        )
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title)
                                                .font(.subheadline.weight(.semibold))
                                                .lineLimit(2)
                                            Text("\(item.pageCount) \(l10n.t("pagesUnit")) · \(item.path)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(l10n.t("searchDownloads"))
        .searchable(text: $query, prompt: l10n.t("searchDownloadsPrompt"))
        .onChange(of: query) { _, _ in scheduleSearch() }
        .onChange(of: selectedKind) { _, _ in scheduleSearch() }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let generation = searchGeneration.begin()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = .empty
            searchError = nil
            isSearching = false
            return
        }
        results = .empty
        searchError = nil
        isSearching = true
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, searchGeneration.accepts(generation) else { return }
            isSearching = true
            do {
                let response = try await client.searchDownloads(query: trimmed, kind: selectedKind)
                guard !Task.isCancelled, searchGeneration.accepts(generation) else { return }
                results = response
                searchError = nil
                isSearching = false
            } catch {
                guard !Task.isCancelled, searchGeneration.accepts(generation) else { return }
                searchError = error.localizedDescription
                isSearching = false
            }
        }
    }
}
