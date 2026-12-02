import SwiftUI

private struct GalleryZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var galleryZoomNamespace: Namespace.ID? {
        get { self[GalleryZoomNamespaceKey.self] }
        set { self[GalleryZoomNamespaceKey.self] = newValue }
    }
}

extension View {
    @available(iOS 26.0, macOS 26.0, *)
    @ViewBuilder
    func galleryZoomSource(id: GalleryDTO.ID, cornerRadius: CGFloat = 0) -> some View {
        #if os(iOS)
        modifier(GalleryZoomSource(id: id, cornerRadius: cornerRadius))
        #else
        self
        #endif
    }
}

#if os(iOS)
@available(iOS 26.0, *)
private struct GalleryZoomSource: ViewModifier {
    @Environment(\.galleryZoomNamespace) private var zoomNamespace
    let id: GalleryDTO.ID
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if let zoomNamespace {
            content.matchedTransitionSource(id: id, in: zoomNamespace) { configuration in
                configuration.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            content
        }
    }
}
#endif
