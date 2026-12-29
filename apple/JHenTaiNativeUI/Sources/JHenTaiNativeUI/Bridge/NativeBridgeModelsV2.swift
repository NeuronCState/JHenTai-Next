import Foundation

// MARK: - Reader v2 DTOs

public enum ReaderSourceKind: String, Sendable, Equatable, Hashable, Codable {
    case online
    case downloaded
    case archive
    case local
    case lan
}

/// Launch descriptor used to open `ReaderView` from Gallery Detail, Downloads, or Local Galleries.
public struct ReaderLaunchRequest: Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public let sourceDeviceId: String?
    public let source: ReaderSourceKind
    public let gid: Int?
    public let token: String?
    public let galleryUrl: String?
    public let localPath: String?
    public let title: String
    /// `nil` resumes `opened.lastReadIndex`; non-nil (including `0`) opens that exact page.
    public let initialIndex: Int?
    public let pageCount: Int?
    /// Optional map of pageIndex -> `ThumbnailDTO` (preserving sprite crop rect metadata)
    /// for the reader's bottom thumbnail strip.
    public let thumbnails: [Int: ThumbnailDTO]
    public let thumbnailsPerPage: Int?

    public init(
        source: ReaderSourceKind,
        sourceDeviceId: String? = nil,
        gid: Int? = nil,
        token: String? = nil,
        galleryUrl: String? = nil,
        localPath: String? = nil,
        title: String,
        initialIndex: Int? = nil,
        pageCount: Int? = nil,
        thumbnails: [Int: ThumbnailDTO] = [:],
        thumbnailsPerPage: Int? = nil
    ) {
        self.id = UUID()
        self.source = source
        self.sourceDeviceId = sourceDeviceId
        self.gid = gid
        self.token = token
        self.galleryUrl = galleryUrl
        self.localPath = localPath
        self.title = title
        self.initialIndex = initialIndex
        self.pageCount = pageCount
        self.thumbnails = thumbnails
        self.thumbnailsPerPage = thumbnailsPerPage
    }
}

public struct ReaderSettingsDTO: Sendable, Equatable, Codable {
    public var readDirection: String
    public var keepScreenAwake: Bool
    public var enableImmersiveMode: Bool
    public var showThumbnails: Bool
    public var showStatusInfo: Bool
    public var displayFirstPageAlone: Bool
    public var autoModeInterval: Double
    public var enablePageTurnByVolumeKeys: Bool
    public var enableDoubleTapToScaleUp: Bool
    public var readerBackground: String
    public var doubleTapZoomScale: Double
    public var followSwipe: Bool
    public var enablePageTurnAnime: Bool
    public var reloadImageBindings: [String]
    public var enableTappingToTurnPage: Bool
    public var reverseTurnPageDirection: Bool
    public var enableKeyboardNavigation: Bool
    public var enableReaderEngine2: Bool
    public var enablePerformanceGovernor: Bool
    public var enableProgressiveImagePipeline: Bool

    public init(
        readDirection: String = "left2rightSinglePage",
        keepScreenAwake: Bool = true,
        enableImmersiveMode: Bool = true,
        showThumbnails: Bool = true,
        showStatusInfo: Bool = true,
        displayFirstPageAlone: Bool = true,
        autoModeInterval: Double = 3.0,
        enablePageTurnByVolumeKeys: Bool = false,
        enableDoubleTapToScaleUp: Bool = true,
        readerBackground: String = "black",
        doubleTapZoomScale: Double = 2.5,
        followSwipe: Bool = true,
        enablePageTurnAnime: Bool = true,
        reloadImageBindings: [String] = [],
        enableTappingToTurnPage: Bool = true,
        reverseTurnPageDirection: Bool = false,
        enableKeyboardNavigation: Bool = true,
        enableReaderEngine2: Bool = true,
        enablePerformanceGovernor: Bool = false,
        enableProgressiveImagePipeline: Bool = true
    ) {
        self.readDirection = readDirection
        self.keepScreenAwake = keepScreenAwake
        self.enableImmersiveMode = enableImmersiveMode
        self.showThumbnails = showThumbnails
        self.showStatusInfo = showStatusInfo
        self.displayFirstPageAlone = displayFirstPageAlone
        self.autoModeInterval = autoModeInterval
        self.enablePageTurnByVolumeKeys = enablePageTurnByVolumeKeys
        self.enableDoubleTapToScaleUp = enableDoubleTapToScaleUp
        self.readerBackground = readerBackground
        self.doubleTapZoomScale = doubleTapZoomScale
        self.followSwipe = followSwipe
        self.enablePageTurnAnime = enablePageTurnAnime
        self.reloadImageBindings = reloadImageBindings
        self.enableTappingToTurnPage = enableTappingToTurnPage
        self.reverseTurnPageDirection = reverseTurnPageDirection
        self.enableKeyboardNavigation = enableKeyboardNavigation
        self.enableReaderEngine2 = enableReaderEngine2
        self.enablePerformanceGovernor = enablePerformanceGovernor
        self.enableProgressiveImagePipeline = enableProgressiveImagePipeline
    }

    enum CodingKeys: String, CodingKey {
        case readDirection, keepScreenAwake, enableImmersiveMode, showThumbnails, showStatusInfo
        case displayFirstPageAlone, autoModeInterval, enablePageTurnByVolumeKeys, enableDoubleTapToScaleUp
        case readerBackground, doubleTapZoomScale, followSwipe, enablePageTurnAnime, reloadImageBindings
        case enableTappingToTurnPage, reverseTurnPageDirection, enableKeyboardNavigation
        case enableReaderEngine2, enablePerformanceGovernor, enableProgressiveImagePipeline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.readDirection = try c.decodeIfPresent(String.self, forKey: .readDirection) ?? "left2rightSinglePage"
        self.keepScreenAwake = try c.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? true
        self.enableImmersiveMode = try c.decodeIfPresent(Bool.self, forKey: .enableImmersiveMode) ?? true
        self.showThumbnails = try c.decodeIfPresent(Bool.self, forKey: .showThumbnails) ?? true
        self.showStatusInfo = try c.decodeIfPresent(Bool.self, forKey: .showStatusInfo) ?? true
        self.displayFirstPageAlone = try c.decodeIfPresent(Bool.self, forKey: .displayFirstPageAlone) ?? true
        self.autoModeInterval = try c.decodeIfPresent(Double.self, forKey: .autoModeInterval) ?? 3.0
        self.enablePageTurnByVolumeKeys = try c.decodeIfPresent(Bool.self, forKey: .enablePageTurnByVolumeKeys) ?? false
        self.enableDoubleTapToScaleUp = try c.decodeIfPresent(Bool.self, forKey: .enableDoubleTapToScaleUp) ?? true
        self.readerBackground = try c.decodeIfPresent(String.self, forKey: .readerBackground) ?? "black"
        self.doubleTapZoomScale = try c.decodeIfPresent(Double.self, forKey: .doubleTapZoomScale) ?? 2.5
        self.followSwipe = try c.decodeIfPresent(Bool.self, forKey: .followSwipe) ?? true
        self.enablePageTurnAnime = try c.decodeIfPresent(Bool.self, forKey: .enablePageTurnAnime) ?? true
        self.reloadImageBindings = try c.decodeIfPresent([String].self, forKey: .reloadImageBindings) ?? []
        self.enableTappingToTurnPage = try c.decodeIfPresent(Bool.self, forKey: .enableTappingToTurnPage) ?? true
        self.reverseTurnPageDirection = try c.decodeIfPresent(Bool.self, forKey: .reverseTurnPageDirection) ?? false
        self.enableKeyboardNavigation = try c.decodeIfPresent(Bool.self, forKey: .enableKeyboardNavigation) ?? true
        self.enableReaderEngine2 = try c.decodeIfPresent(Bool.self, forKey: .enableReaderEngine2) ?? true
        self.enablePerformanceGovernor = try c.decodeIfPresent(Bool.self, forKey: .enablePerformanceGovernor) ?? false
        self.enableProgressiveImagePipeline = try c.decodeIfPresent(Bool.self, forKey: .enableProgressiveImagePipeline) ?? true
    }
}

public struct ReaderSessionDTO: Sendable, Equatable, Codable {
    public let sessionId: String
    public let source: String
    public let gid: Int?
    public let token: String?
    public let galleryUrl: String?
    public let title: String
    public let totalPages: Int
    public let lastReadIndex: Int
    public let bookmarks: [Int]
    public let readSettings: ReaderSettingsDTO
    /// Translation was left on for this gallery.
    public var continuousTranslation: Bool? = nil
}

public struct TranslationSetupDTO: Sendable, Equatable, Codable {
    public struct Model: Sendable, Equatable, Codable {
        public let name: String
        public let size: String
    }

    /// `ready`, `needsDownload`, `downloading` or `unavailable`.
    public let status: String
    public let progress: Double
    public let models: [Model]
}

public struct TranslatedTextBlockDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let text: String

    public var id: String { "\(x)-\(y)-\(width)-\(height)-\(text.prefix(16))" }

    public init(x: Double, y: Double, width: Double, height: Double, text: String) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.text = text
    }
}

public struct ReaderPageImageDTO: Sendable, Equatable, Codable {
    public let pageIndex: Int
    public let filePath: String
    public let width: Double?
    public let height: Double?
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let imageUrl: String?
    public let isSuperResolved: Bool
    public let isTranslated: Bool
    public let source: String
    public let mimeType: String?
    public let translationError: String?
    public let translatedImagePath: String?
    public let translationImageEmbedded: Bool?
    public let translatedBlocks: [TranslatedTextBlockDTO]?
    public let ocrText: String?
    public let superResolutionError: String?
    public let superResolutionLabel: String?
    public let imageBase64: String?
    public let translatedImageBase64: String?

    func displayPath(showTranslation: Bool) -> String {
        showTranslation ? translatedImagePath ?? filePath : filePath
    }

    func showsTranslationBlocks(showTranslation: Bool, decodedPath: String?) -> Bool {
        showTranslation && !(decodedPath == translatedImagePath && translationImageEmbedded == true)
    }

    var originalImage: ReaderPageImageDTO {
        ReaderPageImageDTO(pageIndex: pageIndex, filePath: filePath, width: width, height: height,
                           imageUrl: imageUrl, isSuperResolved: isSuperResolved, source: source, mimeType: mimeType,
                           imageBase64: imageBase64)
    }

    public var resolvedAspectRatio: CGFloat? {
        if let w = imageWidth, let h = imageHeight, w > 0, h > 0 {
            return CGFloat(w) / CGFloat(h)
        }
        if let w = width, let h = height, w > 0, h > 0 {
            return CGFloat(w / h)
        }
        return nil
    }

    public init(
        pageIndex: Int,
        filePath: String,
        width: Double? = nil,
        height: Double? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        imageUrl: String? = nil,
        isSuperResolved: Bool = false,
        isTranslated: Bool = false,
        source: String = "online",
        mimeType: String? = nil,
        translatedBlocks: [TranslatedTextBlockDTO]? = nil,
        translationError: String? = nil,
        translatedImagePath: String? = nil,
        translationImageEmbedded: Bool? = nil,
        ocrText: String? = nil,
        superResolutionError: String? = nil,
        imageBase64: String? = nil,
        translatedImageBase64: String? = nil,
        superResolutionLabel: String? = nil
    ) {
        self.pageIndex = pageIndex
        self.filePath = filePath
        self.width = width
        self.height = height
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.imageUrl = imageUrl
        self.isSuperResolved = isSuperResolved
        self.isTranslated = isTranslated
        self.source = source
        self.mimeType = mimeType
        self.translatedBlocks = translatedBlocks
        self.translationError = translationError
        self.translatedImagePath = translatedImagePath
        self.translationImageEmbedded = translationImageEmbedded
        self.ocrText = ocrText
        self.superResolutionError = superResolutionError
        self.superResolutionLabel = superResolutionLabel
        self.imageBase64 = imageBase64
        self.translatedImageBase64 = translatedImageBase64
    }
}

public struct ReaderPageSpeechTextResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let text: String
    public let source: String?
    public let error: String?
}

public struct ReaderPrefetchResponse: Sendable, Equatable, Codable {
    public let scheduled: Int
}

public struct ReaderSaveProgressResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let pageIndex: Int
}

public struct ReaderToggleBookmarkResponse: Sendable, Equatable, Codable {
    public let pageIndex: Int
    public let bookmarked: Bool
    public let bookmarks: [Int]
}

public struct ReaderCloseSessionResponse: Sendable, Equatable, Codable {
    public let closed: Bool
}

// MARK: - Details Action v2 DTOs

public struct RateGalleryResponse: Sendable, Equatable, Codable {
    public let gid: Int
    public let rating: Double
    public let ratingCount: Int?
    public let hasRated: Bool
}

public struct PostCommentResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let errorMessage: String?
}

public struct VoteCommentResponse: Sendable, Equatable, Codable {
    public let commentId: Int
    public let score: Int?
    public let votedUp: Bool
    public let votedDown: Bool
}

public struct StartDownloadResponse: Sendable, Equatable, Codable {
    public let started: Bool
    public let gid: Int
    public let group: String
    public let alreadyExists: Bool?

    public init(started: Bool, gid: Int, group: String, alreadyExists: Bool? = nil) {
        self.started = started
        self.gid = gid
        self.group = group
        self.alreadyExists = alreadyExists
    }
}

// MARK: - Download Management & Search v2 DTOs

public struct DownloadActionResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let gid: Int
    public let group: String?
}

public struct DownloadGroupsResponse: Sendable, Equatable, Codable {
    public let galleryGroups: [String]
    public let archiveGroups: [String]
    public let allGroups: [String]
}

public struct RefreshLocalGalleriesResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let count: Int
}

public struct DownloadSearchResponse: Sendable, Equatable, Codable {
    public let galleries: [DownloadedGalleryDTO]
    public let archives: [DownloadedArchiveDTO]
    public let localGalleries: [LocalGalleryDTO]

    public static let empty = DownloadSearchResponse(
        galleries: [],
        archives: [],
        localGalleries: []
    )

    public var isEmpty: Bool {
        galleries.isEmpty && archives.isEmpty && localGalleries.isEmpty
    }
}

// MARK: - Thumbnail and bookmark library DTOs
public struct ReaderThumbnailDTO: Sendable, Equatable, Codable, Identifiable {
    public let pageIndex: Int
    public let localPath: String?
    public let thumbnail: ThumbnailDTO?
    public var id: Int { pageIndex }
}

public struct ReaderThumbnailsResponse: Sendable, Equatable, Codable {
    public let thumbnails: [ReaderThumbnailDTO]
}

/// Page previews made by the LAN device that owns the gallery.
public struct ReaderLanThumbnailsResponse: Sendable, Equatable, Codable {
    public struct Entry: Sendable, Equatable, Codable {
        public let pageIndex: Int
        public let imageBase64: String
    }
    public let thumbnails: [Entry]
}

public struct ReaderBookmarkDTO: Sendable, Equatable, Codable, Identifiable {
    public let pageIndex: Int
    public let note: String?
    public var id: Int { pageIndex }
}

public struct ReaderBookmarksResponse: Sendable, Equatable, Codable {
    public let bookmarks: [ReaderBookmarkDTO]
}

public struct BookmarkGalleryDTO: Sendable, Equatable, Codable, Identifiable {
    public let galleryKey: String
    public let title: String
    public let coverUrl: String?
    public let coverPath: String?
    public let gid: Int?
    public let token: String?
    public let galleryUrl: String?
    public let localPath: String?
    public let sourceDeviceId: String?
    public let source: ReaderSourceKind
    public let pageCount: Int
    public let pageIndices: [Int]
    public let latestPageIndex: Int
    public let updatedAt: String
    public var id: String { galleryKey }

    public func launchRequest(pageIndex: Int? = nil) -> ReaderLaunchRequest? {
        guard source != .lan || (sourceDeviceId != nil && galleryUrl != nil) else { return nil }
        guard source == .local ? localPath != nil : (source != .online || galleryUrl != nil || (gid != nil && token != nil)) else { return nil }
        return ReaderLaunchRequest(source: source, sourceDeviceId: sourceDeviceId, gid: gid, token: token, galleryUrl: galleryUrl,
                                   localPath: localPath, title: title, initialIndex: pageIndex ?? latestPageIndex,
                                   pageCount: pageCount > 0 ? pageCount : nil)
    }
}

public struct BookmarkGalleriesResponse: Sendable, Equatable, Codable {
    public let galleries: [BookmarkGalleryDTO]
}

// MARK: - H@H Download DTOs

public struct GalleryHHArchiveDTO: Sendable, Equatable, Codable, Identifiable {
    public let resolutionDesc: String
    public let resolution: String?
    public let size: String
    public let cost: String

    public var id: String { "\(resolutionDesc)|\(resolution ?? "nil")" }

    public init(resolutionDesc: String, resolution: String? = nil, size: String, cost: String) {
        self.resolutionDesc = resolutionDesc
        self.resolution = resolution
        self.size = size
        self.cost = cost
    }
}

public struct GalleryHHInfoDTO: Sendable, Equatable, Codable {
    public let archivePageUrl: String
    public let gpCount: Int?
    public let creditCount: Int?
    public let archives: [GalleryHHArchiveDTO]

    public init(
        archivePageUrl: String,
        gpCount: Int? = nil,
        creditCount: Int? = nil,
        archives: [GalleryHHArchiveDTO]
    ) {
        self.archivePageUrl = archivePageUrl
        self.gpCount = gpCount
        self.creditCount = creditCount
        self.archives = archives
    }
}

public struct HHDownloadResultDTO: Sendable, Equatable, Codable {
    public let ok: Bool
    public let message: String

    public init(ok: Bool, message: String) {
        self.ok = ok
        self.message = message
    }
}

// MARK: - Torrents & Aria2 BT DTOs

public struct GalleryTorrentDTO: Sendable, Equatable, Codable, Identifiable {
    public let title: String
    public let postTime: String
    public let size: String
    public let seeds: Int
    public let peers: Int
    public let downloads: Int
    public let uploader: String
    public let torrentUrl: String
    public let magnetUrl: String
    public let outdated: Bool

    public var id: String { "\(torrentUrl)|\(magnetUrl)|\(title)" }

    public var normalizedTorrentUrl: String {
        torrentUrl.replacingOccurrences(
            of: "https://exhentai.org/torrent",
            with: "https://ehtracker.org/get"
        )
    }

    public init(
        title: String,
        postTime: String,
        size: String,
        seeds: Int,
        peers: Int,
        downloads: Int,
        uploader: String,
        torrentUrl: String,
        magnetUrl: String,
        outdated: Bool
    ) {
        self.title = title
        self.postTime = postTime
        self.size = size
        self.seeds = seeds
        self.peers = peers
        self.downloads = downloads
        self.uploader = uploader
        self.torrentUrl = torrentUrl
        self.magnetUrl = magnetUrl
        self.outdated = outdated
    }
}

public struct GalleryTorrentsResponse: Sendable, Equatable, Codable {
    public let aria2Available: Bool
    public let torrents: [GalleryTorrentDTO]

    public init(aria2Available: Bool, torrents: [GalleryTorrentDTO]) {
        self.aria2Available = aria2Available
        self.torrents = torrents
    }
}

public struct TorrentFileDownloadResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let filePath: String

    public init(ok: Bool, filePath: String) {
        self.ok = ok
        self.filePath = filePath
    }
}

public struct Aria2TorrentTaskDTO: Sendable, Equatable, Codable, Identifiable {
    public let gid: String
    public let title: String
    public let status: String
    public let completedBytes: Int64
    public let totalBytes: Int64
    public let downloadSpeed: Int64
    public let saveDir: String
    public let files: [String]
    public let errorMessage: String?

    public var id: String { gid }

    public var progress: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedBytes) / Double(totalBytes)))
    }

    public init(
        gid: String,
        title: String,
        status: String,
        completedBytes: Int64,
        totalBytes: Int64,
        downloadSpeed: Int64,
        saveDir: String,
        files: [String] = [],
        errorMessage: String? = nil
    ) {
        self.gid = gid
        self.title = title
        self.status = status
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.downloadSpeed = downloadSpeed
        self.saveDir = saveDir
        self.files = files
        self.errorMessage = errorMessage
    }
}

public struct TorrentContentDownloadResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let task: Aria2TorrentTaskDTO

    public init(ok: Bool, task: Aria2TorrentTaskDTO) {
        self.ok = ok
        self.task = task
    }
}

public struct TorrentTaskListResponse: Sendable, Equatable, Codable {
    public let aria2Available: Bool
    public let tasks: [Aria2TorrentTaskDTO]

    public init(aria2Available: Bool, tasks: [Aria2TorrentTaskDTO]) {
        self.aria2Available = aria2Available
        self.tasks = tasks
    }
}
