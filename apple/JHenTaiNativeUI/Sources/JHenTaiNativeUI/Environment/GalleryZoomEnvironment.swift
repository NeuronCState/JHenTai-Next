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

    /// macOS has no zoom navigation transition, and matched geometry does not work across
    /// a navigation push, so the detail cover grows into place on its own.
    @available(iOS 26.0, macOS 26.0, *)
    @ViewBuilder
    func galleryCoverEntrance() -> some View {
        #if os(macOS)
        modifier(GalleryCoverEntrance())
        #else
        self
        #endif
    }

    /// Subtle macOS hover scale for gallery cards (no-op on iOS or when Reduce Motion is enabled).
    @available(iOS 26.0, macOS 26.0, *)
    @ViewBuilder
    func galleryCardInteractiveMotion() -> some View {
        #if os(macOS)
        modifier(GalleryCardHoverMotion())
        #else
        self
        #endif
    }
}

#if os(macOS)
@available(macOS 26.0, *)
private struct GalleryCardHoverMotion: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(isHovered && !reduceMotion ? 1.015 : 1.0)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}
#endif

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
private struct GalleryCoverEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(hasAppeared || reduceMotion ? 1 : 0.86)
            .opacity(hasAppeared ? 1 : 0)
            .onAppear {
                withAnimation(.spring(duration: 0.32, bounce: 0.12)) { hasAppeared = true }
            }
    }
}
#endif
