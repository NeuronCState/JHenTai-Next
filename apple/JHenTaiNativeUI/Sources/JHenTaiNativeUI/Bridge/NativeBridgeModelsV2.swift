import Foundation

// MARK: - Reader v2 DTOs

public enum ReaderSourceKind: String, Sendable, Equatable, Hashable, Codable {
    case online
    case downloaded
    case archive
    case local
}

/// Launch descriptor used to open `ReaderView` from Gallery Detail, Downloads, or Local Galleries.
public struct ReaderLaunchRequest: Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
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

    public init(
        source: ReaderSourceKind,
        gid: Int? = nil,
        token: String? = nil,
        galleryUrl: String? = nil,
        localPath: String? = nil,
        title: String,
        initialIndex: Int? = nil,
        pageCount: Int? = nil,
        thumbnails: [Int: ThumbnailDTO] = [:]
    ) {
        self.id = UUID()
        self.source = source
        self.gid = gid
        self.token = token
        self.galleryUrl = galleryUrl
        self.localPath = localPath
        self.title = title
        self.initialIndex = initialIndex
        self.pageCount = pageCount
        self.thumbnails = thumbnails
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
    public var enableTappingToTurnPage: Bool
    public var reverseTurnPageDirection: Bool
    public var enableKeyboardNavigation: Bool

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
        enableTappingToTurnPage: Bool = true,
        reverseTurnPageDirection: Bool = false,
        enableKeyboardNavigation: Bool = true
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
        self.enableTappingToTurnPage = enableTappingToTurnPage
        self.reverseTurnPageDirection = reverseTurnPageDirection
        self.enableKeyboardNavigation = enableKeyboardNavigation
    }

    enum CodingKeys: String, CodingKey {
        case readDirection, keepScreenAwake, enableImmersiveMode, showThumbnails, showStatusInfo
        case displayFirstPageAlone, autoModeInterval, enablePageTurnByVolumeKeys, enableDoubleTapToScaleUp
        case enableTappingToTurnPage, reverseTurnPageDirection, enableKeyboardNavigation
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
        self.enableTappingToTurnPage = try c.decodeIfPresent(Bool.self, forKey: .enableTappingToTurnPage) ?? true
        self.reverseTurnPageDirection = try c.decodeIfPresent(Bool.self, forKey: .reverseTurnPageDirection) ?? false
        self.enableKeyboardNavigation = try c.decodeIfPresent(Bool.self, forKey: .enableKeyboardNavigation) ?? true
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
    public let translatedBlocks: [TranslatedTextBlockDTO]?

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
        translatedBlocks: [TranslatedTextBlockDTO]? = nil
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
    }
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
