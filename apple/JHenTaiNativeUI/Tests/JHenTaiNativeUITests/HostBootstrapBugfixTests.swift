import Foundation
import Testing
@testable import JHenTaiNativeUI

/// Transport whose `app.getBootstrapState` response can be held open so tests
/// can deliver an `engine.ready` event while the initial snapshot is in flight.
private final class DelayedBootstrapTransport: NativeBridgeTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var bootstrapContinuation: CheckedContinuation<BridgeBox, Error>?
    private let eventContinuation: AsyncStream<BridgeBox>.Continuation
    let events: AsyncStream<BridgeBox>

    init() {
        var continuation: AsyncStream<BridgeBox>.Continuation!
        self.events = AsyncStream<BridgeBox> { continuation = $0 }
        self.eventContinuation = continuation
    }

    var hasPendingBootstrapRequest: Bool {
        lock.lock()
        defer { lock.unlock() }
        return bootstrapContinuation != nil
    }

    func emitEngineReady(_ state: NativeBootstrapState) {
        eventContinuation.yield(BridgeBox(["type": "engine.ready", "payload": Self.payload(for: state)]))
    }

    func releaseBootstrap(_ state: NativeBootstrapState) {
        lock.lock()
        let continuation = bootstrapContinuation
        bootstrapContinuation = nil
        lock.unlock()
        continuation?.resume(returning: BridgeBox(Self.payload(for: state)))
    }

    private static func payload(for state: NativeBootstrapState) -> [String: Any] {
        let data = try! JSONEncoder().encode(state)
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    func invoke(method: String, arguments: [String: any Sendable]?) async throws -> BridgeBox {
        guard method == "app.getBootstrapState" else {
            throw NativeBridgeError.remoteError(code: "UNIMPLEMENTED", message: "No mock for \(method)")
        }
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            bootstrapContinuation = continuation
            lock.unlock()
        }
    }
}

@Suite("Host bootstrap snapshot freshness")
struct HostBootstrapBugfixTests {
    @MainActor
    private func waitForBootstrapRequest(_ transport: DelayedBootstrapTransport) async throws {
        for _ in 0..<200 {
            if transport.hasPendingBootstrapRequest { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        Issue.record("getBootstrapState was never requested")
    }

    @MainActor
    @Test("Stale initial getBootstrapState response cannot roll back a newer engine.ready")
    func staleBootstrapResponseIgnored() async throws {
        let transport = DelayedBootstrapTransport()
        let client = JHenTaiBridgeClient(transport: transport)
        client.start()
        try await waitForBootstrapRequest(transport)

        let newer = NativeBootstrapState(
            ready: true,
            nativeMode: true,
            appleVisualStyle: true,
            themeMode: "dark",
            locale: "zh_CN",
            hasLoggedIn: true,
            lockEnabled: true,
            isOS26Plus: true,
            site: "EX",
            listMode: "flat"
        )
        transport.emitEngineReady(newer)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(client.bootstrapState.themeMode == "dark")
        #expect(client.bootstrapState.locale == "zh_CN")
        #expect(client.isEngineReady)

        let stale = NativeBootstrapState(
            ready: true,
            nativeMode: false,
            appleVisualStyle: false,
            themeMode: "light",
            locale: "en_US",
            hasLoggedIn: false,
            lockEnabled: false,
            isOS26Plus: true,
            site: "EH",
            listMode: "waterfallFlowBig"
        )
        transport.releaseBootstrap(stale)
        try await Task.sleep(nanoseconds: 80_000_000)

        #expect(client.bootstrapState.themeMode == "dark")
        #expect(client.bootstrapState.locale == "zh_CN")
        #expect(client.bootstrapState.lockEnabled)
        #expect(client.bootstrapState.site == "EX")
        #expect(client.bootstrapState.hasLoggedIn)
        #expect(client.isEngineReady)
        #expect(client.isLocked)
    }

    @MainActor
    @Test("Initial getBootstrapState response still applies when no event arrived first")
    func freshBootstrapResponseApplies() async throws {
        let transport = DelayedBootstrapTransport()
        let client = JHenTaiBridgeClient(transport: transport)
        client.start()
        try await waitForBootstrapRequest(transport)

        let fresh = NativeBootstrapState(
            ready: true,
            nativeMode: false,
            appleVisualStyle: true,
            themeMode: "light",
            locale: "en_US",
            hasLoggedIn: false,
            lockEnabled: false,
            isOS26Plus: true,
            site: "EH",
            listMode: "listWithTags"
        )
        transport.releaseBootstrap(fresh)
        try await Task.sleep(nanoseconds: 80_000_000)

        #expect(client.bootstrapState.themeMode == "light")
        #expect(client.bootstrapState.listMode == "listWithTags")
        #expect(client.isEngineReady)
        #expect(!client.isLocked)
    }
}
