import Foundation

public extension JHenTaiBridgeClient {
    func getBookmarkGalleries() async throws -> BookmarkGalleriesResponse {
        try await transport.invoke(method: "bookmarks.listGalleries", arguments: [:]).decode(BookmarkGalleriesResponse.self)
    }

    func getReaderThumbnails(sessionId: String, startIndex: Int, count: Int = 40) async throws -> ReaderThumbnailsResponse {
        try await transport.invoke(method: "reader.getThumbnails", arguments: ["sessionId": sessionId, "startIndex": startIndex, "count": count]).decode(ReaderThumbnailsResponse.self)
    }

    func getReaderLanThumbnails(sessionId: String, pageIndices: [Int]) async throws -> ReaderLanThumbnailsResponse {
        try await transport.invoke(method: "reader.getLanThumbnails", arguments: ["sessionId": sessionId, "pageIndices": pageIndices])
            .decode(ReaderLanThumbnailsResponse.self)
    }

    func listReaderBookmarks(sessionId: String) async throws -> ReaderBookmarksResponse {
        try await transport.invoke(method: "reader.listBookmarks", arguments: ["sessionId": sessionId]).decode(ReaderBookmarksResponse.self)
    }

    // MARK: - Reader v2 RPCs

    func openReaderSession(request: ReaderLaunchRequest) async throws -> ReaderSessionDTO {
        var args: [String: any Sendable] = [
            "source": request.source.rawValue,
            "title": request.title,
        ]
        if let sourceDeviceId = request.sourceDeviceId { args["sourceDeviceId"] = sourceDeviceId }
        if let initialIndex = request.initialIndex { args["initialIndex"] = initialIndex }
        if let gid = request.gid { args["gid"] = gid }
        if let token = request.token { args["token"] = token }
        if let galleryUrl = request.galleryUrl { args["galleryUrl"] = galleryUrl }
        if let localPath = request.localPath { args["localPath"] = localPath }
        if let pageCount = request.pageCount { args["pageCount"] = pageCount }

        if request.source == .online, !request.thumbnails.isEmpty {
            args["pageHrefs"] = Dictionary(uniqueKeysWithValues: request.thumbnails.map {
                (String($0.key), $0.value.href)
            })
            args["thumbnailPreviews"] = request.thumbnails.reduce(into: [String: [String: any Sendable]]()) { previews, entry in
                let thumb = entry.value
                var preview: [String: any Sendable] = ["thumbUrl": thumb.thumbUrl, "isLarge": thumb.isLarge]
                if let width = thumb.thumbWidth { preview["thumbWidth"] = width }
                if let height = thumb.thumbHeight { preview["thumbHeight"] = height }
                if let offset = thumb.offset { preview["offset"] = offset }
                previews[String(entry.key)] = preview
            }
            if let pageSize = request.thumbnailsPerPage { args["thumbnailsPerPage"] = pageSize }
        }

        let box = try await transport.invoke(method: "reader.openSession", arguments: args)
        return try box.decode(ReaderSessionDTO.self)
    }

    func getReaderPageImage(
        sessionId: String,
        pageIndex: Int,
        preferSuperResolution: Bool = false,
        preferTranslation: Bool = false,
        forceRefresh: Bool = false,
        forceRetranslate: Bool = false,
        requestGeneration: Int? = nil
    ) async throws -> ReaderPageImageDTO {
        var args: [String: any Sendable] = [
            "sessionId": sessionId,
            "pageIndex": pageIndex,
            "preferSuperResolution": preferSuperResolution,
            "preferTranslation": preferTranslation,
            "forceRefresh": forceRefresh,
        ]
        if forceRetranslate {
            args["forceRetranslate"] = true
        }
        if let requestGeneration {
            args["requestGeneration"] = requestGeneration
        }
        let box = try await transport.invoke(method: "reader.getPageImage", arguments: args)
        return try box.decode(ReaderPageImageDTO.self)
    }

    @discardableResult
    func prefetchReaderPages(
        sessionId: String,
        pageIndices: [Int],
        preferSuperResolution: Bool = false,
        preferTranslation: Bool = false,
        currentPage: Int? = nil,
        maxRadius: Int? = nil,
        maxConcurrent: Int? = nil
    ) async throws -> ReaderPrefetchResponse {
        var args: [String: any Sendable] = [
            "sessionId": sessionId,
            "pageIndices": pageIndices,
            "preferSuperResolution": preferSuperResolution,
            "preferTranslation": preferTranslation,
        ]
        if let currentPage { args["currentPage"] = currentPage }
        if let maxRadius { args["maxRadius"] = maxRadius }
        if let maxConcurrent { args["maxConcurrent"] = maxConcurrent }
        let box = try await transport.invoke(method: "reader.prefetchPages", arguments: args)
        return try box.decode(ReaderPrefetchResponse.self)
    }

    func cancelReaderPageLoad(sessionId: String, pageIndex: Int, requestGeneration: Int? = nil) async {
        var args: [String: any Sendable] = ["sessionId": sessionId, "pageIndex": pageIndex]
        if let requestGeneration {
            args["requestGeneration"] = requestGeneration
        }
        _ = try? await transport.invoke(
            method: "reader.cancelPageLoad",
            arguments: args
        )
    }

    @discardableResult
    func saveReaderProgress(sessionId: String, pageIndex: Int) async throws -> ReaderSaveProgressResponse {
        let box = try await transport.invoke(
            method: "reader.saveProgress",
            arguments: ["sessionId": sessionId, "pageIndex": pageIndex]
        )
        return try box.decode(ReaderSaveProgressResponse.self)
    }

    func toggleReaderBookmark(sessionId: String, pageIndex: Int) async throws -> ReaderToggleBookmarkResponse {
        let box = try await transport.invoke(
            method: "reader.toggleBookmark",
            arguments: ["sessionId": sessionId, "pageIndex": pageIndex]
        )
        return try box.decode(ReaderToggleBookmarkResponse.self)
    }

    func removeReaderBookmark(sessionId: String, pageIndex: Int) async throws -> ReaderToggleBookmarkResponse {
        try await transport.invoke(
            method: "reader.removeBookmark",
            arguments: ["sessionId": sessionId, "pageIndex": pageIndex]
        ).decode(ReaderToggleBookmarkResponse.self)
    }

    @discardableResult
    func closeReaderSession(sessionId: String) async throws -> ReaderCloseSessionResponse {
        let box = try await transport.invoke(
            method: "reader.closeSession",
            arguments: ["sessionId": sessionId]
        )
        return try box.decode(ReaderCloseSessionResponse.self)
    }

    func extractReaderPageSpeechText(
        sessionId: String,
        pageIndex: Int,
        textSource: String? = nil
    ) async throws -> ReaderPageSpeechTextResponse {
        var args: [String: any Sendable] = [
            "sessionId": sessionId,
            "pageIndex": pageIndex,
        ]
        if let textSource, !textSource.isEmpty {
            args["textSource"] = textSource
        }
        let box = try await transport.invoke(
            method: "reader.extractPageSpeechText",
            arguments: args
        )
        return try box.decode(ReaderPageSpeechTextResponse.self)
    }

    // MARK: - Details Action v2 RPCs

    func rateGallery(
        gid: Int,
        token: String,
        rating: Double,
        galleryUrl: String? = nil
    ) async throws -> RateGalleryResponse {
        var args: [String: any Sendable] = [
            "gid": gid,
            "token": token,
            "rating": rating,
        ]
        if let galleryUrl { args["galleryUrl"] = galleryUrl }
        let box = try await transport.invoke(method: "details.rate", arguments: args)
        return try box.decode(RateGalleryResponse.self)
    }

    func postComment(
        gid: Int,
        token: String,
        content: String,
        galleryUrl: String? = nil
    ) async throws -> PostCommentResponse {
        var args: [String: any Sendable] = [
            "gid": gid,
            "token": token,
            "content": content,
        ]
        if let galleryUrl { args["galleryUrl"] = galleryUrl }
        let box = try await transport.invoke(method: "details.postComment", arguments: args)
        return try box.decode(PostCommentResponse.self)
    }

    func voteComment(
        gid: Int,
        token: String,
        commentId: Int,
        isVoteUp: Bool,
        galleryUrl: String? = nil
    ) async throws -> VoteCommentResponse {
        var args: [String: any Sendable] = [
            "gid": gid,
            "token": token,
            "commentId": commentId,
            "isVoteUp": isVoteUp,
        ]
        if let galleryUrl { args["galleryUrl"] = galleryUrl }
        let box = try await transport.invoke(method: "details.voteComment", arguments: args)
        return try box.decode(VoteCommentResponse.self)
    }

    func startGalleryDownload(
        gid: Int,
        token: String,
        galleryUrl: String? = nil,
        title: String? = nil,
        category: String? = nil,
        pageCount: Int? = nil,
        group: String? = nil,
        downloadOriginal: Bool? = nil
    ) async throws -> StartDownloadResponse {
        var args: [String: any Sendable] = [
            "gid": gid,
            "token": token,
        ]
        if let galleryUrl { args["galleryUrl"] = galleryUrl }
        if let title { args["title"] = title }
        if let category { args["category"] = category }
        if let pageCount { args["pageCount"] = pageCount }
        if let group { args["group"] = group }
        if let downloadOriginal { args["downloadOriginal"] = downloadOriginal }
        let box = try await transport.invoke(method: "details.startDownload", arguments: args)
        return try box.decode(StartDownloadResponse.self)
    }

    func startArchiveDownload(
        gid: Int,
        token: String,
        galleryUrl: String? = nil,
        title: String? = nil,
        category: String? = nil,
        pageCount: Int? = nil,
        group: String? = nil,
        isOriginal: Bool = true,
        useArchiveBot: Bool? = nil
    ) async throws -> StartDownloadResponse {
        var args: [String: any Sendable] = [
            "gid": gid,
            "token": token,
            "isOriginal": isOriginal,
        ]
        if let galleryUrl { args["galleryUrl"] = galleryUrl }
        if let title { args["title"] = title }
        if let category { args["category"] = category }
        if let pageCount { args["pageCount"] = pageCount }
        if let group { args["group"] = group }
        if let useArchiveBot { args["useArchiveBot"] = useArchiveBot }
        let box = try await transport.invoke(method: "details.startArchiveDownload", arguments: args)
        return try box.decode(StartDownloadResponse.self)
    }

    func getGalleryHHInfo(
        gid: Int,
        token: String,
        galleryUrl: String? = nil,
        archivePageUrl: String? = nil
    ) async throws -> GalleryHHInfoDTO {
        var args: [String: any Sendable] = [
            "gid": gid,
            "token": token,
        ]
        if let galleryUrl { args["galleryUrl"] = galleryUrl }
        if let archivePageUrl, !archivePageUrl.isEmpty { args["archivePageUrl"] = archivePageUrl }
        let box = try await transport.invoke(method: "details.getHHInfo", arguments: args)
        return try box.decode(GalleryHHInfoDTO.self)
    }

    func startGalleryHHDownload(
        archivePageUrl: String,
        resolution: String
    ) async throws -> HHDownloadResultDTO {
        let box = try await transport.invoke(
            method: "details.startHHDownload",
            arguments: [
                "archivePageUrl": archivePageUrl,
                "resolution": resolution,
            ]
        )
        return try box.decode(HHDownloadResultDTO.self)
    }

    func getGalleryTorrents(gid: Int, token: String) async throws -> GalleryTorrentsResponse {
        let box = try await transport.invoke(
            method: "details.getTorrents",
            arguments: ["gid": gid, "token": token]
        )
        return try box.decode(GalleryTorrentsResponse.self)
    }

    func downloadTorrentFile(
        torrentUrl: String,
        title: String,
        gid: Int? = nil
    ) async throws -> TorrentFileDownloadResponse {
        var args: [String: any Sendable] = [
            "torrentUrl": torrentUrl,
            "title": title,
        ]
        if let gid { args["gid"] = gid }
        let box = try await transport.invoke(method: "details.downloadTorrentFile", arguments: args)
        return try box.decode(TorrentFileDownloadResponse.self)
    }

    func downloadTorrentContent(
        title: String,
        torrentUrl: String? = nil,
        magnetUrl: String? = nil,
        gid: Int? = nil
    ) async throws -> TorrentContentDownloadResponse {
        var args: [String: any Sendable] = ["title": title]
        if let torrentUrl, !torrentUrl.isEmpty { args["torrentUrl"] = torrentUrl }
        if let magnetUrl, !magnetUrl.isEmpty { args["magnetUrl"] = magnetUrl }
        if let gid { args["gid"] = gid }
        let box = try await transport.invoke(method: "details.downloadTorrentContent", arguments: args)
        return try box.decode(TorrentContentDownloadResponse.self)
    }

    func listTorrentTasks() async throws -> TorrentTaskListResponse {
        let box = try await transport.invoke(method: "torrent.listTasks", arguments: [:])
        return try box.decode(TorrentTaskListResponse.self)
    }

    @discardableResult
    func controlTorrentTask(gid: String, action: String) async throws -> SimpleOKResponse {
        let box = try await transport.invoke(
            method: "torrent.controlTask",
            arguments: ["gid": gid, "action": action]
        )
        return try box.decode(SimpleOKResponse.self)
    }

    // MARK: - Download Management & Search v2 RPCs

    @discardableResult
    func pauseGalleryDownload(gid: Int) async throws -> DownloadActionResponse {
        let box = try await transport.invoke(method: "download.pauseGallery", arguments: ["gid": gid])
        return try box.decode(DownloadActionResponse.self)
    }

    @discardableResult
    func resumeGalleryDownload(gid: Int) async throws -> DownloadActionResponse {
        let box = try await transport.invoke(method: "download.resumeGallery", arguments: ["gid": gid])
        return try box.decode(DownloadActionResponse.self)
    }

    @discardableResult
    func retryGalleryDownload(gid: Int) async throws -> DownloadActionResponse {
        let box = try await transport.invoke(method: "download.retryGallery", arguments: ["gid": gid])
        return try box.decode(DownloadActionResponse.self)
    }

    @discardableResult
    func repairGallery(gid: Int) async throws -> Int? {
        let response = try await transport.invoke(method: "download.repairGallery", arguments: ["gid": gid])
        struct RepairResult: Decodable { let count: Int? }
        return try response.decode(RepairResult.self).count
    }

    @discardableResult
    func reDownloadGallery(gid: Int) async throws -> DownloadActionResponse {
        let box = try await transport.invoke(method: "download.reDownloadGallery", arguments: ["gid": gid])
        return try box.decode(DownloadActionResponse.self)
    }

    @discardableResult
    func deleteGalleryDownload(gid: Int, deleteImages: Bool = true) async throws -> DownloadActionResponse {
        let box = try await transport.invoke(
            method: "download.deleteGallery",
            arguments: ["gid": gid, "deleteImages": deleteImages]
        )
        return try box.decode(DownloadActionResponse.self)
    }

    @discardableResult
    func changeGalleryGroup(gid: Int, group: String) async throws -> DownloadActionResponse {
        let box = try await transport.invoke(
            method: "download.changeGalleryGroup",
            arguments: ["gid": gid, "group": group]
        )
        return try box.decode(DownloadActionResponse.self)
    }

    func getDownloadGroups() async throws -> DownloadGroupsResponse {
        let box = try await transport.invoke(method: "download.getGroups", arguments: [:])
        return try box.decode(DownloadGroupsResponse.self)
    }

    @discardableResult
    func pauseArchiveDownload(gid: Int) async throws -> DownloadActionResponse {
        let box = try await transport.invoke(method: "download.pauseArchive", arguments: ["gid": gid])
        return try box.decode(DownloadActionResponse.self)
    }

    @discardableResult
    func resumeArchiveDownload(gid: Int) async throws -> DownloadActionResponse {
        let box = try await transport.invoke(method: "download.resumeArchive", arguments: ["gid": gid])
        return try box.decode(DownloadActionResponse.self)
    }

    @discardableResult
    func deleteArchiveDownload(gid: Int) async throws -> DownloadActionResponse {
        let box = try await transport.invoke(method: "download.deleteArchive", arguments: ["gid": gid])
        return try box.decode(DownloadActionResponse.self)
    }

    @discardableResult
    func pauseAllDownloads() async throws -> Bool {
        let box = try await transport.invoke(method: "download.pauseAll", arguments: [:])
        return (box.dictionary?["ok"] as? Bool) ?? true
    }

    @discardableResult
    func resumeAllDownloads() async throws -> Bool {
        let box = try await transport.invoke(method: "download.resumeAll", arguments: [:])
        return (box.dictionary?["ok"] as? Bool) ?? true
    }

    @discardableResult
    func refreshLocalGalleries() async throws -> RefreshLocalGalleriesResponse {
        let box = try await transport.invoke(method: "download.refreshLocalGalleries", arguments: [:])
        return try box.decode(RefreshLocalGalleriesResponse.self)
    }

    @discardableResult
    func materializeCachedGallery(gid: Int) async throws -> Bool {
        let box = try await transport.invoke(
            method: "download.materializeCachedGallery",
            arguments: ["gid": gid]
        )
        return (box.dictionary?["ok"] as? Bool) ?? false
    }

    func searchDownloads(
        query: String,
        group: String? = nil,
        kind: String = "all"
    ) async throws -> DownloadSearchResponse {
        var args: [String: any Sendable] = [
            "query": query,
            "kind": kind,
        ]
        if let group { args["group"] = group }
        let box = try await transport.invoke(method: "download.searchDownloads", arguments: args)
        return try box.decode(DownloadSearchResponse.self)
    }
}
