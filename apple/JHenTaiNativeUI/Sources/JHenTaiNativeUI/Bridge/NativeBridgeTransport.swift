import Foundation

/// Canonical channel names and launch flags shared between Dart (`lib/src/bridge/`),
/// the Apple hosts (`ios/Runner/`, `macos/Runner/`), and `JHenTaiNativeUI`.
public enum NativeBridgeChannels {
    public static let methodChannel = "jhentai/native_bridge"
    public static let eventChannel = "jhentai/native_events"
    public static let nativeUILaunchArg = "--native-ui"
    public static let protocolVersion = 3
}

/// Type-erased container for property-list / JSON-compatible values crossing
/// `FlutterMethodChannel` and `FlutterBasicMessageChannel` boundaries under Swift 6 concurrency.
public struct BridgeBox: @unchecked Sendable {
    public let value: Any?

    public init(_ value: Any?) {
        self.value = value
    }

    /// Converts the boxed Objective-C/JSON-compatible object into UTF-8 JSON `Data`.
    public func jsonData() throws -> Data {
        guard let value, !(value is NSNull) else {
            return Data("{}".utf8)
        }
        guard JSONSerialization.isValidJSONObject(value) else {
            throw NativeBridgeError.invalidPayload("Payload is not a valid JSON object: \(type(of: value))")
        }
        return try JSONSerialization.data(withJSONObject: value, options: [])
    }

    /// Decodes the boxed payload into a `Decodable` type.
    public func decode<T: Decodable>(_ type: T.Type, decoder: JSONDecoder = JSONDecoder()) throws -> T {
        let data = try jsonData()
        return try decoder.decode(type, from: data)
    }

    /// Returns the underlying value as a `[String: Any]` dictionary if possible.
    public var dictionary: [String: Any]? {
        value as? [String: Any]
    }
}

/// Strongly-typed Sendable JSON value used for dynamic maps such as `searchConfig`
/// and `settings.getSnapshot()` sections.
public enum JSONValue: Sendable, Equatable, Hashable, Codable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            self = .null
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .bool(let b): try container.encode(b)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        case .null: try container.encodeNil()
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int(d)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    /// Converts to a property-list / `StandardMessageCodec`-friendly `Sendable` value,
    /// returning `nil` for `.null` and stripping `.null` entries from nested containers
    /// so `FlutterStandardMessageCodec` never encounters unsupported Swift wrapper types.
    public var sendableFoundationValue: (any Sendable)? {
        switch self {
        case .string(let s): return s
        case .int(let i): return i
        case .double(let d): return d
        case .bool(let b): return b
        case .array(let a): return a.compactMap(\.sendableFoundationValue)
        case .object(let o): return o.compactMapValues(\.sendableFoundationValue)
        case .null: return nil
        }
    }
}

public enum NativeBridgeError: Error, LocalizedError, Sendable {
    case invalidPayload(String)
    case remoteError(code: String, message: String)
    case notConnected
    case missingFilePath

    /// Codes whose host message is not meant for users.
    private static let messageKeys: [String: String] = [
        "LITE_EDITION": "bridgeErrorLiteEdition",
        "LAN_HOST_REQUIRED": "bridgeErrorLanHostRequired",
        "LAN_MODEL_REJECTED": "bridgeErrorLanModelRejected",
        "NOT_FOUND": "bridgeErrorNotFound",
        "INVALID_ARGS": "bridgeErrorInvalidArgs",
        "UNSUPPORTED": "bridgeErrorUnsupported",
        "NOT_CONFIGURED": "bridgeErrorNotConfigured",
    ]

    public var errorDescription: String? {
        switch self {
        case .invalidPayload(let detail):
            return "Invalid bridge payload: \(detail)"
        case .remoteError(let code, let message):
            if let key = Self.messageKeys[code] {
                return JHL10n.app.t(key)
            }
            return message.isEmpty ? "[\(code)]" : message
        case .notConnected:
            return "Native bridge transport is not connected."
        case .missingFilePath:
            return "Image resolver returned an empty file path."
        }
    }
}

/// Platform transport implemented by `ios/Runner/FlutterBridgeTransport.swift` and
/// `macos/Runner/FlutterBridgeTransport.swift` (and mocked in unit tests).
public protocol NativeBridgeTransport: AnyObject, Sendable {
    /// Invokes a method on `jhentai/native_bridge`.
    func invoke(method: String, arguments: [String: any Sendable]?) async throws -> BridgeBox

    /// Stream of push events received over `jhentai/native_events` (`BasicMessageChannel`),
    /// each shaped as `{"type": String, "payload": [String: Any]}`.
    var events: AsyncStream<BridgeBox> { get }
}
