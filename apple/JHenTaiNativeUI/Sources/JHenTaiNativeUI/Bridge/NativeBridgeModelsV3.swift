import Foundation

// MARK: - Account & Auth v3 DTOs

public struct AccountStatusDTO: Sendable, Equatable, Codable {
    public let hasLoggedIn: Bool
    public let userName: String?
    public let nickName: String?
    public let ipbMemberId: Int?
    public let avatarImgUrl: String?
    public let site: String
    public let cookieCount: Int
    public let dailyClaim: Bool?
    public let lastDailyReward: String?
}

public struct BridgeCookieDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let name: String
    public let value: String
    public let domain: String?
    public let path: String?

    public var id: String { "\(domain ?? "")|\(name)" }

    public init(name: String, value: String, domain: String? = nil, path: String? = nil) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
    }
}

public struct AccountLoginResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let hasLoggedIn: Bool
    public let userName: String?
    public let ipbMemberId: Int?
}

public struct AccountCookiesResponse: Sendable, Equatable, Codable {
    public let cookies: [BridgeCookieDTO]
}

public struct SimpleOKResponse: Sendable, Equatable, Codable {
    public let ok: Bool
}

// MARK: - EH & Tag Sets v3 DTOs

public struct TagSetEntryDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let tagId: Int
    public let namespace: String
    public let key: String
    public let translatedNamespace: String?
    public let tagName: String?
    public let color: String?
    public let weight: Int
    public let watched: Bool
    public let hidden: Bool

    public var id: Int { tagId }
}

public struct TagSetsResponse: Sendable, Equatable, Codable {
    public let tagSetNo: Int
    public let tagSetNames: [String]
    public let enabled: Bool
    public let color: String?
    public let tags: [TagSetEntryDTO]
}

// MARK: - Blocking Rules v3 DTOs

public struct BlockingRuleDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let id: Int?
    public let groupId: String
    public let target: String
    public let attribute: String
    public let pattern: String
    public let expression: String
}

public struct BlockingRuleGroupDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let groupId: String
    public let rules: [BlockingRuleDTO]

    public var id: String { groupId }
}

public struct BlockingRulesResponse: Sendable, Equatable, Codable {
    public let groups: [BlockingRuleGroupDTO]
}

public struct BlockingRuleMutationResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let groupId: String?
    public let enabled: Bool?
}

// MARK: - Network & Proxy v3 DTOs

public struct NetworkProxyConfigDTO: Sendable, Equatable, Codable {
    public var proxyType: String
    public var proxyAddress: String
    public var proxyUsername: String?
    public var hasProxyPassword: Bool
    public var enableDomainFronting: Bool
    public var connectTimeout: Int
    public var receiveTimeout: Int
    public var enableSmartCache: Bool
    public var smartCacheMaxSizeMB: Int

    public init(
        proxyType: String = "system",
        proxyAddress: String = "",
        proxyUsername: String? = nil,
        hasProxyPassword: Bool = false,
        enableDomainFronting: Bool = false,
        connectTimeout: Int = 6000,
        receiveTimeout: Int = 6000,
        enableSmartCache: Bool = true,
        smartCacheMaxSizeMB: Int = 512
    ) {
        self.proxyType = proxyType
        self.proxyAddress = proxyAddress
        self.proxyUsername = proxyUsername
        self.hasProxyPassword = hasProxyPassword
        self.enableDomainFronting = enableDomainFronting
        self.connectTimeout = connectTimeout
        self.receiveTimeout = receiveTimeout
        self.enableSmartCache = enableSmartCache
        self.smartCacheMaxSizeMB = smartCacheMaxSizeMB
    }
}

// MARK: - LAN Sharing v3 DTOs

public struct LanPeerDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let peerId: String
    public let name: String
    public let host: String
    public let port: Int
    public let trusted: Bool
    public let galleryCount: Int?

    public var id: String { peerId }
}

public struct LanTrustedDeviceDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let deviceId: String
    public let name: String
    public let trustedAt: String?
    public let permissions: [String]?
    public let connected: Bool?
    public let sentBytes: Int?
    public let receivedBytes: Int?
    public let transferredBytes: Int?
    /// `LanPeerConnectionState` name; absent in older payloads.
    public var state: String? = nil
    /// `LanConnectionIssue` name, only while something is wrong.
    public var issue: String? = nil
    public var lastConnectedAt: String? = nil

    public var id: String { deviceId }
}

public struct LanReconnectResponse: Sendable, Equatable, Codable {
    public let connected: Bool
    public let issue: String?
}

public struct LanConnectedDeviceTrafficDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let deviceId: String
    public let name: String
    public let sentBytes: Int
    public let receivedBytes: Int
    public let transferredBytes: Int

    /// Seen from this device: sending to the peer, receiving from it.
    public var sendBytesPerSecond: Int? = nil
    public var receiveBytesPerSecond: Int? = nil

    public var id: String { deviceId }
}

public struct LanHostTaskItemDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let id: String
    public let kind: String
    public let title: String
    public let subtitle: String?
    public let status: String
    public let progress: Double?
    public let deviceName: String?
}

public struct LanHostDashboardStatsDTO: Sendable, Equatable, Codable {
    public let downloadedGalleryCount: Int
    public let localGalleryCount: Int
    public let totalGalleryCount: Int
    public let localDownloadBytes: Int
    public let localCacheBytes: Int
    public let sentBytes: Int
    public let receivedBytes: Int
    public let totalTransferredBytes: Int
    public let connectedDevices: [LanConnectedDeviceTrafficDTO]
    public let activeTaskCount: Int?
    public let queuedTaskCount: Int?
    public let tasks: [LanHostTaskItemDTO]?
}

public struct LanSilentModeResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let enabled: Bool
}

public enum LanIndicatorState: Sendable, Equatable {
    case connected
    case enabledIdle
    case disabled
}

public struct LanPairingRequestDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let requestId: String
    public let deviceId: String
    public let deviceName: String
    public let host: String
    public let permissions: [String]
    /// "incoming" (default) or "outgoing": this device started the pairing.
    public var direction: String? = nil
    /// Short authentication code; absent for legacy plaintext pairing.
    public var verificationCode: String? = nil
    public var legacy: Bool? = nil

    public var id: String { requestId }
    public var isOutgoing: Bool { direction == "outgoing" }
    public var isLegacy: Bool { legacy == true }
    public var formattedCode: String? {
        guard let code = verificationCode, code.count == 6 else { return verificationCode }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }
}

public struct LanHandoffItemDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let deviceId: String
    public let deviceName: String
    public let gid: Int
    public let token: String
    public let title: String
    public let coverUrl: String?
    public let pageIndex: Int
    public let totalPages: Int?
    public let updatedAt: String?

    public var id: String { "\(deviceId):\(gid)" }
}

public struct LanRemoteDownloadResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let deviceName: String?
    public let error: String?
}

public struct LanMoveCacheResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let movedCount: Int?
    public let message: String?
}

public struct LanMigrateModelsResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let migratedCount: Int?
    public let skippedCount: Int?
    public let pendingCount: Int?
    public let deviceName: String?
    public let message: String?
}

public struct LanMigrateDownloadsResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let migratedCount: Int?
    public let failedCount: Int?
    public let pendingCount: Int?
    public let deviceName: String?
    public let message: String?
}

public struct LanStatusDTO: Sendable, Equatable, Codable {
    public let enabled: Bool
    public let serverRunning: Bool
    public let serverPort: Int?
    public let deviceName: String
    public let deviceId: String
    public let hostRoleEnabled: Bool?
    public let zeroStorage: Bool?
    public let hasActiveHost: Bool?
    public let activeHostName: String?
    public let activeHostDeviceId: String?
    public let downloadHostDeviceId: String?
    public let computeWorkerEnabled: Bool?
    public let shareDownloads: Bool?
    public let shareImageCache: Bool?
    public let shareTranslationResults: Bool?
    public let shareTranslationCompute: Bool?
    public let shareOcrCompute: Bool?
    public let shareLoginState: Bool?
    public let shareApplicationHistory: Bool?
    public let shareApplicationSettings: Bool?
    public let shareSuperResolutionCompute: Bool?
    public let shareModelManagement: Bool?
    public let shareReadProgress: Bool?
    public let peers: [LanPeerDTO]
    public let trustedDevices: [LanTrustedDeviceDTO]
    public let connectedPeerCount: Int?
    public let sentBytes: Int?
    public let receivedBytes: Int?
    public let totalTransferredBytes: Int?
    public let pendingPairingRequests: [LanPairingRequestDTO]?
    public let handoffItems: [LanHandoffItemDTO]?

    public var effectiveConnectedPeerCount: Int {
        if let connectedPeerCount {
            return connectedPeerCount
        }
        return trustedDevices.filter { $0.connected == true }.count
    }

    public var indicatorState: LanIndicatorState {
        if !enabled && !serverRunning {
            return .disabled
        }
        return effectiveConnectedPeerCount > 0 ? .connected : .enabledIdle
    }
}

public struct LanUpdateConfigResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let status: LanStatusDTO?
}

public struct LanRespondPairingResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let approved: Bool
}

public struct LanHandoffSyncResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let syncedCount: Int
}

public struct AISpeakTextResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let audioPath: String?
    public let audioBase64: String?
    public let speed: Double?
    public let volume: Double?
}

public struct AIModelItemDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let id: String
    public let area: String // "ocr" | "detection" | "inpaint" | "translation" | "superResolution" | "voice"
    public let architecture: String?
    public let name: String
    public let description: String?
    public let sizeLabel: String?
    public let isInstalled: Bool
    public let isDownloading: Bool
    public let isSelected: Bool
    public let recommended: Bool
    public let recommendationReason: String?
    public let progress: Double
    /// All bytes arrived and the files are being checked.
    public let isVerifying: Bool
    /// Voice only: false when nothing on the host can run the installed model.
    public let runtimeReady: Bool?
    public let runtimeCommand: String?
    /// The host can install the missing runtime by itself.
    public let runtimeInstallable: Bool
    public let isInstallingRuntime: Bool
    public let runtimeError: String?

    public init(
        id: String,
        area: String,
        architecture: String? = nil,
        name: String,
        description: String? = nil,
        sizeLabel: String? = nil,
        isInstalled: Bool,
        isDownloading: Bool,
        isSelected: Bool = false,
        recommended: Bool = false,
        recommendationReason: String? = nil,
        progress: Double,
        isVerifying: Bool = false,
        runtimeReady: Bool? = nil,
        runtimeCommand: String? = nil,
        runtimeInstallable: Bool = false,
        isInstallingRuntime: Bool = false,
        runtimeError: String? = nil
    ) {
        self.id = id
        self.area = area
        self.architecture = architecture
        self.name = name
        self.description = description
        self.sizeLabel = sizeLabel
        self.isInstalled = isInstalled
        self.isDownloading = isDownloading
        self.isSelected = isSelected
        self.recommended = recommended
        self.recommendationReason = recommendationReason
        self.progress = progress
        self.isVerifying = isVerifying
        self.runtimeReady = runtimeReady
        self.runtimeCommand = runtimeCommand
        self.runtimeInstallable = runtimeInstallable
        self.isInstallingRuntime = isInstallingRuntime
        self.runtimeError = runtimeError
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        area = try container.decode(String.self, forKey: .area)
        architecture = try container.decodeIfPresent(String.self, forKey: .architecture)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        sizeLabel = try container.decodeIfPresent(String.self, forKey: .sizeLabel)
        isInstalled = try container.decode(Bool.self, forKey: .isInstalled)
        isDownloading = try container.decode(Bool.self, forKey: .isDownloading)
        isSelected = try container.decodeIfPresent(Bool.self, forKey: .isSelected) ?? false
        recommended = try container.decodeIfPresent(Bool.self, forKey: .recommended) ?? false
        recommendationReason = try container.decodeIfPresent(String.self, forKey: .recommendationReason)
        progress = try container.decode(Double.self, forKey: .progress)
        isVerifying = try container.decodeIfPresent(Bool.self, forKey: .isVerifying) ?? false
        runtimeReady = try container.decodeIfPresent(Bool.self, forKey: .runtimeReady)
        runtimeCommand = try container.decodeIfPresent(String.self, forKey: .runtimeCommand)
        runtimeInstallable = try container.decodeIfPresent(Bool.self, forKey: .runtimeInstallable) ?? false
        isInstallingRuntime = try container.decodeIfPresent(Bool.self, forKey: .isInstallingRuntime) ?? false
        runtimeError = try container.decodeIfPresent(String.self, forKey: .runtimeError)
    }

    public func withSelected(_ selected: Bool) -> AIModelItemDTO {
        AIModelItemDTO(
            id: id,
            area: area,
            architecture: architecture,
            name: name,
            description: description,
            sizeLabel: sizeLabel,
            isInstalled: isInstalled,
            isDownloading: isDownloading,
            isSelected: selected,
            recommended: recommended,
            recommendationReason: recommendationReason,
            progress: progress,
            isVerifying: isVerifying,
            runtimeReady: runtimeReady,
            runtimeCommand: runtimeCommand,
            runtimeInstallable: runtimeInstallable,
            isInstallingRuntime: isInstallingRuntime,
            runtimeError: runtimeError
        )
    }
}

public struct AIModelListResponse: Sendable, Equatable, Codable {
    public let models: [AIModelItemDTO]
}

public struct AIModelDownloadResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let started: Bool
    public let id: String
    public let area: String
}

public struct AIModelCancelResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let id: String
}

public struct AIModelDeleteResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let id: String
    public let area: String
}

public struct AIModelProgressEvent: Sendable, Equatable, Codable {
    public let id: String
    public let area: String
    public let progress: Double
    public let status: String // "downloading" | "verifying" | "installing_runtime" | "installed" | "not_installed" | "failed"
    public let error: String?
    public let receivedBytes: Int?
    public let totalBytes: Int?
    public let speedBytesPerSecond: Double?

    public var isActive: Bool { ["downloading", "verifying", "installing_runtime"].contains(status) }

    public var formattedSpeed: String? {
        guard let bps = speedBytesPerSecond, bps > 0 else { return nil }
        let mb = 1024.0 * 1024.0
        if bps >= mb {
            return String(format: "%.1f MB/s", bps / mb)
        }
        if bps >= 1024.0 {
            return String(format: "%.0f KB/s", bps / 1024.0)
        }
        return String(format: "%.0f B/s", bps)
    }
}

public struct LanSetEnabledResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let enabled: Bool
}

public struct LanPeerGalleriesResponse: Sendable, Equatable, Codable {
    public let peerId: String
    public let galleries: [GalleryDTO]
}

// MARK: - Download Extra Paths & Archive Bot v3 DTOs

public struct ExtraScanPathsResponse: Sendable, Equatable, Codable {
    public let ok: Bool?
    public let paths: [String]
}

public struct ArchiveBotStatusDTO: Sendable, Equatable, Codable {
    public var botType: String
    public var apiAddress: String?
    public var hasApiKey: Bool
    public var isReady: Bool
    public var useProxyServer: Bool
    public var supportsCheckIn: Bool
}

public struct ArchiveBotSaveResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let isReady: Bool
}

public struct ArchiveBotCheckInResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let message: String?
    public let getGP: Int?
    public let currentGP: Int?
}

// MARK: - AI / Inference / Translation / Super-Res v3 DTOs

public struct AIStatusDTO: Sendable, Equatable, Codable {
    public var inference: [String: JSONValue]
    public var imageTranslation: [String: JSONValue]
    public var superResolution: [String: JSONValue]
    public var fishAudio: [String: JSONValue]

    public init(
        inference: [String: JSONValue],
        imageTranslation: [String: JSONValue],
        superResolution: [String: JSONValue],
        fishAudio: [String: JSONValue] = [:]
    ) {
        self.inference = inference
        self.imageTranslation = imageTranslation
        self.superResolution = superResolution
        self.fishAudio = fishAudio
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inference = try container.decodeIfPresent([String: JSONValue].self, forKey: .inference) ?? [:]
        imageTranslation = try container.decodeIfPresent([String: JSONValue].self, forKey: .imageTranslation) ?? [:]
        superResolution = try container.decodeIfPresent([String: JSONValue].self, forKey: .superResolution) ?? [:]
        fishAudio = try container.decodeIfPresent([String: JSONValue].self, forKey: .fishAudio) ?? [:]
    }

    public static let empty = AIStatusDTO(inference: [:], imageTranslation: [:], superResolution: [:], fishAudio: [:])
}

public struct AIUpdateResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let area: String
}

// MARK: - Cloud Sync, Logs, Detailed Settings & Deep Links v3 DTOs

public struct CloudStatusDTO: Sendable, Equatable, Codable {
    public let hasLoggedIn: Bool
    public let configCount: Int
}

public struct CloudConfigItemDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let id: Int
    public let shareCode: String
    public let type: String
    public let version: String
    public let ctime: String
}

public struct CloudConfigListResponse: Sendable, Equatable, Codable {
    public let configs: [CloudConfigItemDTO]
}

public struct CloudUploadResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let shareCode: String?
}

public struct LogFileDTO: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let name: String
    public let path: String
    public let sizeBytes: Int
    public let modifiedAt: String

    public var id: String { path }
}

public struct LogFileListResponse: Sendable, Equatable, Codable {
    public let files: [LogFileDTO]
}

public struct LogFileContentResponse: Sendable, Equatable, Codable {
    public let path: String
    public let content: String
    public let truncated: Bool
}

public struct ClearLogsResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let deletedCount: Int
}

public struct DetailedSettingsSectionResponse: Sendable, Equatable, Codable {
    public let section: String
    public let values: [String: JSONValue]
}

public struct UpdateDetailedSettingsResponse: Sendable, Equatable, Codable {
    public let ok: Bool
    public let section: String
    public let updatedKeys: [String]
}

public struct ResolvedImagePageURLDTO: Sendable, Equatable, Codable {
    public let gid: Int
    public let token: String
    public let galleryUrl: String
    public let pageIndex: Int?
}

public struct AppReleaseAssetDTO: Sendable, Equatable, Codable {
    public let name: String
    public let sizeBytes: Int64
    public let downloadUrl: String
    public let downloaded: Bool
    public let filePath: String
}

public struct AppReleaseDownloadStatusDTO: Sendable, Equatable, Codable {
    public let phase: String
    public let receivedBytes: Int64
    public let totalBytes: Int64
    public let bytesPerSecond: Double
    public let error: String?
    public let tagName: String?
    public let assetName: String?
    public let filePath: String?
}

public struct AppUpdateCheckResultDTO: Sendable, Equatable, Codable {
    public let ok: Bool
    public let currentVersion: String
    public let latestVersion: String?
    public let hasUpdate: Bool
    public let releasesUrl: String
    public let error: String?
    public let channel: String?
    public let currentEdition: String?
    public let releaseTitle: String?
    public let releaseNotes: String?
    public let publishedAt: String?
    public let isPrerelease: Bool?
    public let fromCache: Bool?
    public let issuesUrl: String?
    public let fullAsset: AppReleaseAssetDTO?
    public let liteAsset: AppReleaseAssetDTO?

    public init(
        ok: Bool,
        currentVersion: String,
        latestVersion: String?,
        hasUpdate: Bool,
        releasesUrl: String,
        error: String?,
        channel: String? = nil,
        currentEdition: String? = nil,
        releaseTitle: String? = nil,
        releaseNotes: String? = nil,
        publishedAt: String? = nil,
        isPrerelease: Bool? = nil,
        fromCache: Bool? = nil,
        issuesUrl: String? = nil,
        fullAsset: AppReleaseAssetDTO? = nil,
        liteAsset: AppReleaseAssetDTO? = nil
    ) {
        self.ok = ok
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.hasUpdate = hasUpdate
        self.releasesUrl = releasesUrl
        self.error = error
        self.channel = channel
        self.currentEdition = currentEdition
        self.releaseTitle = releaseTitle
        self.releaseNotes = releaseNotes
        self.publishedAt = publishedAt
        self.isPrerelease = isPrerelease
        self.fromCache = fromCache
        self.issuesUrl = issuesUrl
        self.fullAsset = fullAsset
        self.liteAsset = liteAsset
    }
}
