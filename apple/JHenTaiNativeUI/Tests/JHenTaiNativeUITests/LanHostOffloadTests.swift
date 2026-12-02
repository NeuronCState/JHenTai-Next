import Foundation
import Testing
@testable import JHenTaiNativeUI

@MainActor
struct LanHostOffloadTests {
    @Test func bridgeCallsAndResponseDTOs() async throws {
        let transport = MockBridgeTransport()
        transport.register(method: "lan.remoteDownloadGallery") { args in
            #expect(args?["gid"] as? Int == 123)
            #expect(args?["token"] as? String == "abcdefghij")
            #expect(args?["galleryUrl"] as? String == "https://e-hentai.org/g/123/abcdefghij/")
            #expect(args?["title"] as? String == "Gallery")
            #expect(args?["category"] as? String == "Manga")
            #expect(args?["pageCount"] as? Int == 14)
            #expect(args?["uploader"] as? String == "reader")
            #expect(args?["publishTime"] as? String == "2026-01-01")
            #expect(args?["tags"] as? [String] == ["language:english"])
            #expect(args?["downloadOriginalImage"] as? Bool == true)
            #expect(args?["targetDeviceId"] as? String == "mac")
            return ["ok": true, "deviceName": "Mac"]
        }
        transport.register(method: "lan.moveCacheToHost") { args in
            #expect(args?.isEmpty == true)
            return ["ok": true, "movedCount": 4]
        }
        transport.register(method: "lan.getStatus") { _ in
            ["enabled": true, "serverRunning": true, "deviceName": "iPad",
             "deviceId": "ipad", "hostRoleEnabled": false, "hasActiveHost": true,
             "activeHostName": "Mac", "activeHostDeviceId": "mac",
             "downloadHostDeviceId": "mac", "peers": [], "trustedDevices": []]
        }
        let client = JHenTaiBridgeClient(transport: transport)
        let download = try await client.remoteDownloadGallery(
            gid: 123, token: "abcdefghij",
            galleryUrl: "https://e-hentai.org/g/123/abcdefghij/",
            title: "Gallery", category: "Manga", pageCount: 14, uploader: "reader",
            publishTime: "2026-01-01", tags: ["language:english"],
            downloadOriginalImage: true, targetDeviceId: "mac"
        )
        #expect(download.ok && download.deviceName == "Mac" && download.error == nil)
        let moved = try await client.moveCacheToHost()
        #expect(moved.ok && moved.movedCount == 4 && moved.message == nil)
        let status = try await client.getLanStatus()
        #expect(status.hasActiveHost == true && status.activeHostName == "Mac")
        #expect(status.activeHostDeviceId == "mac" && status.downloadHostDeviceId == "mac")

        let denied = try BridgeBox(["ok": false, "error": "lanNoDownloadHost"])
            .decode(LanRemoteDownloadResponse.self)
        #expect(!denied.ok && denied.deviceName == nil && denied.error == "lanNoDownloadHost")
        let failed = try BridgeBox(["ok": false, "message": "lanNoCacheHost"])
            .decode(LanMoveCacheResponse.self)
        #expect(!failed.ok && failed.movedCount == nil && failed.message == "lanNoCacheHost")
    }

    @Test func localizedActionsAndToasts() {
        let hans = JHL10n(locale: "zh-Hans")
        let hant = JHL10n(locale: "zh-Hant")
        let english = JHL10n(locale: "en")
        #expect(hans.t("lanDownloadToHost") == "下载到局域网主机")
        #expect(hant.t("lanDownloadOriginalToHost") == "下載原圖到區域網路主機")
        #expect(english.t("lanMoveCacheToHost") == "Move Local Cache to Host")
        #expect(hans.lanDownloadSent(to: "Mac") == "已发送至局域网主机 Mac 下载")
        #expect(hant.lanCacheMoved(3) == "已將 3 個快取檔案移轉到主機")
        #expect(english.lanDownloadSent(to: "Mac") == "Download sent to LAN host Mac")
        for key in ["lanDownloadToHost", "lanDownloadOriginalToHost", "lanMoveCacheToHost",
                    "lanInvalidGallery", "lanNoDownloadHost", "lanDownloadRejected",
                    "lanNoCacheHost", "lanCacheMoveFailed"] {
            let translations = [hans, hant, english].map { $0.t(key) }
            #expect(!translations.contains(key))
            #expect(Set(translations).count == 3)
        }
    }
}
