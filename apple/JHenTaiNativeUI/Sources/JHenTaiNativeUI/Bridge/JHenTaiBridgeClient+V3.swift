import Foundation

public extension JHenTaiBridgeClient {
    // MARK: - Account & Auth v3 RPCs

    func getAccountStatus() async throws -> AccountStatusDTO {
        let box = try await transport.invoke(method: "account.getStatus", arguments: [:])
        return try box.decode(AccountStatusDTO.self)
    }

    func loginWithCookies(_ cookies: [BridgeCookieDTO]) async throws -> AccountLoginResponse {
        let serialized: [[String: any Sendable]] = cookies.map { c in
            var map: [String: any Sendable] = ["name": c.name, "value": c.value]
            if let domain = c.domain { map["domain"] = domain }
            if let path = c.path { map["path"] = path }
            return map
        }
        let box = try await transport.invoke(
            method: "account.loginWithCookies",
            arguments: ["cookies": serialized]
        )
        return try box.decode(AccountLoginResponse.self)
    }

    func getAccountCookies() async throws -> [BridgeCookieDTO] {
        let box = try await transport.invoke(method: "account.getCookies", arguments: [:])
        return try box.decode(AccountCookiesResponse.self).cookies
    }

    @discardableResult
    func logoutAccount() async throws -> SimpleOKResponse {
        let box = try await transport.invoke(method: "account.logout", arguments: [:])
        return try box.decode(SimpleOKResponse.self)
    }

    func getAccountPool() async throws -> AccountPoolSnapshotDTO {
        let box = try await transport.invoke(method: "account.getAccountPool", arguments: [:])
        return try box.decode(AccountPoolSnapshotDTO.self)
    }

    @discardableResult
    func accountPoolAction(
        _ action: String,
        id: String? = nil,
        enabled: Bool? = nil,
        force: Bool? = nil,
        cookies: [BridgeCookieDTO]? = nil,
        cookieHeader: String? = nil,
        userName: String? = nil
    ) async throws -> AccountPoolSnapshotDTO {
        var args: [String: any Sendable] = ["action": action]
        if let id { args["id"] = id }
        if let enabled { args["enabled"] = enabled }
        if let force { args["force"] = force }
        if let cookies {
            let serialized: [[String: any Sendable]] = cookies.map { c in
                var map: [String: any Sendable] = ["name": c.name, "value": c.value]
                if let domain = c.domain { map["domain"] = domain }
                if let path = c.path { map["path"] = path }
                return map
            }
            args["cookies"] = serialized
        } else if let cookieHeader {
            args["cookies"] = cookieHeader
        }
        if let userName, !userName.isEmpty { args["userName"] = userName }
        let box = try await transport.invoke(method: "account.accountPoolAction", arguments: args)
        return try box.decode(AccountPoolSnapshotDTO.self)
    }

    // MARK: - EH & Tag Sets v3 RPCs

    func getTagSets(tagSetNo: Int? = nil) async throws -> TagSetsResponse {
        var args: [String: any Sendable] = [:]
        if let tagSetNo { args["tagSetNo"] = tagSetNo }
        let box = try await transport.invoke(method: "eh.getTagSets", arguments: args)
        return try box.decode(TagSetsResponse.self)
    }

    @discardableResult
    func updateTagSet(
        tagSetNo: Int,
        enable: Bool? = nil,
        color: String? = nil,
        tagId: Int? = nil,
        weight: Int? = nil,
        watched: Bool? = nil,
        hidden: Bool? = nil,
        tagColor: String? = nil
    ) async throws -> SimpleOKResponse {
        var args: [String: any Sendable] = ["tagSetNo": tagSetNo]
        if let enable { args["enable"] = enable }
        if let color { args["color"] = color }
        if let tagId { args["tagId"] = tagId }
        if let weight { args["weight"] = weight }
        if let watched { args["watched"] = watched }
        if let hidden { args["hidden"] = hidden }
        if let tagColor { args["tagColor"] = tagColor }
        let box = try await transport.invoke(method: "eh.updateTagSet", arguments: args)
        return try box.decode(SimpleOKResponse.self)
    }

    @discardableResult
    func deleteTagSetEntry(tagSetNo: Int, watchedTagId: Int) async throws -> SimpleOKResponse {
        let box = try await transport.invoke(
            method: "eh.deleteTagSet",
            arguments: ["tagSetNo": tagSetNo, "watchedTagId": watchedTagId]
        )
        return try box.decode(SimpleOKResponse.self)
    }

    func getImageLimits() async throws -> ImageLimitsDTO {
        let box = try await transport.invoke(method: "eh.getImageLimits", arguments: [:])
        return try box.decode(ImageLimitsDTO.self)
    }

    @discardableResult
    func resetImageLimits() async throws -> ImageLimitsDTO {
        let box = try await transport.invoke(method: "eh.resetImageLimits", arguments: [:])
        return try box.decode(ImageLimitsDTO.self)
    }

    func predictColorLut(imagePath: String) async throws -> Adaptive3DLUTPredictionDTO {
        let box = try await transport.invoke(
            method: "reader.predictColorLut",
            arguments: ["imagePath": imagePath]
        )
        return try box.decode(Adaptive3DLUTPredictionDTO.self)
    }

    func enhanceHdrtvnet(imagePath: String) async throws -> HDRTVNetEnhanceResultDTO {
        let box = try await transport.invoke(
            method: "reader.enhanceHdrtvnet",
            arguments: ["imagePath": imagePath]
        )
        return try box.decode(HDRTVNetEnhanceResultDTO.self)
    }

    // MARK: - Blocking Rules v3 RPCs

    func getBlockingRules() async throws -> [BlockingRuleGroupDTO] {
        let box = try await transport.invoke(method: "blocking.getRules", arguments: [:])
        return try box.decode(BlockingRulesResponse.self).groups
    }

    func addBlockingRule(
        groupId: String? = nil,
        target: String,
        attribute: String,
        pattern: String,
        expression: String
    ) async throws -> BlockingRuleMutationResponse {
        var args: [String: any Sendable] = [
            "target": target,
            "attribute": attribute,
            "pattern": pattern,
            "expression": expression,
        ]
        if let groupId { args["groupId"] = groupId }
        let box = try await transport.invoke(method: "blocking.addRule", arguments: args)
        return try box.decode(BlockingRuleMutationResponse.self)
    }

    @discardableResult
    func deleteBlockingRule(groupId: String) async throws -> SimpleOKResponse {
        let box = try await transport.invoke(
            method: "blocking.deleteRule",
            arguments: ["groupId": groupId]
        )
        return try box.decode(SimpleOKResponse.self)
    }

    @discardableResult
    func toggleBlockingRule(groupId: String, enabled: Bool) async throws -> BlockingRuleMutationResponse {
        let box = try await transport.invoke(
            method: "blocking.toggleRule",
            arguments: ["groupId": groupId, "enabled": enabled]
        )
        return try box.decode(BlockingRuleMutationResponse.self)
    }

    // MARK: - Network & Proxy v3 RPCs

    func getProxyConfig() async throws -> NetworkProxyConfigDTO {
        let box = try await transport.invoke(method: "network.getProxyConfig", arguments: [:])
        return try box.decode(NetworkProxyConfigDTO.self)
    }

    @discardableResult
    func saveProxyConfig(
        proxyType: String? = nil,
        proxyAddress: String? = nil,
        proxyUsername: String? = nil,
        proxyPassword: String? = nil,
        clearProxyUsername: Bool? = nil,
        clearProxyPassword: Bool? = nil,
        enableDomainFronting: Bool? = nil,
        connectTimeout: Int? = nil,
        receiveTimeout: Int? = nil,
        enableSmartCache: Bool? = nil,
        smartCacheMaxSizeMB: Int? = nil
    ) async throws -> SimpleOKResponse {
        var args: [String: any Sendable] = [:]
        if let proxyType { args["proxyType"] = proxyType }
        if let proxyAddress { args["proxyAddress"] = proxyAddress }
        if let proxyUsername { args["proxyUsername"] = proxyUsername }
        if let proxyPassword { args["proxyPassword"] = proxyPassword }
        if clearProxyUsername == true { args["clearProxyUsername"] = true }
        if clearProxyPassword == true { args["clearProxyPassword"] = true }
        if let enableDomainFronting { args["enableDomainFronting"] = enableDomainFronting }
        if let connectTimeout { args["connectTimeout"] = connectTimeout }
        if let receiveTimeout { args["receiveTimeout"] = receiveTimeout }
        if let enableSmartCache { args["enableSmartCache"] = enableSmartCache }
        if let smartCacheMaxSizeMB { args["smartCacheMaxSizeMB"] = smartCacheMaxSizeMB }
        let box = try await transport.invoke(method: "network.saveProxyConfig", arguments: args)
        return try box.decode(SimpleOKResponse.self)
    }

    // MARK: - LAN Sharing v3 RPCs

    func remoteDownloadGallery(
        gid: Int,
        token: String,
        galleryUrl: String? = nil,
        title: String? = nil,
        category: String? = nil,
        pageCount: Int? = nil,
        uploader: String? = nil,
        publishTime: String? = nil,
        tags: [String]? = nil,
        downloadOriginalImage: Bool? = nil,
        targetDeviceId: String? = nil
    ) async throws -> LanRemoteDownloadResponse {
        var arguments: [String: any Sendable] = ["gid": gid, "token": token]
        arguments["galleryUrl"] = galleryUrl
        arguments["title"] = title
        arguments["category"] = category
        arguments["pageCount"] = pageCount
        arguments["uploader"] = uploader
        arguments["publishTime"] = publishTime
        arguments["tags"] = tags
        arguments["downloadOriginalImage"] = downloadOriginalImage
        arguments["targetDeviceId"] = targetDeviceId
        let box = try await transport.invoke(method: "lan.remoteDownloadGallery", arguments: arguments)
        return try box.decode(LanRemoteDownloadResponse.self)
    }

    func moveCacheToHost() async throws -> LanMoveCacheResponse {
        let box = try await transport.invoke(method: "lan.moveCacheToHost", arguments: [:])
        return try box.decode(LanMoveCacheResponse.self)
    }

    func migrateModelsToHost() async throws -> LanMigrateModelsResponse {
        let box = try await transport.invoke(method: "lan.migrateModelsToHost", arguments: [:])
        return try box.decode(LanMigrateModelsResponse.self)
    }

    func migrateDownloadsToHost() async throws -> LanMigrateDownloadsResponse {
        let box = try await transport.invoke(method: "lan.migrateDownloadsToHost", arguments: [:])
        return try box.decode(LanMigrateDownloadsResponse.self)
    }

    @discardableResult
    func getLanStatus() async throws -> LanStatusDTO {
        let box = try await transport.invoke(method: "lan.getStatus", arguments: [:])
        let status = try box.decode(LanStatusDTO.self)
        cachedLanStatus = status
        return status
    }

    func getLanHostDashboardStats() async throws -> LanHostDashboardStatsDTO {
        let box = try await transport.invoke(method: "lan.getHostDashboardStats", arguments: [:])
        return try box.decode(LanHostDashboardStatsDTO.self)
    }

    @discardableResult
    func setLanSilentMode(_ enabled: Bool) async throws -> LanSilentModeResponse {
        let previous = isLanSilentModeActive
        isLanSilentModeActive = enabled
        do {
            let box = try await transport.invoke(
                method: "lan.setSilentMode",
                arguments: ["enabled": enabled]
            )
            let response = try box.decode(LanSilentModeResponse.self)
            isLanSilentModeActive = response.enabled
            return response
        } catch {
            isLanSilentModeActive = previous
            throw error
        }
    }

    @discardableResult
    func setLanEnabled(_ enabled: Bool) async throws -> LanSetEnabledResponse {
        let box = try await transport.invoke(method: "lan.setEnabled", arguments: ["enabled": enabled])
        let resp = try box.decode(LanSetEnabledResponse.self)
        await refreshLanStatus()
        return resp
    }

    func fetchLanPeerGalleries(peerId: String) async throws -> LanPeerGalleriesResponse {
        let box = try await transport.invoke(method: "lan.fetchPeerGalleries", arguments: ["peerId": peerId])
        return try box.decode(LanPeerGalleriesResponse.self)
    }

    @discardableResult
    func updateLanConfig(
        hostRoleEnabled: Bool? = nil,
        zeroStorage: Bool? = nil,
        computeWorkerEnabled: Bool? = nil,
        shareDownloads: Bool? = nil,
        shareImageCache: Bool? = nil,
        shareTranslationResults: Bool? = nil,
        shareTranslationCompute: Bool? = nil,
        shareOcrCompute: Bool? = nil,
        shareLoginState: Bool? = nil,
        shareApplicationHistory: Bool? = nil,
        shareApplicationSettings: Bool? = nil,
        shareReadProgress: Bool? = nil,
        deviceName: String? = nil,
        shareSuperResolutionCompute: Bool? = nil,
        shareModelManagement: Bool? = nil,
        shareAccountPool: Bool? = nil
    ) async throws -> LanUpdateConfigResponse {
        var args: [String: any Sendable] = [:]
        if let hostRoleEnabled { args["hostRoleEnabled"] = hostRoleEnabled }
        if let zeroStorage { args["zeroStorage"] = zeroStorage }
        if let computeWorkerEnabled { args["computeWorkerEnabled"] = computeWorkerEnabled }
        if let shareDownloads { args["shareDownloads"] = shareDownloads }
        if let shareImageCache { args["shareImageCache"] = shareImageCache }
        if let shareTranslationResults { args["shareTranslationResults"] = shareTranslationResults }
        if let shareTranslationCompute { args["shareTranslationCompute"] = shareTranslationCompute }
        if let shareOcrCompute { args["shareOcrCompute"] = shareOcrCompute }
        if let shareLoginState { args["shareLoginState"] = shareLoginState }
        if let shareApplicationHistory { args["shareApplicationHistory"] = shareApplicationHistory }
        if let shareApplicationSettings { args["shareApplicationSettings"] = shareApplicationSettings }
        if let shareReadProgress { args["shareReadProgress"] = shareReadProgress }
        if let deviceName { args["deviceName"] = deviceName }
        if let shareSuperResolutionCompute { args["shareSuperResolutionCompute"] = shareSuperResolutionCompute }
        if let shareModelManagement { args["shareModelManagement"] = shareModelManagement }
        if let shareAccountPool { args["shareAccountPool"] = shareAccountPool }
        let box = try await transport.invoke(method: "lan.updateConfig", arguments: args)
        let resp = try box.decode(LanUpdateConfigResponse.self)
        if let updated = resp.status {
            cachedLanStatus = updated
        } else {
            await refreshLanStatus()
        }
        return resp
    }

    @discardableResult
    func trustLanPeer(
        peerId: String,
        deviceName: String? = nil,
        fingerprint: String? = nil,
        permissions: [String]? = nil,
        reviewSyncOptions: Bool = false
    ) async throws -> SimpleOKResponse {
        var args: [String: any Sendable] = ["peerId": peerId]
        if let deviceName { args["deviceName"] = deviceName }
        if let fingerprint { args["fingerprint"] = fingerprint }
        if let permissions { args["permissions"] = permissions }
        if reviewSyncOptions { args["reviewSyncOptions"] = true }
        let box = try await transport.invoke(method: "lan.trustPeer", arguments: args)
        return try box.decode(SimpleOKResponse.self)
    }

    @discardableResult
    func respondLanPairingRequest(
        requestId: String,
        approve: Bool,
        permissions: [String]? = nil,
        reviewSyncOptions: Bool = false,
        acceptInsecureLegacy: Bool = false
    ) async throws -> LanRespondPairingResponse {
        var args: [String: any Sendable] = [
            "requestId": requestId,
            "approve": approve,
        ]
        if let permissions { args["permissions"] = permissions }
        if reviewSyncOptions { args["reviewSyncOptions"] = true }
        if acceptInsecureLegacy { args["acceptInsecureLegacy"] = true }
        let box = try await transport.invoke(method: "lan.respondPairingRequest", arguments: args)
        return try box.decode(LanRespondPairingResponse.self)
    }

    func triggerLanHandoffSync() async throws -> LanHandoffSyncResponse {
        let box = try await transport.invoke(method: "lan.triggerHandoffSync", arguments: [:])
        return try box.decode(LanHandoffSyncResponse.self)
    }

    // MARK: - AI Model Management RPCs

    func listAIModels(deviceId: String? = nil) async throws -> [AIModelItemDTO] {
        var args: [String: any Sendable] = [:]
        if let deviceId, !deviceId.isEmpty { args["deviceId"] = deviceId }
        let box = try await transport.invoke(method: "ai.listModels", arguments: args)
        return try box.decode(AIModelListResponse.self).models
    }

    @discardableResult
    func downloadAIModel(id: String, area: String, deviceId: String? = nil) async throws -> AIModelDownloadResponse {
        var args: [String: any Sendable] = ["id": id, "area": area]
        if let deviceId, !deviceId.isEmpty { args["deviceId"] = deviceId }
        let box = try await transport.invoke(
            method: "ai.downloadModel",
            arguments: args
        )
        return try box.decode(AIModelDownloadResponse.self)
    }

    /// Stops a download running on this device. Finished parts are kept where the store can resume them.
    @discardableResult
    func cancelAIModelDownload(id: String) async throws -> AIModelCancelResponse {
        let box = try await transport.invoke(method: "ai.cancelModelDownload", arguments: ["id": id])
        return try box.decode(AIModelCancelResponse.self)
    }

    @discardableResult
    func deleteAIModel(id: String, area: String, deviceId: String? = nil) async throws -> AIModelDeleteResponse {
        var args: [String: any Sendable] = ["id": id, "area": area]
        if let deviceId, !deviceId.isEmpty { args["deviceId"] = deviceId }
        let box = try await transport.invoke(
            method: "ai.deleteModel",
            arguments: args
        )
        return try box.decode(AIModelDeleteResponse.self)
    }

    @discardableResult
    func selectAIModel(id: String, area: String, deviceId: String? = nil) async throws -> AIModelDeleteResponse {
        var args: [String: any Sendable] = ["id": id, "area": area]
        if let deviceId, !deviceId.isEmpty { args["deviceId"] = deviceId }
        let box = try await transport.invoke(
            method: "ai.selectModel",
            arguments: args
        )
        return try box.decode(AIModelDeleteResponse.self)
    }

    @discardableResult
    func speakPageText(
        pageIndex: Int,
        text: String,
        forceRegenerate: Bool = false,
        returnAudioPath: Bool = true
    ) async throws -> AISpeakTextResponse {
        let box = try await transport.invoke(
            method: "ai.speakText",
            arguments: [
                "pageIndex": pageIndex,
                "text": text,
                "forceRegenerate": forceRegenerate,
                "returnAudioPath": returnAudioPath
            ]
        )
        return try box.decode(AISpeakTextResponse.self)
    }

    @discardableResult
    func stopSpeech() async throws -> SimpleOKResponse {
        let box = try await transport.invoke(method: "ai.stopSpeech", arguments: [:])
        return try box.decode(SimpleOKResponse.self)
    }

    @discardableResult
    func reconnectLanPeer(deviceId: String) async throws -> LanReconnectResponse {
        let box = try await transport.invoke(method: "lan.reconnectPeer", arguments: ["deviceId": deviceId])
        return try box.decode(LanReconnectResponse.self)
    }

    func revokeLanPeer(deviceId: String) async throws -> SimpleOKResponse {
        let box = try await transport.invoke(method: "lan.revokePeer", arguments: ["deviceId": deviceId])
        return try box.decode(SimpleOKResponse.self)
    }

    // MARK: - Download Extra Paths & Archive Bot v3 RPCs

    func getExtraScanPaths() async throws -> [String] {
        let box = try await transport.invoke(method: "download.getExtraScanPaths", arguments: [:])
        return try box.decode(ExtraScanPathsResponse.self).paths
    }

    func addExtraScanPath(_ path: String) async throws -> [String] {
        let box = try await transport.invoke(method: "download.addExtraScanPath", arguments: ["path": path])
        return try box.decode(ExtraScanPathsResponse.self).paths
    }

    func removeExtraScanPath(_ path: String) async throws -> [String] {
        let box = try await transport.invoke(method: "download.removeExtraScanPath", arguments: ["path": path])
        return try box.decode(ExtraScanPathsResponse.self).paths
    }

    func getArchiveBotStatus() async throws -> ArchiveBotStatusDTO {
        let box = try await transport.invoke(method: "archiveBot.getStatus", arguments: [:])
        return try box.decode(ArchiveBotStatusDTO.self)
    }

    func saveArchiveBotConfig(
        botType: String? = nil,
        apiAddress: String? = nil,
        apiKey: String? = nil,
        clearApiAddress: Bool? = nil,
        clearApiKey: Bool? = nil,
        useProxyServer: Bool? = nil
    ) async throws -> ArchiveBotSaveResponse {
        var args: [String: any Sendable] = [:]
        if let botType { args["botType"] = botType }
        if let apiAddress { args["apiAddress"] = apiAddress }
        if let apiKey { args["apiKey"] = apiKey }
        if clearApiAddress == true { args["clearApiAddress"] = true }
        if clearApiKey == true { args["clearApiKey"] = true }
        if let useProxyServer { args["useProxyServer"] = useProxyServer }
        let box = try await transport.invoke(method: "archiveBot.saveConfig", arguments: args)
        return try box.decode(ArchiveBotSaveResponse.self)
    }

    func checkInArchiveBot() async throws -> ArchiveBotCheckInResponse {
        let box = try await transport.invoke(method: "archiveBot.checkIn", arguments: [:])
        return try box.decode(ArchiveBotCheckInResponse.self)
    }

    // MARK: - AI / Inference / Translation / Super-Res v3 RPCs

    func getAIStatus() async throws -> AIStatusDTO {
        let box = try await transport.invoke(method: "ai.getStatus", arguments: [:])
        return try box.decode(AIStatusDTO.self)
    }

    @discardableResult
    func updateAIConfig(area: String, values: [String: JSONValue]) async throws -> AIUpdateResponse {
        let sanitized = values.compactMapValues(\.sendableFoundationValue)
        let box = try await transport.invoke(
            method: "ai.updateConfig",
            arguments: ["area": area, "values": sanitized]
        )
        return try box.decode(AIUpdateResponse.self)
    }

    func cancelLanTask(taskId: String) async {
        _ = try? await transport.invoke(
            method: "lan.cancelTask",
            arguments: ["id": taskId]
        )
    }

    func cancelAllLanTasks() async {
        _ = try? await transport.invoke(
            method: "lan.cancelAllTasks",
            arguments: [:]
        )
    }

    func transcribeReferenceAudio(
        path: String? = nil,
        autoDownload: Bool = true
    ) async throws -> (text: String, language: String, elapsedMs: Int) {
        var args: [String: any Sendable] = ["autoDownload": autoDownload]
        if let path, !path.isEmpty {
            args["path"] = path
        }
        let box = try await transport.invoke(
            method: "ai.transcribeReferenceAudio",
            arguments: args
        )
        let dict = box.value as? [String: Any] ?? [:]
        let ok = (dict["ok"] as? Bool) ?? false
        if !ok {
            let msg = (dict["error"] as? String) ?? t("transcribeFailed")
            throw NSError(domain: "JHenTaiASR", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        return (
            text: (dict["text"] as? String) ?? "",
            language: (dict["language"] as? String) ?? "auto",
            elapsedMs: (dict["elapsedMs"] as? NSNumber)?.intValue ?? 0
        )
    }

    /// Translates a gallery title or comment text via Apple on-device translation
    /// when `autoTranslateGalleryText` and `appleOnDevice` are active.
    func translateGalleryText(_ text: String) async -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isGalleryTextAutoTranslateEnabled, !trimmed.isEmpty else {
            return text
        }
        if let cached = galleryTextTranslations[text] {
            return cached
        }
        if let existing = inFlightGalleryTextTask(text) {
            return await existing.value
        }

        let task = Task<String, Never> { @MainActor [weak self] in
            guard let self else { return text }
            await self.acquireGalleryTextTranslationSlot()
            defer {
                self.releaseGalleryTextTranslationSlot()
                self.setInFlightGalleryTextTask(text, task: nil)
            }
            guard !Task.isCancelled, self.isGalleryTextAutoTranslateEnabled else {
                return text
            }
            if let cached = self.galleryTextTranslations[text] {
                return cached
            }
            do {
                let box = try await self.transport.invoke(
                    method: "ai.translateGalleryText",
                    arguments: ["text": text]
                )
                let response = try box.decode(TranslateGalleryTextResponse.self)
                if !response.enabled {
                    self.updateAutoTranslateGalleryTextEnabled(false, clearCache: true)
                    return text
                }
                let cleaned = response.translated.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty, response.translated != text {
                    self.storeGalleryTextTranslation(text, translated: response.translated)
                    return response.translated
                }
            } catch {
                // Fall back silently to original text on transient translation errors.
            }
            return text
        }
        setInFlightGalleryTextTask(text, task: task)
        return await task.value
    }

    // MARK: - Cloud Sync, Logs, Detailed Settings & Deep Links v3 RPCs

    func getCloudStatus() async throws -> CloudStatusDTO {
        let box = try await transport.invoke(method: "cloud.getStatus", arguments: [:])
        return try box.decode(CloudStatusDTO.self)
    }

    func listCloudConfigs() async throws -> [CloudConfigItemDTO] {
        let box = try await transport.invoke(method: "cloud.listConfigs", arguments: [:])
        return try box.decode(CloudConfigListResponse.self).configs
    }

    func uploadCloudConfig(type: String) async throws -> CloudUploadResponse {
        let box = try await transport.invoke(method: "cloud.uploadConfig", arguments: ["type": type])
        return try box.decode(CloudUploadResponse.self)
    }

    @discardableResult
    func downloadCloudConfig(shareCode: String) async throws -> SimpleOKResponse {
        let box = try await transport.invoke(method: "cloud.downloadConfig", arguments: ["shareCode": shareCode])
        return try box.decode(SimpleOKResponse.self)
    }

    func listLogFiles() async throws -> [LogFileDTO] {
        let box = try await transport.invoke(method: "logs.listFiles", arguments: [:])
        return try box.decode(LogFileListResponse.self).files
    }

    func readLogFile(path: String, maxBytes: Int = 262_144) async throws -> LogFileContentResponse {
        let box = try await transport.invoke(
            method: "logs.readFile",
            arguments: ["path": path, "maxBytes": maxBytes]
        )
        return try box.decode(LogFileContentResponse.self)
    }

    func clearAllLogs() async throws -> ClearLogsResponse {
        let box = try await transport.invoke(method: "logs.clearAll", arguments: [:])
        return try box.decode(ClearLogsResponse.self)
    }

    func uploadLogsToLan(deviceId: String? = nil) async throws -> Int {
        var args: [String: any Sendable] = [:]
        if let deviceId, !deviceId.isEmpty {
            args["deviceId"] = deviceId
        }
        let box = try await transport.invoke(method: "logs.uploadToLan", arguments: args)
        struct UploadLogsResponse: Decodable {
            let ok: Bool?
            let uploadedCount: Int
        }
        return try box.decode(UploadLogsResponse.self).uploadedCount
    }

    func setContinuousTranslation(sessionId: String, enabled: Bool) async throws {
        _ = try await transport.invoke(
            method: "reader.setContinuousTranslation",
            arguments: ["sessionId": sessionId, "enabled": enabled]
        )
    }

    /// `check` picks an engine that works now, `download` starts fetching the
    /// missing models, `cancel` stops that.
    func prepareTranslation(action: String = "check") async throws -> TranslationSetupDTO {
        let box = try await transport.invoke(method: "reader.prepareTranslation", arguments: ["action": action])
        return try box.decode(TranslationSetupDTO.self)
    }

    func cancelTranslation() async throws {
        _ = try await transport.invoke(method: "reader.cancelTranslation", arguments: [:])
    }

    func getDetailedSettingsSection(_ section: String) async throws -> DetailedSettingsSectionResponse {
        let box = try await transport.invoke(
            method: "settings.getDetailedSection",
            arguments: ["section": section]
        )
        return try box.decode(DetailedSettingsSectionResponse.self)
    }

    @discardableResult
    func updateDetailedSettingsSection(
        _ section: String,
        values: [String: JSONValue]
    ) async throws -> UpdateDetailedSettingsResponse {
        let sanitized = values.compactMapValues(\.sendableFoundationValue)
        let box = try await transport.invoke(
            method: "settings.updateDetailedSection",
            arguments: ["section": section, "values": sanitized]
        )
        let response = try box.decode(UpdateDetailedSettingsResponse.self)
        if section == "style", let nextListMode = values["listMode"]?.stringValue, !nextListMode.isEmpty {
            applyLocalListMode(nextListMode)
        }
        if section == "style", let updates = values["pageListMode"]?.objectValue {
            applyLocalPageListModes(updates)
        }
        return response
    }

    func resolveImagePageUrl(_ url: String) async throws -> ResolvedImagePageURLDTO {
        let box = try await transport.invoke(
            method: "gallery.resolveImagePageUrl",
            arguments: ["url": url]
        )
        return try box.decode(ResolvedImagePageURLDTO.self)
    }

    // MARK: - Search History & Quick Search Mutations

    @discardableResult
    func clearSearchHistory() async throws -> SimpleOKResponse {
        let box = try await transport.invoke(method: "gallery.clearSearchHistory", arguments: [:])
        return try box.decode(SimpleOKResponse.self)
    }

    @discardableResult
    func deleteSearchHistoryItem(rawKeyword: String) async throws -> SimpleOKResponse {
        let box = try await transport.invoke(
            method: "gallery.deleteSearchHistoryItem",
            arguments: ["rawKeyword": rawKeyword]
        )
        return try box.decode(SimpleOKResponse.self)
    }

    @discardableResult
    func clearHistory() async throws -> SimpleOKResponse {
        let box = try await transport.invoke(method: "gallery.clearHistory", arguments: [:])
        return try box.decode(SimpleOKResponse.self)
    }

    @discardableResult
    func deleteHistoryItem(gid: Int, readDate: String? = nil) async throws -> SimpleOKResponse {
        var args: [String: any Sendable] = ["gid": gid]
        if let readDate, !readDate.isEmpty { args["readDate"] = readDate }
        let box = try await transport.invoke(
            method: "gallery.deleteHistoryItem",
            arguments: args
        )
        return try box.decode(SimpleOKResponse.self)
    }

    @discardableResult
    func saveQuickSearch(name: String, searchConfig: [String: JSONValue]) async throws -> SimpleOKResponse {
        let sanitized = searchConfig.compactMapValues(\.sendableFoundationValue)
        let box = try await transport.invoke(
            method: "gallery.saveQuickSearch",
            arguments: ["name": name, "searchConfig": sanitized]
        )
        return try box.decode(SimpleOKResponse.self)
    }

    // MARK: - App Update Check

    func checkAppUpdate(
        ignoreDismiss: Bool = true,
        channel: String? = nil,
        force: Bool = true
    ) async throws -> AppUpdateCheckResultDTO {
        var args: [String: any Sendable] = [
            "ignoreDismiss": ignoreDismiss,
            "force": force
        ]
        if let channel {
            args["channel"] = channel
        }
        let box = try await transport.invoke(
            method: "app.checkUpdate",
            arguments: args
        )
        return try box.decode(AppUpdateCheckResultDTO.self)
    }

    func releaseDownloadAction(
        action: String,
        tagName: String? = nil,
        asset: AppReleaseAssetDTO? = nil,
        filePath: String? = nil
    ) async throws -> AppReleaseDownloadStatusDTO {
        var args: [String: any Sendable] = ["action": action]
        if let tagName {
            args["tagName"] = tagName
        }
        if let asset {
            args["assetName"] = asset.name
            args["sizeBytes"] = asset.sizeBytes
            args["downloadUrl"] = asset.downloadUrl
        }
        if let filePath {
            args["filePath"] = filePath
        }
        let box = try await transport.invoke(
            method: "app.releaseDownloadAction",
            arguments: args
        )
        return try box.decode(AppReleaseDownloadStatusDTO.self)
    }
}
