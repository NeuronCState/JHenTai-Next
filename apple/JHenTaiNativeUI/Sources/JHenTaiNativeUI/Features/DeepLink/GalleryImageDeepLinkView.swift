import SwiftUI

/// Resolves an E-Hentai/ExHentai gallery or image-page deep link (`gallery.resolveImagePageUrl`)
/// and routes directly into `GalleryDetailView` or `ReaderView(initialIndex:)`.
@available(iOS 26.0, macOS 26.0, *)
public struct GalleryImageDeepLinkView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let url: String
    public let onOpenGallery: (GalleryDTO) -> Void
    public let onOpenReader: (ReaderLaunchRequest) -> Void
    public let onDismiss: () -> Void

    @State private var isResolving = true
    @State private var resolved: ResolvedImagePageURLDTO?
    @State private var errorMessage: String?
    @State private var resolveGeneration = SearchRequestGeneration()

    public init(
        client: JHenTaiBridgeClient,
        url: String,
        onOpenGallery: @escaping (GalleryDTO) -> Void,
        onOpenReader: @escaping (ReaderLaunchRequest) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.client = client
        self.url = url
        self.onOpenGallery = onOpenGallery
        self.onOpenReader = onOpenReader
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            VStack(spacing: 18) {
                if isResolving {
                    ProgressView(l10n.t("resolvingLink"))
                    Text(url)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                } else if let resolved {
                    Image(systemName: "link.circle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.tint)

                    Text("\(l10n.t("gallery")) #\(resolved.gid)")
                        .font(.title3.weight(.semibold))

                    if let page = resolved.pageIndex {
                        Text("\(l10n.t("pagePrefix")) \(page + 1)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 12) {
                        Button(l10n.t("openReader")) {
                            onOpenReader(
                                ReaderLaunchRequest(
                                    source: .online,
                                    gid: resolved.gid,
                                    token: resolved.token,
                                    galleryUrl: resolved.galleryUrl,
                                    title: "\(l10n.t("gallery")) #\(resolved.gid)",
                                    initialIndex: resolved.pageIndex ?? 0
                                )
                            )
                            onDismiss()
                        }
                        .buttonStyle(.borderedProminent)

                        Button(l10n.t("openDetails")) {
                            onOpenGallery(
                                GalleryDTO(
                                    gid: resolved.gid,
                                    token: resolved.token,
                                    galleryUrl: resolved.galleryUrl,
                                    title: "\(l10n.t("gallery")) #\(resolved.gid)",
                                    category: "Misc",
                                    coverUrl: ""
                                )
                            )
                            onDismiss()
                        }
                        .buttonStyle(.bordered)
                    }
                } else if let errorMessage {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(28)
            .navigationTitle(l10n.t("openLink"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("close"), action: onDismiss)
                }
            }
        }
        .presentationDetents([.height(300)])
        .task(id: url) {
            let generation = resolveGeneration.begin()
            isResolving = true
            errorMessage = nil
            resolved = nil
            defer { if resolveGeneration.accepts(generation) { isResolving = false } }
            do {
                let result = try await client.resolveImagePageUrl(url)
                // The bridge transport does not abort an in-flight RPC on Task cancellation.
                // Drop a response from an older URL instead of writing it under the new one.
                guard resolveGeneration.accepts(generation), !Task.isCancelled else { return }
                resolved = result
            } catch {
                guard resolveGeneration.accepts(generation), !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
}
