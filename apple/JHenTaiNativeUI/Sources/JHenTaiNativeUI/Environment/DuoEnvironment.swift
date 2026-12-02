import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// Indicates which side of the screen holds the iPhone Duo vertical hardware bar
/// (asymmetric horizontal safe-area inset with zero top safe area).
public enum DuoBarSide: String, Sendable, Equatable {
    case none
    case leading
    case trailing
}

/// High-level adaptive navigation shell mode for JHenTai across Apple form factors.
public enum JHenTaiLayoutMode: String, Sendable, Equatable {
    /// Compact iPhone portrait (or folded iPhone Duo): native bottom Liquid Glass TabView + drawer.
    case compactTabs
    /// iPhone Duo unfolded / wide iPhone viewport: native bottom Liquid Glass TabView + drawer
    /// with multi-column grid, Duo vertical-bar ergonomics, and smart double-page reader spread.
    case duoSplit
    /// iPadOS or macOS regular-width viewport: native NavigationSplitView with full sidebar.
    case regularSplit

    /// Only iPadOS regular and macOS use `NavigationSplitView`; iPhone and iPhone Duo
    /// keep the native iOS 26/27 bottom `TabView` + slide-out drawer.
    public var usesSplitView: Bool {
        self == .regularSplit
    }
}

/// Immutable snapshot of viewport geometry and iPhone Duo state,
/// suitable for pure unit testing and SwiftUI environment propagation.
public struct DuoLayoutMetrics: Sendable, Equatable {
    public let viewportSize: CGSize
    public let safeAreaTop: CGFloat
    public let safeAreaBottom: CGFloat
    public let safeAreaLeading: CGFloat
    public let safeAreaTrailing: CGFloat
    public let barSide: DuoBarSide
    public let isDuoVerticalBar: Bool
    public let layoutMode: JHenTaiLayoutMode
    public let recommendedGridColumns: Int

    public init(
        viewportSize: CGSize,
        safeAreaTop: CGFloat,
        safeAreaBottom: CGFloat,
        safeAreaLeading: CGFloat,
        safeAreaTrailing: CGFloat,
        barSide: DuoBarSide,
        isDuoVerticalBar: Bool,
        layoutMode: JHenTaiLayoutMode,
        recommendedGridColumns: Int
    ) {
        self.viewportSize = viewportSize
        self.safeAreaTop = safeAreaTop
        self.safeAreaBottom = safeAreaBottom
        self.safeAreaLeading = safeAreaLeading
        self.safeAreaTrailing = safeAreaTrailing
        self.barSide = barSide
        self.isDuoVerticalBar = isDuoVerticalBar
        self.layoutMode = layoutMode
        self.recommendedGridColumns = recommendedGridColumns
    }

    public static let defaultCompact = DuoLayoutMetrics(
        viewportSize: CGSize(width: 393, height: 852),
        safeAreaTop: 59,
        safeAreaBottom: 34,
        safeAreaLeading: 0,
        safeAreaTrailing: 0,
        barSide: .none,
        isDuoVerticalBar: false,
        layoutMode: .compactTabs,
        recommendedGridColumns: 2
    )

    public static let defaultRegular = DuoLayoutMetrics(
        viewportSize: CGSize(width: 1200, height: 800),
        safeAreaTop: 0,
        safeAreaBottom: 0,
        safeAreaLeading: 0,
        safeAreaTrailing: 0,
        barSide: .none,
        isDuoVerticalBar: false,
        layoutMode: .regularSplit,
        recommendedGridColumns: 4
    )

    /// Evaluates iPhone Duo vertical-bar geometry and adaptive layout mode.
    ///
    /// On iPhone Duo unfolded / vertical-bar orientation, the system reports an asymmetric
    /// horizontal safe-area inset with `top == 0 && ((leading > 0) != (trailing > 0))`.
    public static func evaluate(
        viewportSize: CGSize,
        safeAreaTop: CGFloat,
        safeAreaBottom: CGFloat,
        safeAreaLeading: CGFloat,
        safeAreaTrailing: CGFloat,
        isCompactHorizontalSizeClass: Bool,
        isMacOS: Bool = false,
        isPhoneIdiom: Bool = false
    ) -> DuoLayoutMetrics {
        let eps: CGFloat = 0.5
        let hasTop = safeAreaTop > eps
        let hasLeading = safeAreaLeading > eps
        let hasTrailing = safeAreaTrailing > eps

        let isDuoVerticalBar = !isMacOS && !hasTop && (hasLeading != hasTrailing)
        let barSide: DuoBarSide
        if isDuoVerticalBar {
            barSide = hasLeading ? .leading : .trailing
        } else {
            barSide = .none
        }

        let effectiveWidth = max(0, viewportSize.width - safeAreaLeading - safeAreaTrailing)

        let layoutMode: JHenTaiLayoutMode
        if isMacOS {
            layoutMode = .regularSplit
        } else if isDuoVerticalBar {
            layoutMode = .duoSplit
        } else if isPhoneIdiom {
            // Horizontal size class may become regular while unfolding a phone.
            // This changes content density only; it must never select regularSplit
            // (which would replace the TabView / NavigationStack state owners).
            layoutMode = (!isCompactHorizontalSizeClass || effectiveWidth >= 680) ? .duoSplit : .compactTabs
        } else if !isCompactHorizontalSizeClass || effectiveWidth >= 680 {
            layoutMode = .regularSplit
        } else {
            layoutMode = .compactTabs
        }

        let columns: Int
        switch effectiveWidth {
        case ..<430:
            columns = 2
        case 430..<740:
            columns = 3
        case 740..<1060:
            columns = 4
        default:
            columns = 5
        }

        return DuoLayoutMetrics(
            viewportSize: viewportSize,
            safeAreaTop: safeAreaTop,
            safeAreaBottom: safeAreaBottom,
            safeAreaLeading: safeAreaLeading,
            safeAreaTrailing: safeAreaTrailing,
            barSide: barSide,
            isDuoVerticalBar: isDuoVerticalBar,
            layoutMode: layoutMode,
            recommendedGridColumns: columns
        )
    }

    /// True when ergonomic right-side back button placement is advantageous
    /// (e.g., iPhone Duo vertical-bar layout where thumb reaches the trailing edge).
    public var supportsErgonomicTrailingBack: Bool {
        isDuoVerticalBar || layoutMode == .duoSplit
    }
}

private struct DuoLayoutMetricsKey: EnvironmentKey {
    #if os(macOS)
    static let defaultValue: DuoLayoutMetrics = .defaultRegular
    #else
    static let defaultValue: DuoLayoutMetrics = .defaultCompact
    #endif
}

public extension EnvironmentValues {
    var duoLayoutMetrics: DuoLayoutMetrics {
        get { self[DuoLayoutMetricsKey.self] }
        set { self[DuoLayoutMetricsKey.self] = newValue }
    }
}

/// Container that continuously tracks `GeometryReader` viewport size, safe-area insets,
/// `horizontalSizeClass`, and (on iOS) active `UIWindowScene` safe-area updates so that
/// folding/unfolding or rotating an iPhone Duo seamlessly updates `duoLayoutMetrics`
/// without recreating the child view hierarchy or losing navigation state.
@available(iOS 17.0, macOS 14.0, *)
public struct DuoEnvironmentProvider<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var metrics: DuoLayoutMetrics
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        #if os(macOS)
        _metrics = State(initialValue: .defaultRegular)
        #else
        _metrics = State(initialValue: .defaultCompact)
        #endif
        self.content = content()
    }

    public var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.duoLayoutMetrics, metrics)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            updateMetrics(for: proxy)
                        }
                        .onChange(of: proxy.size) { _, _ in
                            updateMetrics(for: proxy)
                        }
                        .onChange(of: proxy.safeAreaInsets) { _, _ in
                            updateMetrics(for: proxy)
                        }
                        .onChange(of: horizontalSizeClass) { _, _ in
                            updateMetrics(for: proxy)
                        }
                        #if canImport(UIKit)
                        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
                            updateMetrics(for: proxy)
                        }
                        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
                            updateMetrics(for: proxy)
                        }
                        #endif
                }
            }
    }

    private func resolvedMetrics(for proxy: GeometryProxy) -> DuoLayoutMetrics {
        #if os(macOS)
        return DuoLayoutMetrics.evaluate(
            viewportSize: proxy.size,
            safeAreaTop: proxy.safeAreaInsets.top,
            safeAreaBottom: proxy.safeAreaInsets.bottom,
            safeAreaLeading: proxy.safeAreaInsets.leading,
            safeAreaTrailing: proxy.safeAreaInsets.trailing,
            isCompactHorizontalSizeClass: false,
            isMacOS: true
        )
        #else
        // Prefer proxy safeAreaInsets; cross-check key window safeAreaInsets on iOS
        // when GeometryReader sits inside an ignoresSafeArea container.
        var top = proxy.safeAreaInsets.top
        var bottom = proxy.safeAreaInsets.bottom
        var leading = proxy.safeAreaInsets.leading
        var trailing = proxy.safeAreaInsets.trailing

        if top == 0 && bottom == 0 && leading == 0 && trailing == 0,
           let windowInsets = Self.activeWindowSafeAreaInsets() {
            top = windowInsets.top
            bottom = windowInsets.bottom
            leading = windowInsets.left
            trailing = windowInsets.right
        }

        return DuoLayoutMetrics.evaluate(
            viewportSize: proxy.size,
            safeAreaTop: top,
            safeAreaBottom: bottom,
            safeAreaLeading: leading,
            safeAreaTrailing: trailing,
            isCompactHorizontalSizeClass: horizontalSizeClass == .compact,
            isMacOS: false,
            isPhoneIdiom: UIDevice.current.userInterfaceIdiom == .phone
        )
        #endif
    }

    private func updateMetrics(for proxy: GeometryProxy) {
        let next = resolvedMetrics(for: proxy)
        if next != metrics {
            metrics = next
        }
    }

    #if canImport(UIKit)
    @MainActor
    private static func activeWindowSafeAreaInsets() -> UIEdgeInsets? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let keyWindow = activeScene?.windows.first { $0.isKeyWindow } ?? activeScene?.windows.first
        return keyWindow?.safeAreaInsets
    }
    #endif
}
