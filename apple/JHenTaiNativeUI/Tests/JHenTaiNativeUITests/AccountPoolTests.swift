import Foundation
import Testing
@testable import JHenTaiNativeUI

@Suite("Multi-Account Pool & Image Routes DTOs")
struct AccountPoolTests {
    @Test func decodesAccountPoolSnapshotWithPrimaryAndPoolSlots() throws {
        let json = """
        {
          "maxAccounts": 8,
          "totalCount": 2,
          "enabledCount": 2,
          "activeCount": 1,
          "totalAvailableCredits": 12850,
          "totalAvailableGp": 52100,
          "preferredArchiveAccount": "#3 Bob",
          "accounts": [
            {
              "slotNumber": 1,
              "id": "primary",
              "isPrimary": true,
              "userName": "Alice",
              "ipbMemberId": 123456,
              "hasIgneous": true,
              "enabled": true,
              "status": "active",
              "credits": 12000,
              "gp": 50000,
              "imageLimitUsed": 120,
              "imageLimitMax": 5000,
              "lastClaimUtcDay": "2026-12-27",
              "lastClaimInfo": "Claimed 500 Credits",
              "boundRouteId": "lane-0",
              "boundNodeName": "Tokyo-01",
              "boundExitIp": "203.0.113.10",
              "cooldownUntilMs": null,
              "autoExchangeCreditsToGp": true
            },
            {
              "slotNumber": 3,
              "id": "pool_abc",
              "isPrimary": false,
              "userName": "Bob",
              "ipbMemberId": 654321,
              "hasIgneous": false,
              "enabled": true,
              "status": "cooldown",
              "credits": 850,
              "gp": 2100,
              "imageLimitUsed": 4900,
              "imageLimitMax": 5000,
              "lastClaimUtcDay": "2026-12-26",
              "boundRouteId": "lane-1",
              "boundNodeName": "Osaka-02",
              "boundExitIp": "203.0.113.20",
              "cooldownUntilMs": 1798358400000
            }
          ]
        }
        """

        let snapshot = try JSONDecoder().decode(AccountPoolSnapshotDTO.self, from: Data(json.utf8))
        #expect(snapshot.maxAccounts == 8)
        #expect(snapshot.totalCount == 2)
        #expect(snapshot.enabledCount == 2)
        #expect(snapshot.activeCount == 1)
        #expect(snapshot.totalAvailableCredits == 12850)
        #expect(snapshot.totalAvailableGp == 52100)
        #expect(snapshot.preferredArchiveAccount == "#3 Bob")
        #expect(snapshot.accounts.count == 2)

        let primary = snapshot.accounts[0]
        #expect(primary.slotNumber == 1)
        #expect(primary.autoExchangeCreditsToGp == true)
        #expect(primary.id == "primary")
        #expect(primary.isPrimary == true)
        #expect(primary.userName == "Alice")
        #expect(primary.ipbMemberId == 123456)
        #expect(primary.hasIgneous == true)
        #expect(primary.credits == 12000)
        #expect(primary.gp == 50000)
        #expect(primary.imageLimitUsed == 120)
        #expect(primary.imageLimitMax == 5000)
        #expect(primary.lastClaimUtcDay == "2026-12-27")
        #expect(primary.boundRouteId == "lane-0")
        #expect(primary.boundNodeName == "Tokyo-01")
        #expect(primary.boundExitIp == "203.0.113.10")

        let secondary = snapshot.accounts[1]
        #expect(secondary.slotNumber == 3)
        #expect(secondary.autoExchangeCreditsToGp == false)
        #expect(secondary.isPrimary == false)
        #expect(secondary.hasIgneous == false)
        #expect(secondary.status == "cooldown")
        #expect(secondary.cooldownUntilMs == 1_798_358_400_000)
    }

    @Test func decodesAccountPoolActionResponseWithLoginMetadataAndDefaults() throws {
        let json = """
        {
          "ok": true,
          "addedId": "pool_xyz",
          "slotNumber": 2,
          "loginUrl": "https://forums.e-hentai.org/index.php?act=Login&CODE=00",
          "targetHosts": ["e-hentai.org", "exhentai.org", "forums.e-hentai.org"],
          "proxyHost": "127.0.0.1",
          "proxyPort": 45678,
          "proxyUsername": "u1",
          "proxyPassword": "p1",
          "configuredProxyType": "socks5",
          "configuredProxyHost": "127.0.0.1",
          "configuredProxyPort": 7890,
          "configuredProxyUsername": "cfg_u",
          "configuredProxyPassword": "cfg_p",
          "exchanged": true,
          "boughtKgp": 5,
          "askPricePerKgp": 40,
          "creditsAfter": 100,
          "gpAfter": 55000,
          "message": "Exchanged 200 Credits for 5 kGP",
          "accounts": [
            {
              "slotNumber": 2,
              "id": "pool_xyz"
            }
          ]
        }
        """

        let snapshot = try JSONDecoder().decode(AccountPoolSnapshotDTO.self, from: Data(json.utf8))
        #expect(snapshot.ok == true)
        #expect(snapshot.maxAccounts == 8)
        #expect(snapshot.totalCount == 1)
        #expect(snapshot.addedId == "pool_xyz")
        #expect(snapshot.slotNumber == 2)
        #expect(snapshot.loginUrl == "https://forums.e-hentai.org/index.php?act=Login&CODE=00")
        #expect(snapshot.targetHosts == ["e-hentai.org", "exhentai.org", "forums.e-hentai.org"])
        #expect(snapshot.proxyHost == "127.0.0.1")
        #expect(snapshot.proxyPort == 45678)
        #expect(snapshot.proxyUsername == "u1")
        #expect(snapshot.proxyPassword == "p1")
        #expect(snapshot.configuredProxyType == "socks5")
        #expect(snapshot.configuredProxyHost == "127.0.0.1")
        #expect(snapshot.configuredProxyPort == 7890)
        #expect(snapshot.configuredProxyUsername == "cfg_u")
        #expect(snapshot.configuredProxyPassword == "cfg_p")
        #expect(snapshot.exchanged == true)
        #expect(snapshot.boughtKgp == 5)
        #expect(snapshot.askPricePerKgp == 40)
        #expect(snapshot.creditsAfter == 100)
        #expect(snapshot.gpAfter == 55000)
        #expect(snapshot.message == "Exchanged 200 Credits for 5 kGP")
        #expect(snapshot.accounts[0].isPrimary == false)
        #expect(snapshot.accounts[0].enabled == true)
        #expect(snapshot.accounts[0].status == "active")
    }

    @Test func decodesImageRoutesRowWithAssignedAccountAndMaxConcurrency() throws {
        let json = """
        {
          "concurrency": 6,
          "maxConcurrency": 8,
          "isMeasuring": false,
          "local": [
            {
              "id": "direct",
              "kind": "direct",
              "status": "usable",
              "latencyMs": 42,
              "bytesPerSecond": 5242880,
              "active": true,
              "sameExit": false,
              "pending": false,
              "assignedAccount": "#1 主账号",
              "assignedSlotNumber": 1
            }
          ],
          "subscription": {
            "phase": "idle",
            "host": "sub.example.com",
            "coreProgress": 0,
            "nodeCount": 2,
            "checkedCount": 2,
            "isRetesting": false,
            "rows": [
              {
                "id": "node-1",
                "name": "Tokyo-01",
                "kind": "node",
                "status": "usable",
                "latencyMs": 35,
                "bytesPerSecond": 8388608,
                "active": true,
                "sameExit": false,
                "pending": false,
                "assignedAccount": "#2 Bob",
                "assignedSlotNumber": 2
              },
              {
                "id": "node-2",
                "name": "Singapore-01",
                "kind": "node",
                "status": "usable",
                "latencyMs": 60,
                "active": false,
                "sameExit": false,
                "pending": false
              }
            ]
          }
        }
        """

        let routes = try JSONDecoder().decode(ImageRoutesDTO.self, from: Data(json.utf8))
        #expect(routes.concurrency == 6)
        #expect(routes.maxConcurrency == 8)
        #expect(routes.local.count == 1)
        #expect(routes.local[0].assignedAccount == "#1 主账号")
        #expect(routes.local[0].assignedSlotNumber == 1)

        let subRows = try #require(routes.subscription?.rows)
        #expect(subRows.count == 2)
        #expect(subRows[0].assignedAccount == "#2 Bob")
        #expect(subRows[0].assignedSlotNumber == 2)
        #expect(subRows[1].assignedAccount == nil)
        #expect(subRows[1].assignedSlotNumber == nil)
    }

    @Test func localizesAccountPoolAndLanKeysAcrossAllSixLocales() {
        #expect(JHLanguage.resolve(from: "ru_RU") == .ru)
        #expect(JHLanguage.resolve(from: "ru-RU") == .ru)

        let keys = [
            "accountPool",
            "accountPoolAddByWebView",
            "accountPoolAddByCookie",
            "accountPoolCredits",
            "accountPoolClaimDaily",
            "accountPoolLimitReached",
            "accountPoolAutoExchange",
            "accountPoolExchangeNow",
            "accountPoolExchanged",
            "accountPoolTotalSpendable",
            "accountPoolPreferredArchiveAccount",
            "accountPoolRetryWithBuiltinProxy",
            "lanPermSyncAccountPool",
            "lanShareAccountPool",
            "lanAiDisabledLiteHint",
        ]
        for locale in ["zh_CN", "zh_TW", "en_US", "ko_KR", "pt_BR", "ru_RU"] {
            let l10n = JHL10n(locale: locale)
            for key in keys {
                #expect(l10n.t(key) != key, "Missing localization for \(key) in \(locale)")
            }
        }
    }
}
