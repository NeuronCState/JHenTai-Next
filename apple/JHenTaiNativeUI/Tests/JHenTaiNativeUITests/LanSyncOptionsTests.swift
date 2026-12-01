import Testing
@testable import JHenTaiNativeUI

@Suite("iOS native LAN sync selection")
struct LanSyncOptionsTests {
    @Test("New devices omit account and app settings grants; saved grants are restored exactly")
    func savedSelection() {
        let defaults = LanSyncPermission.selection(from: nil)
        #expect(!defaults.contains(.loginState))
        #expect(!defaults.contains(.applicationSettings))
        #expect(LanSyncPermission.selection(from: []) == [])
        #expect(LanSyncPermission.selection(from: ["ocrCompute", "applicationSettings"]) == [.ocrCompute, .applicationSettings])
        #expect(LanSyncPermission.selection(from: ["readProgress", "compute"]) == [.applicationHistory, .translationCompute, .ocrCompute])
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
