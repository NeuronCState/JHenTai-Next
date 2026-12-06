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
    @ObservedObject var client: JHenTaiBridgeClient
    let text: String

    var body: some View {
        let displayed: String = {
            if client.isGalleryTextAutoTranslateEnabled,
               let cached = client.galleryTextTranslations[text],
               !cached.isEmpty {
                return cached
            }
            return text
        }()

        Text(displayed)
            .task(id: "\(client.isGalleryTextAutoTranslateEnabled)|\(text)") {
                guard client.isGalleryTextAutoTranslateEnabled else { return }
                _ = await client.translateGalleryText(text)
            }
    }
}
