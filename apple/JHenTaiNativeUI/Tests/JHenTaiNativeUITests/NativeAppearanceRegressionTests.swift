import Foundation
import Testing
@testable import JHenTaiNativeUI

@Suite("Native appearance preferences")
struct NativeAppearanceRegressionTests {
    @Test("Old bootstrap payloads remain decodable; per-page overrides win over global mode")
    func bootstrapCompatibilityAndOverrides() throws {
        let oldPayload = BridgeBox([
            "protocolVersion": 3, "ready": true, "nativeMode": true,
            "appleVisualStyle": true, "themeMode": "system", "locale": "en_US",
            "hasLoggedIn": false, "lockEnabled": false, "isOS26Plus": true,
            "site": "EH", "listMode": "waterfallFlowMedium",
        ])
        var state = try oldPayload.decode(NativeBootstrapState.self)
        #expect(state.pageListMode == nil)
        #expect(state.galleryListMode(for: .gallery) == .waterfallFlowMedium)
        state.pageListMode = [GallerySource.search.styleRoute: "listWithoutTags"]
        #expect(state.galleryListMode(for: .search) == .listWithoutTags)
        #expect(state.galleryListMode(for: .gallery) == .waterfallFlowMedium)
        state.pageListMode = [GallerySource.search.styleRoute: "unknown"]
        #expect(state.galleryListMode(for: .search) == .waterfallFlowMedium)
    }

    @MainActor
    @Test("Changing one page and returning to global preserves other overrides and sends a reset")
    func updateAndResetPageMode() async throws {
        let transport = MockBridgeTransport()
        transport.register(method: "settings.updateDetailedSection") { args in
            let values = args?["values"] as? [String: any Sendable]
            let modes = values?["pageListMode"] as? [String: any Sendable]
            #expect(modes?["/desktop_search"] as? String == "listWithoutTags"
                    || modes?["/desktop_search"] as? String == "global")
            return ["ok": true, "section": "style", "updatedKeys": ["pageListMode"]]
        }
        let client = JHenTaiBridgeClient(
            transport: transport,
            initialBootstrap: NativeBootstrapState(listMode: "waterfallFlowSmall", pageListMode: ["/favorite": "flat"])
        )
        try await client.updateDetailedSettingsSection("style", values: ["pageListMode": .object(["/desktop_search": .string("listWithoutTags")])])
        #expect(client.bootstrapState.pageListMode?["/desktop_search"] == "listWithoutTags")
        #expect(client.bootstrapState.pageListMode?["/favorite"] == "flat")
        try await client.updateDetailedSettingsSection("style", values: ["pageListMode": .object(["/desktop_search": .string("global")])])
        #expect(client.bootstrapState.pageListMode?["/desktop_search"] == nil)
        #expect(client.bootstrapState.pageListMode?["/favorite"] == "flat")
        #expect(client.bootstrapState.listMode == "waterfallFlowSmall")
    }

    @Test("All persisted reading directions, including desktop continuous, have localized labels")
    func allReadingDirectionsHaveLabels() {
        let persisted = Set([
            "top2bottomList", "left2rightSinglePage", "left2rightSinglePageFitWidth",
            "left2rightDoubleColumn", "left2rightList", "right2leftSinglePage",
            "right2leftSinglePageFitWidth", "right2leftDoubleColumn", "right2leftList",
        ])
        #expect(Set(NativeReadDirection.allCases.map(\.rawValue)) == persisted)
        for locale in ["zh_CN", "zh_TW", "en_US"] {
            let l10n = JHL10n(locale: locale)
            for key in persisted { #expect(l10n.t(key) != key) }
            for mode in NativeGalleryListMode.allCases { #expect(l10n.t(mode.titleKey) != mode.titleKey) }
        }
    }

    @Test("Waterfall density varies and narrow windows remain valid")
    func waterfallDensity() {
        let large = NativeGalleryListMode.waterfallFlowBig.columnCount(availableWidth: 1000)
        let medium = NativeGalleryListMode.waterfallFlowMedium.columnCount(availableWidth: 1000)
        let small = NativeGalleryListMode.waterfallFlowSmall.columnCount(availableWidth: 1000)
        #expect(large < medium && medium < small)
        #expect(NativeGalleryListMode.waterfallFlowBig.columnCount(availableWidth: 80) == 1)
        #expect(NativeGalleryListMode.listWithTags.listColumnCount(availableWidth: 400) == 1)
        #expect(NativeGalleryListMode.listWithTags.listColumnCount(availableWidth: 900) == 2)
        #expect(NativeGalleryListMode.listWithTags.listColumnCount(availableWidth: 1800) >= 4)
        #expect(NativeGalleryListMode.listWithTags.showsTags)
        #expect(JHAdaptiveChrome.sidebarIdeal(for: 1100) == 230)
        #expect(JHAdaptiveChrome.sidebarIdeal(for: 3200) == 420)
        #expect(JHAdaptiveChrome.settingsWidth(for: 900) == 680)
        #expect(JHAdaptiveChrome.settingsWidth(for: 3200) == 1200)
        #expect(JHAdaptiveChrome.scale(for: 3200) > JHAdaptiveChrome.scale(for: 1100))
        #expect(!NativeGalleryListMode.listWithoutTags.showsTags)
        #expect(NativeGalleryListMode.flat.isFlat)
    }

    @Test("Waterfall preserves every gallery and stable column assignment when appending")
    func waterfallAppendStability() {
        let galleries = (0..<12).map { i in
            GalleryDTO(gid: i, token: "token", galleryUrl: "", title: "Sample", category: "Misc", coverUrl: "", coverWidth: 200, coverHeight: i.isMultiple(of: 2) ? 300 : 180)
        }
        let before = NativeGalleryWaterfall.columns(Array(galleries.prefix(8)), count: 3, cardWidth: 180)
        let after = NativeGalleryWaterfall.columns(galleries, count: 3, cardWidth: 180)
        #expect(Set(after.flatMap { $0.map(\.gid) }) == Set(0..<12))
        #expect(after.flatMap { $0 }.count == 12)
        for i in before.indices {
            #expect(Array(after[i].prefix(before[i].count)).map(\.gid) == before[i].map(\.gid))
        }
    }
}
