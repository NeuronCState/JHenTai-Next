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
        modifier(GalleryZoomSource(id: id, cornerRadius: cornerRadius))
    }

    /// macOS has no zoom navigation transition, so the cover uses matched geometry instead.
    @available(iOS 26.0, macOS 26.0, *)
    @ViewBuilder
    func galleryCoverMatch(id: GalleryDTO.ID) -> some View {
        #if os(macOS)
        modifier(GalleryCoverMatch(id: id))
        #else
        self
        #endif
    }
}

@available(iOS 26.0, macOS 26.0, *)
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

#if os(macOS)
@available(macOS 26.0, *)
private struct GalleryCoverMatch: ViewModifier {
    @Environment(\.galleryZoomNamespace) private var zoomNamespace
    let id: GalleryDTO.ID

    func body(content: Content) -> some View {
        if let zoomNamespace {
            content.matchedGeometryEffect(id: id, in: zoomNamespace)
        } else {
            content
        }
    }
}
#endif
