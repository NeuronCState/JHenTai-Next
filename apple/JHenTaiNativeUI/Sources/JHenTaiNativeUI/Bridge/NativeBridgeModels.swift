import Foundation

// MARK: - App & Bootstrap

public struct NativeBootstrapState: Sendable, Equatable, Codable {
    public var protocolVersion: Int
    public var ready: Bool
    public var nativeMode: Bool
    public var appleVisualStyle: Bool
    public var preferNativeAppleUI: Bool?
    public var useNativeAppleUI: Bool?
    public var themeMode: String
    public var locale: String
    public var hasLoggedIn: Bool
    public var userName: String?
    public var lockEnabled: Bool
    public var isOS26Plus: Bool
    public var site: String
    public var listMode: String
    public var pageListMode: [String: String]?
    public var favoriteTagNames: [String]?
    public var enableAuthOnResume: Bool?
    public var autoTranslateGalleryText: Bool?
    public var enablePasswordAuth: Bool?
    public var enableBiometricAuth: Bool?
    public var supportBiometricAuth: Bool?
    /// Existing MD5 hex of the app PIN. Never log this value.
    public var encryptedPassword: String?
    public var silentModeActive: Bool?
    public var isLiteEdition: Bool?
    public var logDirPath: String?

    public var effectiveUseNativeAppleUI: Bool {
        useNativeAppleUI ?? appleVisualStyle
    }

    public init(
        protocolVersion: Int = NativeBridgeChannels.protocolVersion,
        ready: Bool = false,
        nativeMode: Bool = true,
        appleVisualStyle: Bool = true,
        preferNativeAppleUI: Bool? = nil,
        useNativeAppleUI: Bool? = nil,
        themeMode: String = "system",
        locale: String = "en_US",
        hasLoggedIn: Bool = false,
        userName: String? = nil,
        lockEnabled: Bool = false,
        isOS26Plus: Bool = true,
        site: String = "EH",
        listMode: String = "waterfallFlowBig",
        pageListMode: [String: String]? = nil,
        favoriteTagNames: [String]? = nil,
        enableAuthOnResume: Bool? = nil,
        autoTranslateGalleryText: Bool? = nil,
        enablePasswordAuth: Bool? = nil,
        enableBiometricAuth: Bool? = nil,
        supportBiometricAuth: Bool? = nil,
        encryptedPassword: String? = nil,
        silentModeActive: Bool? = nil,
        isLiteEdition: Bool? = nil,
        logDirPath: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.ready = ready
        self.nativeMode = nativeMode
        self.appleVisualStyle = appleVisualStyle
        self.preferNativeAppleUI = preferNativeAppleUI
        self.useNativeAppleUI = useNativeAppleUI
        self.themeMode = themeMode
        self.locale = locale
        self.hasLoggedIn = hasLoggedIn
        self.userName = userName
        self.lockEnabled = lockEnabled
        self.isOS26Plus = isOS26Plus
        self.site = site
        self.listMode = listMode
        self.pageListMode = pageListMode
        self.favoriteTagNames = favoriteTagNames
        self.enableAuthOnResume = enableAuthOnResume
        self.autoTranslateGalleryText = autoTranslateGalleryText
        self.enablePasswordAuth = enablePasswordAuth
        self.enableBiometricAuth = enableBiometricAuth
        self.supportBiometricAuth = supportBiometricAuth
        self.encryptedPassword = encryptedPassword
        self.silentModeActive = silentModeActive
        self.isLiteEdition = isLiteEdition
        self.logDirPath = logDirPath
    }

    public var appLockPolicy: AppLockPolicy {
        AppLockPolicy(
            enablePasswordAuth: enablePasswordAuth ?? false,
            enableBiometricAuth: enableBiometricAuth ?? false,
            supportBiometricAuth: supportBiometricAuth ?? false,
            encryptedPassword: encryptedPassword ?? ""
        )
    }
}

public struct TranslateGalleryTextResponse: Sendable, Equatable, Codable {
    public let text: String
    public let translated: String
    public let enabled: Bool
}

public struct SetNativeModeResponse: Sendable, Equatable, Codable {
    public let nativeMode: Bool
    public let flutterUiMounted: Bool
}

public struct SetAppleVisualStyleResponse: Sendable, Equatable, Codable {
    public let appleVisualStyle: Bool
    public let preferNativeAppleUI: Bool?
    public let useNativeAppleUI: Bool?

    public var effectiveUseNativeAppleUI: Bool {
        useNativeAppleUI ?? appleVisualStyle
    }
}

public struct SetThemeModeResponse: Sendable, Equatable, Codable {
    public let themeMode: String
}

public struct LocalizedStringsResponse: Sendable, Equatable, Codable {
    public let locale: String
    public let strings: [String: String]
}

// MARK: - Events (`jhentai/native_events`)

public struct ToastEvent: Sendable, Equatable, Codable, Identifiable {
    public var id: UUID = UUID()
    public let message: String
    public let isCenter: Bool
    public let isShort: Bool

    enum CodingKeys: String, CodingKey {
        case message, isCenter, isShort
    }

    public init(message: String, isCenter: Bool = false, isShort: Bool = true) {
        self.message = message
        self.isCenter = isCenter
        self.isShort = isShort
    }
}

public struct SnackEvent: Sendable, Equatable, Codable, Identifiable {
    public var id: UUID = UUID()
    public let title: String
    public let message: String
    public let isShort: Bool
    public let hasAction: Bool
    public let actionId: String?

    enum CodingKeys: String, CodingKey {
        case title, message, isShort, hasAction, actionId
    }

    public init(
        title: String,
        message: String,
        isShort: Bool = true,
        hasAction: Bool = false,
        actionId: String? = nil
    ) {
        self.title = title
        self.message = message
        self.isShort = isShort
        self.hasAction = hasAction
        self.actionId = actionId
    }
}

public struct SettingsChangedEvent: Sendable, Equatable, Codable {
    public let section: String
    public let key: String
    public let value: JSONValue?
    public let bootstrapState: NativeBootstrapState?
}

public struct DownloadProgressEvent: Sendable, Equatable, Codable {
    public let kind: String // "gallery" | "archive"
    public let gid: Int
    public let status: String
    public let downloadedCount: Int
    public let totalCount: Int
    public let speed: String?
    public let progress: Double
}

public enum NativeBridgeEvent: Sendable, Equatable {
    case engineReady(NativeBootstrapState)
    case uiToast(ToastEvent)
    case uiSnack(SnackEvent)
    case settingsChanged(SettingsChangedEvent)
    case downloadProgress(DownloadProgressEvent)
    case appOpenUrl(String)
    case aiModelProgress(AIModelProgressEvent)
    case lanPairingRequest(LanPairingRequestDTO)
    case lanSilentModeChanged(Bool)
    case unknown(String)

    public static func parse(from box: BridgeBox) -> NativeBridgeEvent? {
        guard let dict = box.dictionary,
              let type = dict["type"] as? String else {
            return nil
        }
        let payloadBox = BridgeBox(dict["payload"])
        let decoder = JSONDecoder()
        switch type {
        case "engine.ready":
            if let state = try? payloadBox.decode(NativeBootstrapState.self, decoder: decoder) {
                return .engineReady(state)
            }
        case "ui.toast":
            if let toast = try? payloadBox.decode(ToastEvent.self, decoder: decoder) {
                return .uiToast(toast)
            }
        case "ui.snack":
            if let snack = try? payloadBox.decode(SnackEvent.self, decoder: decoder) {
                return .uiSnack(snack)
            }
        case "settings.changed":
            if let changed = try? payloadBox.decode(SettingsChangedEvent.self, decoder: decoder) {
                return .settingsChanged(changed)
            }
        case "download.progress":
            if let progress = try? payloadBox.decode(DownloadProgressEvent.self, decoder: decoder) {
                return .downloadProgress(progress)
            }
        case "app.openUrl":
            if let url = payloadBox.dictionary?["url"] as? String, !url.isEmpty {
                return .appOpenUrl(url)
            }
        case "ai.modelProgress":
            if let progress = try? payloadBox.decode(AIModelProgressEvent.self, decoder: decoder) {
                return .aiModelProgress(progress)
            }
        case "lan.pairingRequest":
            if let req = try? payloadBox.decode(LanPairingRequestDTO.self, decoder: decoder) {
                return .lanPairingRequest(req)
            }
        case "lan.silentModeChanged":
            let enabled = payloadBox.dictionary?["enabled"] as? Bool ?? false
            return .lanSilentModeChanged(enabled)
        default:
            return .unknown(type)
        }
        return nil
    }
}

// MARK: - Image Resolution

public struct ResolvedImageResult: Sendable, Equatable, Codable {
    public let filePath: String
    public let cached: Bool
    public let mimeType: String?
    public let imageBase64: String?

    public init(filePath: String, cached: Bool, mimeType: String? = nil, imageBase64: String? = nil) {
        self.filePath = filePath
        self.cached = cached
        self.mimeType = mimeType
        self.imageBase64 = imageBase64
    }
}

// MARK: - Gallery & Search

public enum GallerySource: String, Sendable, CaseIterable, Codable, Identifiable {
    case gallery
    case popular
    case ranklist
    case watched
    case favorite
    case history
    case search

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .gallery: return "Home"
        case .popular: return "Popular"
        case .ranklist: return "Ranklist"
        case .watched: return "Watched"
        case .favorite: return "Favorite"
        case .history: return "History"
        case .search: return "Search"
        }
    }

    public var systemImage: String {
        switch self {
        case .gallery: return "house"
        case .popular: return "flame"
        case .ranklist: return "chart.bar"
        case .watched: return "eye"
        case .favorite: return "heart"
        case .history: return "clock.arrow.circlepath"
        case .search: return "magnifyingglass"
        }
    }
}

public enum RanklistType: String, Sendable, CaseIterable, Codable, Identifiable {
    case allTime
    case year
    case month
    case yesterday

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .allTime: return "All-Time"
        case .year: return "Past Year"
        case .month: return "Past Month"
        case .yesterday: return "Yesterday"
        }
    }
}

public struct TagDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let namespace: String
    public let key: String
    public let translatedNamespace: String?
    public let tagName: String?
    public let color: Int?
    public let backgroundColor: Int?

    public var id: String { "\(namespace):\(key)" }

    public var displayText: String {
        tagName ?? key
    }

    public init(
        namespace: String,
        key: String,
        translatedNamespace: String? = nil,
        tagName: String? = nil,
        color: Int? = nil,
        backgroundColor: Int? = nil
    ) {
        self.namespace = namespace
        self.key = key
        self.translatedNamespace = translatedNamespace
        self.tagName = tagName
        self.color = color
        self.backgroundColor = backgroundColor
    }
}

public struct GalleryDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let sourceDeviceId: String?
    public let gid: Int
    public let token: String
    public let galleryUrl: String
    public let title: String
    public let category: String
    public let coverUrl: String
    public let coverWidth: Double?
    public let coverHeight: Double?
    public let coverPath: String?
    public let pageCount: Int?
    public let rating: Double
    public let hasRated: Bool
    public let isFavorite: Bool
    public let favoriteTagIndex: Int?
    public let favoriteTagName: String?
    public let language: String?
    public let uploader: String?
    public let publishTime: String
    public let lastReadTime: String?
    public let readDate: String?
    public let isExpunged: Bool
    public let tags: [TagDTO]

    public var id: Int { gid }

    public init(
        gid: Int,
        token: String,
        galleryUrl: String,
        title: String,
        category: String,
        coverUrl: String,
        coverWidth: Double? = nil,
        coverHeight: Double? = nil,
        coverPath: String? = nil,
        pageCount: Int? = nil,
        rating: Double = 0,
        hasRated: Bool = false,
        isFavorite: Bool = false,
        favoriteTagIndex: Int? = nil,
        favoriteTagName: String? = nil,
        language: String? = nil,
        uploader: String? = nil,
        publishTime: String = "",
        isExpunged: Bool = false,
        tags: [TagDTO] = [],
        sourceDeviceId: String? = nil,
        lastReadTime: String? = nil,
        readDate: String? = nil
    ) {
        self.sourceDeviceId = sourceDeviceId
        self.gid = gid
        self.token = token
        self.galleryUrl = galleryUrl
        self.title = title
        self.category = category
        self.coverUrl = coverUrl
        self.coverWidth = coverWidth
        self.coverHeight = coverHeight
        self.coverPath = coverPath
        self.pageCount = pageCount
        self.rating = rating
        self.hasRated = hasRated
        self.isFavorite = isFavorite
        self.favoriteTagIndex = favoriteTagIndex
        self.favoriteTagName = favoriteTagName
        self.language = language
        self.uploader = uploader
        self.publishTime = publishTime
        self.lastReadTime = lastReadTime
        self.readDate = readDate
        self.isExpunged = isExpunged
        self.tags = tags
    }
}

public struct GalleryListResponse: Sendable, Equatable, Codable {
    public let source: String
    public let galleries: [GalleryDTO]
    public let prevGid: String?
    public let nextGid: String?
    public let totalCount: Int?
    public let totalCountDisplay: String?
    public let hasMore: Bool

    public init(
        source: String,
        galleries: [GalleryDTO],
        prevGid: String? = nil,
        nextGid: String? = nil,
        totalCount: Int? = nil,
        totalCountDisplay: String? = nil,
        hasMore: Bool = false
    ) {
        self.source = source
        self.galleries = galleries
        self.prevGid = prevGid
        self.nextGid = nextGid
        self.totalCount = totalCount
        self.totalCountDisplay = totalCountDisplay
        self.hasMore = hasMore
    }

    enum CodingKeys: String, CodingKey {
        case source, galleries, prevGid, nextGid, totalCount, totalCountDisplay, hasMore
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.source = try container.decode(String.self, forKey: .source)
        self.galleries = try container.decode([GalleryDTO].self, forKey: .galleries)
        self.prevGid = try container.decodeIfPresent(String.self, forKey: .prevGid)
        self.nextGid = try container.decodeIfPresent(String.self, forKey: .nextGid)
        self.hasMore = try container.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false

        let explicitDisplay = try container.decodeIfPresent(String.self, forKey: .totalCountDisplay)
        if let intVal = try? container.decodeIfPresent(Int.self, forKey: .totalCount) {
            self.totalCount = intVal
            self.totalCountDisplay = explicitDisplay
        } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .totalCount) {
            let digitsOnly = strVal.filter(\.isNumber)
            self.totalCount = Int(digitsOnly)
            self.totalCountDisplay = explicitDisplay ?? (strVal.isEmpty ? nil : strVal)
        } else {
            self.totalCount = nil
            self.totalCountDisplay = explicitDisplay
        }
    }
}

public struct QuickSearchItem: Sendable, Equatable, Codable, Identifiable {
    public let name: String
    public let searchConfig: [String: JSONValue]

    public var id: String { name }
}

public struct FileSearchResponse: Sendable, Equatable, Codable {
    public let redirectUrl: String

    public init(redirectUrl: String) {
        self.redirectUrl = redirectUrl
    }
}

public struct ListFilterResponse: Sendable, Equatable, Codable {
    public let source: String
    public let searchConfig: [String: JSONValue]

    public init(source: String, searchConfig: [String: JSONValue]) {
        self.source = source
        self.searchConfig = searchConfig
    }
}

public struct QuickSearchListResponse: Sendable, Equatable, Codable {
    public let items: [QuickSearchItem]
}

public struct SearchHistoryItem: Sendable, Equatable, Codable, Identifiable {
    public let rawKeyword: String
    public let translatedKeyword: String?

    public var id: String { rawKeyword }
}

public struct SearchHistoryResponse: Sendable, Equatable, Codable {
    public let items: [SearchHistoryItem]
}

public struct TagSuggestionItem: Sendable, Equatable, Codable, Identifiable {
    public let namespace: String
    public let key: String
    public let translatedNamespace: String?
    public let tagName: String?
    public let intro: String?

    public var id: String { "\(namespace):\(key)" }

    public var queryToken: String {
        if key.contains(" ") {
            return "\(namespace):\"\(key)$\""
        }
        return "\(namespace):\(key)$"
    }
}

public struct TagSuggestionsResponse: Sendable, Equatable, Codable {
    public let items: [TagSuggestionItem]
}

// MARK: - Gallery Details

public struct ThumbnailDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let href: String
    public let thumbUrl: String
    public let isLarge: Bool
    public let thumbWidth: Double?
    public let thumbHeight: Double?
    public let offset: Double?

    public var id: String { href }
}

public struct CommentDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let id: Int
    public let username: String?
    public let score: String
    public let contentText: String
    public let contentHtml: String
    public let time: String
    public let lastEditTime: String?
    public let fromMe: Bool
    public let votedUp: Bool
    public let votedDown: Bool
}

public struct GalleryDetailDTO: Sendable, Equatable, Codable {
    public let gid: Int
    public let token: String
    public let galleryUrl: String
    public let rawTitle: String
    public let japaneseTitle: String?
    public let category: String
    public let coverUrl: String
    public let coverWidth: Double?
    public let coverHeight: Double?
    public let pageCount: Int
    public let rating: Double
    public let realRating: Double
    public let hasRated: Bool
    public let ratingCount: Int
    public let isFavorite: Bool
    public let favoriteTagIndex: Int?
    public let favoriteTagName: String?
    public let favoriteCount: Int
    public let language: String
    public let uploader: String?
    public let publishTime: String
    public let isExpunged: Bool
    public let size: String
    public let torrentCount: String
    public let thumbnailsPageCount: Int
    public let tags: [String: [TagDTO]]
    public let thumbnails: [ThumbnailDTO]
    public let comments: [CommentDTO]
    public let favoriteTagNames: [String]?
    public var totalAvailableCredits: Int? = nil
    public var totalAvailableGp: Int? = nil
    public var preferredArchiveAccount: String? = nil
}

public struct FetchThumbnailsResponse: Sendable, Equatable, Codable {
    public let pageIndex: Int
    public let thumbnails: [ThumbnailDTO]
}

public struct FetchCommentsResponse: Sendable, Equatable, Codable {
    public let comments: [CommentDTO]
}

public struct FavoriteToggleResponse: Sendable, Equatable, Codable {
    public let gid: Int
    public let isFavorite: Bool
    public let favoriteTagIndex: Int?
    public let favoriteTagName: String?
}

// MARK: - Downloads

public struct DownloadedGalleryDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let gid: Int
    public let token: String
    public let title: String
    public let category: String
    public let pageCount: Int
    public let downloadedCount: Int
    public let status: String
    public let group: String
    public let coverUrl: String
    public let coverPath: String?
    public let insertTime: String
    public let speed: String?
    public var readIndex: Int? = nil

    public var id: Int { gid }

    public var progress: Double {
        guard pageCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(downloadedCount) / Double(pageCount)))
    }
}

public struct DownloadedArchiveDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let gid: Int
    public let token: String
    public let title: String
    public let category: String
    public let pageCount: Int
    public let size: Int
    public let downloadedBytes: Int
    public let status: String
    public let group: String
    public let coverUrl: String
    public let coverPath: String?
    public let insertTime: String
    public let speed: String?

    public var id: Int { gid }

    public var progress: Double {
        guard size > 0 else { return 0 }
        return min(1.0, max(0.0, Double(downloadedBytes) / Double(size)))
    }
}

public struct LocalGalleryDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let title: String
    public let path: String
    public let pageCount: Int
    public let coverPath: String?
    public let isFromEHViewer: Bool
    public var modifiedMillis: Int? = nil

    public var id: String { path }
}

public struct CachedGalleryDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let gid: Int
    public let token: String
    public let title: String
    public let galleryUrl: String
    public let category: String
    public let pageCount: Int
    public let cachedCount: Int
    public let isComplete: Bool
    public let source: String
    public let coverUrl: String?
    public let coverPath: String?
    public let lanDeviceId: String?
    public let lanDeviceName: String?
    public let daysLeft: Int?
    public let expired: Bool?
    public let isMaterializing: Bool?

    public var id: Int { gid }

    public init(
        gid: Int,
        token: String,
        title: String,
        galleryUrl: String,
        category: String = "",
        pageCount: Int,
        cachedCount: Int,
        isComplete: Bool,
        source: String = "local",
        coverUrl: String? = nil,
        coverPath: String? = nil,
        lanDeviceId: String? = nil,
        lanDeviceName: String? = nil,
        daysLeft: Int? = nil,
        expired: Bool? = nil,
        isMaterializing: Bool? = nil
    ) {
        self.gid = gid
        self.token = token
        self.title = title
        self.galleryUrl = galleryUrl
        self.category = category
        self.pageCount = pageCount
        self.cachedCount = cachedCount
        self.isComplete = isComplete
        self.source = source
        self.coverUrl = coverUrl
        self.coverPath = coverPath
        self.lanDeviceId = lanDeviceId
        self.lanDeviceName = lanDeviceName
        self.daysLeft = daysLeft
        self.expired = expired
        self.isMaterializing = isMaterializing
    }
}

public struct DownloadSummaryDTO: Sendable, Equatable, Codable {
    public let galleries: [DownloadedGalleryDTO]
    public let archives: [DownloadedArchiveDTO]
    public let localGalleries: [LocalGalleryDTO]
    public let cachedGalleries: [CachedGalleryDTO]?
    public let groups: [String]

    public init(
        galleries: [DownloadedGalleryDTO],
        archives: [DownloadedArchiveDTO],
        localGalleries: [LocalGalleryDTO],
        cachedGalleries: [CachedGalleryDTO]? = nil,
        groups: [String]
    ) {
        self.galleries = galleries
        self.archives = archives
        self.localGalleries = localGalleries
        self.cachedGalleries = cachedGalleries
        self.groups = groups
    }

    public static let empty = DownloadSummaryDTO(
        galleries: [],
        archives: [],
        localGalleries: [],
        cachedGalleries: [],
        groups: []
    )
}

// MARK: - Settings

public struct SettingsSnapshot: Sendable, Equatable, Codable {
    public var style: [String: JSONValue]
    public var preference: [String: JSONValue]
    public var site: [String: JSONValue]
    public var eh: [String: JSONValue]
    public var network: [String: JSONValue]
    public var download: [String: JSONValue]
    public var read: [String: JSONValue]
    public var security: [String: JSONValue]
    public var user: [String: JSONValue]

    public init(
        style: [String: JSONValue] = [:],
        preference: [String: JSONValue] = [:],
        site: [String: JSONValue] = [:],
        eh: [String: JSONValue] = [:],
        network: [String: JSONValue] = [:],
        download: [String: JSONValue] = [:],
        read: [String: JSONValue] = [:],
        security: [String: JSONValue] = [:],
        user: [String: JSONValue] = [:]
    ) {
        self.style = style
        self.preference = preference
        self.site = site
        self.eh = eh
        self.network = network
        self.download = download
        self.read = read
        self.security = security
        self.user = user
    }
}

public struct SettingsUpdateResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let section: String
    public let key: String
    public let value: JSONValue?
}
