import Testing
@testable import JHenTaiNativeUI

@Suite("iOS native LAN sync selection")
struct LanSyncOptionsTests {
    @Test("New devices include syncAccountPool by default and omit loginState/appSettings; saved grants are restored")
    func savedSelection() {
        let defaults = LanSyncPermission.selection(from: nil)
        #expect(defaults.contains(.syncAccountPool))
        #expect(!defaults.contains(.loginState))
        #expect(!defaults.contains(.applicationSettings))
        #expect(LanSyncPermission.selection(from: []) == [])
        #expect(LanSyncPermission.selection(from: ["ocrCompute", "applicationSettings"]) == [.ocrCompute, .applicationSettings])
        #expect(LanSyncPermission.selection(from: ["readProgress", "compute"]) == [.applicationHistory, .translationCompute, .ocrCompute])
    }

    @Test("Lite Edition disables all AI feature permissions while preserving non-AI sync grants")
    func liteDisablesAiPermissions() {
        let liteDefaults = LanSyncPermission.selection(from: nil, aiDisabled: true)
        #expect(liteDefaults.contains(.syncAccountPool))
        #expect(liteDefaults.contains(.downloads))
        #expect(liteDefaults.contains(.imageCache))
        #expect(liteDefaults.contains(.applicationHistory))
        #expect(!liteDefaults.contains(.translationResults))
        #expect(!liteDefaults.contains(.translationCompute))
        #expect(!liteDefaults.contains(.ocrCompute))
        #expect(!liteDefaults.contains(.superResolutionCompute))
        #expect(!liteDefaults.contains(.modelManagement))

        let savedWithAi = LanSyncPermission.selection(
            from: ["downloads", "syncAccountPool", "ocrCompute", "superResolutionCompute", "modelManagement"],
            aiDisabled: true
        )
        #expect(savedWithAi == [.downloads, .syncAccountPool])
    }

    @MainActor
    @Test("Both connection and approval send only selected sync capabilities")
    func selectedPermissionsAreSent() async throws {
        let transport = MockBridgeTransport()
        transport.register(method: "lan.trustPeer") { args in
            #expect(args?["permissions"] as? [String] == ["ocrCompute", "applicationHistory"])
            #expect(args?["reviewSyncOptions"] as? Bool == true)
            return ["ok": true]
        }
        transport.register(method: "lan.respondPairingRequest") { args in
            #expect(args?["permissions"] as? [String] == ["ocrCompute", "applicationHistory"])
            #expect(args?["reviewSyncOptions"] as? Bool == true)
            return ["ok": true, "approved": true]
        }
        let client = JHenTaiBridgeClient(transport: transport)
        let selected = LanSyncPermission.keys(for: [.ocrCompute, .applicationHistory])
        #expect(try await client.trustLanPeer(peerId: "test-device", permissions: selected, reviewSyncOptions: true).ok)
        #expect(try await client.respondLanPairingRequest(requestId: "test-request", approve: true, permissions: selected, reviewSyncOptions: true).approved)
    }
}
