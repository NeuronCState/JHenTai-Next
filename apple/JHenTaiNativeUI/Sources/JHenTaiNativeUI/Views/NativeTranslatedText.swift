import SwiftUI

/// Renders [text] and, when Apple on-device gallery text auto-translation is
/// enabled on the active [JHenTaiBridgeClient], translates and caches it
/// asynchronously while falling back gracefully to [text].
@available(iOS 26.0, macOS 26.0, *)
public struct NativeTranslatedText: View {
    public let text: String
    private let explicitClient: JHenTaiBridgeClient?

    @Environment(\.nativeBridgeClient) private var envClient

    public init(_ text: String, client: JHenTaiBridgeClient? = nil) {
        self.text = text
        self.explicitClient = client
    }

    public var body: some View {
        if let activeClient = explicitClient ?? envClient {
            NativeTranslatedTextContent(client: activeClient, text: text)
        } else {
            Text(text)
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct NativeTranslatedTextContent: View {
    let client: JHenTaiBridgeClient
    let text: String
    @State private var autoTranslateEnabled: Bool
    @State private var translatedText: String?

    init(client: JHenTaiBridgeClient, text: String) {
        self.client = client
        self.text = text
        let enabled = client.isGalleryTextAutoTranslateEnabled
        _autoTranslateEnabled = State(initialValue: enabled)
        _translatedText = State(initialValue: enabled ? client.galleryTextTranslations[text] : nil)
    }

    var body: some View {
        let displayed: String = {
            if autoTranslateEnabled,
               let cached = translatedText ?? client.galleryTextTranslations[text],
               !cached.isEmpty {
                return cached
            }
            return text
        }()

        Text(displayed)
            .onReceive(client.$isGalleryTextAutoTranslateEnabled) { enabled in
                autoTranslateEnabled = enabled
                if !enabled {
                    translatedText = nil
                }
            }
            .task(id: "\(autoTranslateEnabled)|\(text)") {
                guard autoTranslateEnabled else { return }
                if let cached = client.galleryTextTranslations[text], !cached.isEmpty {
                    translatedText = cached
                    return
                }
                let result = await client.translateGalleryText(text)
                guard !Task.isCancelled, autoTranslateEnabled else { return }
                if !result.isEmpty, result != text {
                    translatedText = result
                }
            }
    }
}
