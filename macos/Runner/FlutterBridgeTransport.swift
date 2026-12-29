@preconcurrency import FlutterMacOS
import Foundation
import JHenTaiNativeUI

/// Bridges `JHenTaiNativeUI`'s `NativeBridgeTransport` protocol to the shared
/// `FlutterEngine`'s `jhentai/native_bridge` (MethodChannel) and
/// `jhentai/native_events` (BasicMessageChannel) on macOS.
final class FlutterBridgeTransport: NSObject, NativeBridgeTransport, @unchecked Sendable {
  private let methodChannel: FlutterMethodChannel
  private let eventChannel: FlutterBasicMessageChannel

  private let lock = NSLock()
  private var continuations: [UUID: AsyncStream<BridgeBox>.Continuation] = [:]
  private var pendingLocalEvents: [[String: Any]] = []
  /// Callers of `invoke` still waiting. A cancelled caller still gets its reply:
  /// failing it early would surface as an error toast on every page change.
  /// Removing an entry under `lock` is what
  /// grants the right to resume it, so each is resumed exactly once.
  private var pendingInvocations: [UUID: CheckedContinuation<BridgeBox, any Error>] = [:]
  private var pendingRpcMeta: [UUID: (method: String, token: UUID)] = [:]
  private var isShutDown = false
  private var hostEventHandler: (@MainActor @Sendable (String, [String: Any]) -> Void)?

  init(binaryMessenger: FlutterBinaryMessenger) {
    self.methodChannel = FlutterMethodChannel(
      name: NativeBridgeChannels.methodChannel,
      binaryMessenger: binaryMessenger
    )
    self.eventChannel = FlutterBasicMessageChannel(
      name: NativeBridgeChannels.eventChannel,
      binaryMessenger: binaryMessenger,
      codec: FlutterStandardMessageCodec.sharedInstance()
    )
    super.init()

    self.eventChannel.setMessageHandler { [weak self] message, reply in
      self?.handleIncomingEvent(message)
      reply(nil)
    }
  }

  func setHostEventHandler(_ handler: (@MainActor @Sendable (String, [String: Any]) -> Void)?) {
    lock.lock()
    hostEventHandler = handler
    lock.unlock()
  }

  func invoke(method: String, arguments: [String: any Sendable]?) async throws -> BridgeBox {
    let sanitizedArgs: Any? = arguments.map { Self.sanitizeForFlutter($0) }
    let argsBox = BridgeBox(sanitizedArgs)
    let id = UUID()
    let rpcToken = NativePerfMonitor.shared.beginBridgeRPC(method: method)
    return try await withCheckedThrowingContinuation { continuation in
      lock.lock()
      if isShutDown {
        lock.unlock()
        NativePerfMonitor.shared.endBridgeRPC(rpcToken, method: method, error: "ENGINE_SHUT_DOWN")
        continuation.resume(throwing: Self.shutDownError)
        return
      }
      pendingInvocations[id] = continuation
      pendingRpcMeta[id] = (method: method, token: rpcToken)
      lock.unlock()

      let channel = self.methodChannel
      DispatchQueue.main.async {
        self.lock.lock()
        let engineGone = self.isShutDown
        self.lock.unlock()
        guard !engineGone else { return }

        channel.invokeMethod(method, arguments: argsBox.value) { result in
          if let error = result as? FlutterError {
            self.finishInvocation(
              id,
              with: .failure(
                NativeBridgeError.remoteError(
                  code: error.code,
                  message: error.message ?? "Flutter bridge error (\(error.code))"
                )
              )
            )
            return
          }
          if let obj = result as? NSObject, obj == FlutterMethodNotImplemented {
            self.finishInvocation(
              id,
              with: .failure(
                NativeBridgeError.remoteError(
                  code: "NOT_IMPLEMENTED",
                  message: "Method not implemented: \(method)"
                )
              )
            )
            return
          }
          self.finishInvocation(id, with: .success(BridgeBox(result)))
        }
      }
    }
  }

  /// Fails every waiting `invoke` and rejects later ones. Call before the engine
  /// shuts down, since it will never reply afterwards.
  func shutDown() {
    lock.lock()
    isShutDown = true
    let waiting = Array(pendingInvocations.values)
    let waitingMeta = Array(pendingRpcMeta.values)
    pendingInvocations.removeAll()
    pendingRpcMeta.removeAll()
    lock.unlock()

    for meta in waitingMeta {
      NativePerfMonitor.shared.endBridgeRPC(meta.token, method: meta.method, error: "ENGINE_SHUT_DOWN")
    }
    for continuation in waiting {
      continuation.resume(throwing: Self.shutDownError)
    }
  }

  private static var shutDownError: NativeBridgeError {
    NativeBridgeError.remoteError(
      code: "ENGINE_SHUT_DOWN",
      message: "The Flutter engine has shut down"
    )
  }

  private func finishInvocation(_ id: UUID, with result: Result<BridgeBox, any Error>) {
    lock.lock()
    let continuation = pendingInvocations.removeValue(forKey: id)
    let meta = pendingRpcMeta.removeValue(forKey: id)
    lock.unlock()
    if let meta {
      let errorSummary: String?
      if case .failure(let error) = result {
        errorSummary = String(describing: error)
      } else {
        errorSummary = nil
      }
      NativePerfMonitor.shared.endBridgeRPC(meta.token, method: meta.method, error: errorSummary)
    }
    continuation?.resume(with: result)
  }

  var events: AsyncStream<BridgeBox> {
    let id = UUID()
    return AsyncStream<BridgeBox> { continuation in
      lock.lock()
      continuations[id] = continuation
      let buffered = pendingLocalEvents
      pendingLocalEvents.removeAll()
      lock.unlock()

      for event in buffered {
        continuation.yield(BridgeBox(event))
      }

      continuation.onTermination = { [weak self] _ in
        guard let self else { return }
        self.lock.lock()
        self.continuations.removeValue(forKey: id)
        self.lock.unlock()
      }
    }
  }

  /// Drops host events buffered for a future SwiftUI subscriber.
  func clearPendingLocalEvents() {
    lock.lock()
    pendingLocalEvents.removeAll()
    lock.unlock()
  }

  /// Emits a host-originated event (such as `app.openUrl`) into the native
  /// event stream, buffering it if no subscriber has attached yet.
  func emitLocalEvent(type: String, payload: [String: Any]) {
    let message: [String: Any] = ["type": type, "payload": payload]
    let box = BridgeBox(message)
    lock.lock()
    if continuations.isEmpty {
      if pendingLocalEvents.count >= 8 {
        pendingLocalEvents.removeFirst()
      }
      pendingLocalEvents.append(message)
      lock.unlock()
      return
    }
    let activeContinuations = Array(continuations.values)
    lock.unlock()

    for continuation in activeContinuations {
      continuation.yield(box)
    }
  }

  private static func sanitizeForFlutter(_ value: Any?) -> Any {
    guard let value else { return NSNull() }
    if let box = value as? BridgeBox {
      return sanitizeForFlutter(box.value)
    }
    if let dict = value as? [String: Any] {
      var result: [String: Any] = [:]
      result.reserveCapacity(dict.count)
      for (k, v) in dict {
        result[k] = sanitizeForFlutter(v)
      }
      return result
    }
    if let array = value as? [Any] {
      return array.map { sanitizeForFlutter($0) }
    }
    return value
  }

  private func handleIncomingEvent(_ message: Any?) {
    if let dict = message as? [String: Any],
       let type = dict["type"] as? String {
      NativePerfMonitor.shared.recordBridgeEvent(type: type)
    }
    let box = BridgeBox(message)
    lock.lock()
    let activeContinuations = Array(continuations.values)
    let handler = hostEventHandler
    lock.unlock()

    for continuation in activeContinuations {
      continuation.yield(box)
    }

    if let handler,
       let dict = message as? [String: Any],
       let type = dict["type"] as? String {
      let payload = dict["payload"] as? [String: Any] ?? [:]
      let payloadBox = BridgeBox(payload)
      Task { @MainActor in
        let unpacked = payloadBox.value as? [String: Any] ?? [:]
        handler(type, unpacked)
      }
    }
  }
}
