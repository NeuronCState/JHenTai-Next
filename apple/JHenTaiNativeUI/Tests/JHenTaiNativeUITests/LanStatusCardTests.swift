import Foundation
import Testing
@testable import JHenTaiNativeUI

@Suite("LAN status card")
struct LanStatusCardTests {
    private func decode(_ json: String) throws -> LanTrustedDeviceDTO {
        try JSONDecoder().decode(LanTrustedDeviceDTO.self, from: Data(json.utf8))
    }

    private func device(
        _ id: String = "a",
        state: String,
        issue: String? = nil,
        lastConnectedAt: String? = nil
    ) -> LanTrustedDeviceDTO {
        LanTrustedDeviceDTO(
            deviceId: id, name: id, trustedAt: nil, permissions: nil,
            connected: state == "connected", sentBytes: nil, receivedBytes: nil,
            transferredBytes: nil, state: state, issue: issue, lastConnectedAt: lastConnectedAt
        )
    }

    @Test("Older payloads decode without the connection fields")
    func decodesOldPayload() throws {
        let old = try decode(#"{"deviceId":"a","name":"Mac","connected":true}"#)
        #expect(old.state == nil)
        #expect(old.issue == nil)
        #expect(old.lastConnectedAt == nil)
        #expect(LanStatusCard.make(enabled: true, devices: [old]).action == .browse)
    }

    @Test("New connection fields decode, including a null issue")
    func decodesNewPayload() throws {
        let new = try decode(#"{"deviceId":"a","name":"Mac","connected":false,"state":"failed","issue":"upgradeRequired","lastConnectedAt":"2026-01-02T03:04:05.000Z"}"#)
        #expect(new.state == "failed")
        #expect(new.issue == "upgradeRequired")
        #expect(new.lastConnectedAt == "2026-01-02T03:04:05.000Z")
        let healthy = try decode(#"{"deviceId":"a","name":"Mac","state":"connected","issue":null,"lastConnectedAt":null}"#)
        #expect(healthy.issue == nil)
    }

    @Test("LAN off and no paired device")
    func emptyStates() {
        let off = LanStatusCard.make(enabled: false, devices: [device(state: "connected")])
        #expect(off.state == .lanOff)
        #expect(off.action == .enableLan)
        #expect(off.title == nil)
        let none = LanStatusCard.make(enabled: true, devices: [])
        #expect(none.state == .noDevice)
        #expect(none.titleKey == "lanUiChooseTitle")
        #expect(none.action == nil)
    }

    @Test("State and issue choose the message and action")
    func actions() {
        func card(_ state: String, _ issue: String? = nil) -> LanStatusCard {
            LanStatusCard.make(enabled: true, devices: [device(state: state, issue: issue)])
        }
        #expect(card("connected").action == .browse)
        #expect(card("connecting").state == .connecting)
        #expect(card("offline").action == .reconnect)
        #expect(card("offline").messageKey == "lanUiIssueHostUnreachable")
        #expect(card("failed", "connectionLost").messageKey == "lanUiIssueConnectionLost")
        #expect(card("failed", "unknown").action == .reconnect)
        #expect(card("failed", "pairingRejected").action == .rePair)
        #expect(card("identityMismatch").action == .rePair)
        #expect(card("identityMismatch").messageKey == "lanUiIssueIdentityChanged")
    }

    @Test("The connected, then most recently connected, host is shown")
    func hostSelection() {
        let older = device("old", state: "offline", lastConnectedAt: "2026-01-01T00:00:00.000Z")
        let newer = device("new", state: "offline", lastConnectedAt: "2026-02-01T00:00:00.000Z")
        #expect(LanStatusCard.make(enabled: true, devices: [older, newer]).title == "new")
        let live = device("live", state: "connected")
        #expect(LanStatusCard.make(enabled: true, devices: [newer, live]).title == "live")
    }
}
