import Foundation
import Testing
@testable import JHenTaiNativeUI

@Suite("Settings bugfix helpers")
struct SettingsBugfixTests {
    @Test func superResolutionModelIndexesMatchDartModelType() {
        #expect(SuperResolutionModelType.ESRGAN.persistedIndex == 0)
        #expect(SuperResolutionModelType.ESRGAN_ANIME.persistedIndex == 1)
        #expect(SuperResolutionModelType.CUGAN.persistedIndex == 2)
        #expect(SuperResolutionModelType.fromPersistedIndex(0) == .ESRGAN)
        #expect(SuperResolutionModelType.fromPersistedIndex(1) == .ESRGAN_ANIME)
        #expect(SuperResolutionModelType.fromPersistedIndex(2) == .CUGAN)
        #expect(SuperResolutionModelType.fromPersistedIndex(99) == .CUGAN)
        #expect(SuperResolutionModelType.defaultEngine == "onnx")
        #expect(SuperResolutionModelType(rawValue: "ESRGAN_ANIME")?.persistedIndex == 1)
    }

    @Test func blockRuleCombinationsFollowDartEnums() {
        #expect(BlockRuleCatalog.targets == ["gallery", "comment"])
        #expect(BlockRuleCatalog.attributes(forTarget: "gallery") == ["title", "tag", "uploader", "gid"])
        #expect(BlockRuleCatalog.attributes(forTarget: "comment") == ["userName", "userId", "score", "content"])
        #expect(!BlockRuleCatalog.attributes(forTarget: "gallery").contains("category"))
        #expect(!BlockRuleCatalog.attributes(forTarget: "comment").contains("commentText"))

        #expect(BlockRuleCatalog.isAllowed(target: "gallery", attribute: "title", pattern: "like"))
        #expect(BlockRuleCatalog.isAllowed(target: "gallery", attribute: "title", pattern: "notContain"))
        #expect(!BlockRuleCatalog.isAllowed(target: "gallery", attribute: "title", pattern: "equal"))
        #expect(!BlockRuleCatalog.patterns(forAttribute: "title").contains("notLike"))
        #expect(BlockRuleCatalog.patterns(forAttribute: "title") == ["like", "notContain", "regex"])

        #expect(BlockRuleCatalog.isAllowed(target: "comment", attribute: "score", pattern: "gte"))
        #expect(!BlockRuleCatalog.isAllowed(target: "comment", attribute: "score", pattern: "like"))
        #expect(BlockRuleCatalog.isAllowed(target: "comment", attribute: "content", pattern: "like"))
        #expect(!BlockRuleCatalog.isAllowed(target: "comment", attribute: "content", pattern: "notContain"))
        #expect(BlockRuleCatalog.isAllowed(target: "comment", attribute: "userName", pattern: "equal"))

        let exactTitle = BlockRuleCatalog.normalized(target: "gallery", attribute: "title", pattern: "equal")
        #expect(exactTitle.target == "gallery")
        #expect(exactTitle.attribute == "title")
        #expect(exactTitle.pattern == "like")

        let comment = BlockRuleCatalog.normalized(target: "comment", attribute: "title", pattern: "like")
        #expect(comment.attribute == "userName")
        #expect(BlockRuleCatalog.isAllowed(target: comment.target, attribute: comment.attribute, pattern: comment.pattern))
    }

    @Test func smartCacheSizesMatchFlutterDropdown() {
        #expect(SmartCacheSizeOptions.megabytes == [0, 512, 1024, 2048, 5120, 10240])
        #expect(SmartCacheSizeOptions.label(megabytes: 0, unlimited: "Unlimited") == "Unlimited")
        #expect(SmartCacheSizeOptions.label(megabytes: 1024, unlimited: "Unlimited") == "1GB")
        #expect(SmartCacheSizeOptions.label(megabytes: 10240, unlimited: "Unlimited") == "10GB")
        #expect(SmartCacheSizeOptions.options(including: 0).contains(0))
        #expect(SmartCacheSizeOptions.options(including: 10240).contains(10240))
    }

    @Test func preloadRangeIncludesZeroAndDesktopDirectionDiffers() {
        #expect(ReadSettingDefaults.preloadPageCounts == [0, 1, 2, 3, 5, 8, 10])
        #expect(ReadSettingDefaults.preloadOptions(including: 0).contains(0))
        #expect(ReadSettingDefaults.doubleTapToScaleUpDefault == false)
        #expect(ReadSettingDefaults.readDirection(isMobile: true) == "top2bottomList")
        #expect(ReadSettingDefaults.readDirection(isMobile: false) == "left2rightList")
    }

    @Test func clearedCredentialsSendEmptyStringAndClearMarker() {
        // Secret fields are never prefilled: an empty field means "keep".
        let keptEmptyPassword = ClearedCredentialFields.proxy(username: "alice", password: "")
        #expect(keptEmptyPassword["proxyUsername"] as? String == "alice")
        #expect(keptEmptyPassword["proxyPassword"] == nil)
        #expect(keptEmptyPassword["clearProxyPassword"] == nil)

        let clearedProxy = ClearedCredentialFields.proxy(
            username: "",
            password: "",
            clearPassword: true
        )
        #expect(clearedProxy["proxyUsername"] as? String == "")
        #expect(clearedProxy["proxyPassword"] as? String == "")
        #expect(clearedProxy["clearProxyUsername"] as? Bool == true)
        #expect(clearedProxy["clearProxyPassword"] as? Bool == true)

        let keptProxy = ClearedCredentialFields.proxy(username: "alice", password: "secret")
        #expect(keptProxy["proxyUsername"] as? String == "alice")
        #expect(keptProxy["proxyPassword"] as? String == "secret")
        #expect(keptProxy["clearProxyUsername"] == nil)
        #expect(keptProxy["clearProxyPassword"] == nil)

        let keptEmptyBotKey = ClearedCredentialFields.archiveBot(
            apiAddress: "https://bot.example",
            apiKey: ""
        )
        #expect(keptEmptyBotKey["apiAddress"] as? String == "https://bot.example")
        #expect(keptEmptyBotKey["apiKey"] == nil)
        #expect(keptEmptyBotKey["clearApiKey"] == nil)

        let clearedBot = ClearedCredentialFields.archiveBot(
            apiAddress: "",
            apiKey: "",
            clearApiKey: true
        )
        #expect(clearedBot["apiAddress"] as? String == "")
        #expect(clearedBot["apiKey"] as? String == "")
        #expect(clearedBot["clearApiAddress"] as? Bool == true)
        #expect(clearedBot["clearApiKey"] as? Bool == true)

        let keptBot = ClearedCredentialFields.archiveBot(apiAddress: "https://bot.example", apiKey: "key")
        #expect(keptBot["apiAddress"] as? String == "https://bot.example")
        #expect(keptBot["clearApiAddress"] == nil)
        #expect(keptBot["clearApiKey"] == nil)
    }

    @Test @MainActor func settingsWriteRollbackIgnoresStaleFailures() {
        let first = SettingsWrite.nextGeneration(stored: 0)
        let second = SettingsWrite.nextGeneration(stored: first)
        #expect(first == 1)
        #expect(second == 2)
        #expect(SettingsWrite.shouldRollBack(latest: first, attempt: first))
        #expect(!SettingsWrite.shouldRollBack(latest: second, attempt: first))
    }

    @Test func lockedPresentationClearsTheUnderlyingFlag() {
        #expect(AppLockPresentation.gatedBool(isLocked: true, source: true) == false)
        #expect(AppLockPresentation.storedBool(isLocked: true, proposed: true) == false)
        #expect(AppLockPresentation.storedOptional(isLocked: true, proposed: "sheet") == nil)
        #expect(AppLockPresentation.storedBool(isLocked: false, proposed: true))
        #expect(AppLockPresentation.storedOptional(isLocked: false, proposed: "sheet") == "sheet")
    }

    @Test func koreanAndPortugueseAreRealLanguages() {
        #expect(JHLanguage.resolve(from: "ko_KR") == .ko)
        #expect(JHLanguage.resolve(from: "ko-KR") == .ko)
        #expect(JHLanguage.resolve(from: "pt_BR") == .pt)
        #expect(JHLanguage.resolve(from: "pt-PT") == .pt)
        #expect(JHLanguage.resolve(from: "zh_CN") == .zhHans)
        #expect(JHLanguage.resolve(from: "zh_TW") == .zhHant)
        #expect(JHLanguage.resolve(from: "en_US") == .en)

        let korean = JHL10n(locale: "ko_KR")
        let portuguese = JHL10n(locale: "pt_BR")
        let english = JHL10n(locale: "en_US")
        let chinese = JHL10n(locale: "zh_CN")

        #expect(korean.language == .ko)
        #expect(portuguese.language == .pt)
        #expect(korean.t("language") == "언어")
        #expect(portuguese.t("language") == "Idioma")
        #expect(chinese.t("language") == "语言")
        #expect(english.t("language") == "Language")
        #expect(korean.t("ehSettings") == "EH 설정")
        #expect(portuguese.t("ehSettings") == "Ajustes do EH")
        #expect(korean.t("ehSettings") != english.t("ehSettings"))
        #expect(portuguese.t("smartCacheMax") != english.t("smartCacheMax"))
        #expect(korean.t("unlimited") == "무제한")
        #expect(portuguese.t("unlimited") == "Ilimitado")
        #expect(korean.t("bookmarks") == "북마크")
        #expect(portuguese.t("bookmarks") == "Marcadores")
        #expect(korean.t("bookmarks") != english.t("bookmarks"))
        #expect(korean.t("changeAppPassword") == "앱 비밀번호 변경")
    }

    @Test func imageLimitsDTODecodesAndSettingsWireNewFeatures() throws {
        let json = """
        {"isDonator":true,"currentConsumption":42,"totalLimit":5000,"resetCost":20}
        """
        let limits = try JSONDecoder().decode(ImageLimitsDTO.self, from: Data(json.utf8))
        #expect(limits.isDonator)
        #expect(limits.currentConsumption == 42)
        #expect(limits.totalLimit == 5000)
        #expect(limits.resetCost == 20)

        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let preference = try String(
            contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/Features/Settings/PreferenceSettingsViews.swift"),
            encoding: .utf8
        )
        #expect(preference.contains("enableTagZHSearchOrderOptimization"))
        #expect(preference.contains("refreshTagZHSearchOrderOptimization"))

        let eh = try String(
            contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/Features/Settings/EHSettingsViews.swift"),
            encoding: .utf8
        )
        #expect(eh.contains("client.getImageLimits()"))
        #expect(eh.contains("client.resetImageLimits()"))
    }

    @Test func downloadsMergesGalleriesAndLocalIntoOneSegment() throws {
        if #available(iOS 26.0, macOS 26.0, *) {
            #expect(DownloadsView.Segment.allCases == [.galleries, .archives, .bookmarks])
        }

        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let downloads = try String(
            contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/Views/DownloadsView.swift"),
            encoding: .utf8
        )
        #expect(downloads.contains("localDeviceGalleries"))
        #expect(!downloads.contains("case local = \"Local\""))
    }

    @Test func inpaintModelsFilterIncludesDetectionAreaForCtd() throws {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let aiSettings = try String(
            contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/Features/Settings/AISettingsViews.swift"),
            encoding: .utf8
        )
        #expect(aiSettings.contains("model.area == \"inpaint\" || model.area == \"detection\""))
        #expect(aiSettings.contains("inpaintingModelId"))
        #expect(aiSettings.contains("biglama-int8"))
    }
}
