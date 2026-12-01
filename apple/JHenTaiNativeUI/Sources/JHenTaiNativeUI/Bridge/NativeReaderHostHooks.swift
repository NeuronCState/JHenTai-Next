import SwiftUI

/// Optional platform hooks supplied by `ios/Runner` and `macos/Runner` for
/// native Reader capabilities (keep-awake, iOS volume-button paging, macOS full-screen,
/// and LiveText OCR).
public struct NativeReaderHostHooks: Sendable {
    public let setKeepAwake: (@MainActor @Sendable (Bool) -> Void)?
    public let setVolumeKeyPagingEnabled: (@MainActor @Sendable (Bool, (@MainActor @Sendable (Int) -> Void)?) -> Void)?
    public let toggleFullScreen: (@MainActor @Sendable () -> Void)?
    public let invokeLiveTextOCR: (@MainActor @Sendable (String) async throws -> String)?

    public init(
        setKeepAwake: (@MainActor @Sendable (Bool) -> Void)? = nil,
        setVolumeKeyPagingEnabled: (@MainActor @Sendable (Bool, (@MainActor @Sendable (Int) -> Void)?) -> Void)? = nil,
        toggleFullScreen: (@MainActor @Sendable () -> Void)? = nil,
        invokeLiveTextOCR: (@MainActor @Sendable (String) async throws -> String)? = nil
    ) {
        self.setKeepAwake = setKeepAwake
        self.setVolumeKeyPagingEnabled = setVolumeKeyPagingEnabled
        self.toggleFullScreen = toggleFullScreen
        self.invokeLiveTextOCR = invokeLiveTextOCR
    }
}

private struct NativeReaderHostHooksKey: EnvironmentKey {
    static let defaultValue: NativeReaderHostHooks? = nil
}

public extension EnvironmentValues {
    var nativeReaderHostHooks: NativeReaderHostHooks? {
        get { self[NativeReaderHostHooksKey.self] }
        set { self[NativeReaderHostHooksKey.self] = newValue }
    }
}
