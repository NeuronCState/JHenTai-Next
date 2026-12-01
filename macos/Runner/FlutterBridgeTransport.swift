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
    return try await withCheckedThrowingContinuation { continuation in
      let channel = self.methodChannel
      DispatchQueue.main.async {
        channel.invokeMethod(method, arguments: argsBox.value) { result in
          if let error = result as? FlutterError {
            var userInfo: [String: Any] = [
              NSLocalizedDescriptionKey: error.message ?? "Flutter bridge error (\(error.code))",
              "flutterErrorCode": error.code,
            ]
            if let details = error.details {
              userInfo["flutterErrorDetails"] = details
            }
            continuation.resume(
              throwing: NSError(domain: "JHenTaiBridge", code: -1, userInfo: userInfo)
            )
            return
          }
          if let obj = result as? NSObject, obj == FlutterMethodNotImplemented {
            continuation.resume(
              throwing: NSError(
                domain: "JHenTaiBridge",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Method not implemented: \(method)"]
              )
            )
            return
          }
          continuation.resume(returning: BridgeBox(result))
        }
      }
    }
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
