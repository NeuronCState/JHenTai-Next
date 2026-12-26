import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// Pure geometry and gesture threshold helpers for the DeepSeek-style content-shift drawer.
public enum ContentShiftDrawerMetrics {
    /// Drawer width (~280–300pt on iPhone, ~310pt on iPhone Duo unfolded) leaving a
    /// generous peek of the shifted main app card on the trailing edge.
    public static func drawerWidth(for viewportWidth: CGFloat, isDuo: Bool = false) -> CGFloat {
        if isDuo || viewportWidth >= 560 {
            return min(312, max(280, viewportWidth * 0.48))
        }
        return min(300, max(268, viewportWidth * 0.76))
    }

    public static func clampedOffset(
        baseOpen: Bool,
        translationX: CGFloat,
        drawerWidth: CGFloat
    ) -> CGFloat {
        let raw = (baseOpen ? drawerWidth : 0) + translationX
        return min(drawerWidth, max(0, raw))
    }

    public static func cardCornerRadius(for progress: CGFloat) -> CGFloat {
        36 * min(1, max(0, progress))
    }

    public static func cardScale(for progress: CGFloat) -> CGFloat {
        // Keep vertical scale strictly 1.0 in both portrait and Duo so iOS 27's top floating
        // Liquid Glass toolbar buttons stay locked at y = 0 with zero downward jump.
        1.0
    }

    public static func shouldFinishOpen(
        baseOpen: Bool,
        translationX: CGFloat,
        predictedEndTranslationX: CGFloat,
        drawerWidth: CGFloat
    ) -> Bool {
        let current = clampedOffset(baseOpen: baseOpen, translationX: translationX, drawerWidth: drawerWidth)
        let predicted = clampedOffset(baseOpen: baseOpen, translationX: predictedEndTranslationX, drawerWidth: drawerWidth)
        if !baseOpen {
            return current >= drawerWidth * 0.35 || predicted >= drawerWidth * 0.48
        } else {
            return current >= drawerWidth * 0.65 && predicted >= drawerWidth * 0.45
        }
    }
}

/// DeepSeek iOS-style native SwiftUI content-shift drawer for iPhone & iPhone Duo.
///
/// Lives inside the browse NavigationStack root; TabView and navigation chrome stay stationary.
/// Pulling right shifts only browse content as a floating rounded-corner card (`cornerRadius: 36 * progress`,
/// subtle vertical scale `1.0 - 0.04 * progress`, soft ambient shadow, and light
/// tap-to-dismiss veil). When `isGestureEnabled` is `false` (e.g. `detailPath` non-empty),
/// no horizontal drag gesture is attached so `NavigationStack` swipe-back works unimpeded.
@available(iOS 26.0, macOS 26.0, *)
public struct ContentShiftDrawerView<DrawerContent: View, MainContent: View>: View {
    @Binding public var isOpen: Bool
    public let isGestureEnabled: Bool
    private let drawerContent: DrawerContent
    private let mainContent: MainContent

    @Environment(\.duoLayoutMetrics) private var duo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measuredWidth: CGFloat = 393
    @State private var dragTranslationX: CGFloat = 0
    @State private var isDragging: Bool = false
    @State private var didFireThresholdHaptic: Bool = false

    public init(
        isOpen: Binding<Bool>,
        isGestureEnabled: Bool,
        @ViewBuilder drawer: () -> DrawerContent,
        @ViewBuilder content: () -> MainContent
    ) {
        self._isOpen = isOpen
        self.isGestureEnabled = isGestureEnabled
        self.drawerContent = drawer()
        self.mainContent = content()
    }

    public var body: some View {
        let viewportWidth = measuredWidth > 0 ? measuredWidth : duo.viewportSize.width
        let width = ContentShiftDrawerMetrics.drawerWidth(
            for: viewportWidth,
            isDuo: duo.layoutMode == .duoSplit
        )
        let shift = isDragging
            ? ContentShiftDrawerMetrics.clampedOffset(baseOpen: isOpen, translationX: dragTranslationX, drawerWidth: width)
            : (isOpen ? width : 0)
        let progress = width > 0 ? min(1, max(0, shift / width)) : 0
        // Keep vertical scale strictly 1.0 (top edge locked at y = 0) in both portrait and
        // iPhone Duo so iOS 27 floating Liquid Glass toolbar buttons never jump downward.
        let cornerRadius = duo.isDuoVerticalBar ? 0 : ContentShiftDrawerMetrics.cardCornerRadius(for: progress)

        ZStack(alignment: .leading) {
            // Clean, borderless system canvas visible behind the floating shifted app card.
            if progress > 0.001 {
                drawerCanvasBackground
                    .ignoresSafeArea()

                // Borderless left drawer panel seated directly on the system canvas.
                drawerContent
                    .frame(width: width)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .offset(x: (progress - 1) * (width * 0.14))
                    .opacity(Double(min(1, 0.35 + progress * 0.65)))
                    .allowsHitTesting(isOpen)
            }

            // Keep a single stable view hierarchy for `mainContent` so `@State` and
            // scroll position never reset when transitioning between rest and drag.
            let isShifted = progress > 0.001
            ZStack {
                mainContent

                if isShifted {
                    Color.black
                        .opacity(Double(progress) * 0.08)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(drawerAnimation) {
                                isOpen = false
                            }
                        }
                        .allowsHitTesting(isOpen)
                }
            }
            .mask {
                RoundedRectangle(cornerRadius: isShifted ? cornerRadius : 0, style: .continuous)
                    .ignoresSafeArea()
            }
            .offset(x: isShifted ? shift : 0)
            .shadow(
                color: isShifted ? .black.opacity(Double(progress) * 0.14) : .clear,
                radius: isShifted ? 24 * progress : 0,
                x: -6,
                y: 0
            )
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { measuredWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, newWidth in measuredWidth = newWidth }
            }
            .ignoresSafeArea()
        }
        .simultaneousGesture(
            (isGestureEnabled || isOpen) ? drawerDragGesture(drawerWidth: width) : nil
        )
        .animation(drawerAnimation, value: isOpen)
    }

    private var drawerAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)
    }

    private var drawerCanvasBackground: Color {
        #if os(macOS)
        return Color(nsColor: .windowBackgroundColor)
        #else
        return Color(uiColor: .systemGroupedBackground)
        #endif
    }

    private func drawerDragGesture(drawerWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .local)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) * 1.15 else {
                    return
                }
                if !isOpen && value.translation.width <= 0 { return }
                if isOpen && value.translation.width >= 0 { return }

                isDragging = true
                dragTranslationX = value.translation.width

                let shift = ContentShiftDrawerMetrics.clampedOffset(
                    baseOpen: isOpen,
                    translationX: value.translation.width,
                    drawerWidth: drawerWidth
                )
                let crossed = !isOpen && shift >= drawerWidth * 0.35
                if crossed && !didFireThresholdHaptic {
                    didFireThresholdHaptic = true
                    triggerLightHaptic()
                } else if !crossed && didFireThresholdHaptic {
                    didFireThresholdHaptic = false
                }
            }
            .onEnded { value in
                guard isDragging else { return }
                let shouldOpen = ContentShiftDrawerMetrics.shouldFinishOpen(
                    baseOpen: isOpen,
                    translationX: value.translation.width,
                    predictedEndTranslationX: value.predictedEndTranslation.width,
                    drawerWidth: drawerWidth
                )
                withAnimation(drawerAnimation) {
                    isOpen = shouldOpen
                    isDragging = false
                    dragTranslationX = 0
                }
                didFireThresholdHaptic = false
            }
    }

    private func triggerLightHaptic() {
        #if canImport(UIKit)
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
        #endif
    }
}
