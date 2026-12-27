import SwiftUI

/// Window-driven chrome sizes. Large and ultrawide screens get a wider sidebar,
/// a wider settings column, and slightly larger type instead of staying at the
/// compact Mac defaults.
enum JHAdaptiveChrome {
    static func scale(for width: CGFloat) -> CGFloat {
        switch width {
        case ..<1200: return 1
        case ..<1800: return 1.12
        case ..<2600: return 1.24
        default: return 1.36
        }
    }

    static func sidebarMin(for width: CGFloat) -> CGFloat {
        width >= 1800 ? 260 : 220
    }

    static func sidebarIdeal(for width: CGFloat) -> CGFloat {
        min(420, max(230, width * 0.15))
    }

    static func sidebarMax(for width: CGFloat) -> CGFloat {
        max(sidebarIdeal(for: width), width >= 1800 ? 420 : 300)
    }

    static func settingsWidth(for width: CGFloat) -> CGFloat {
        min(max(680, width * 0.46), 1200)
    }

    static func typeSize(for width: CGFloat) -> DynamicTypeSize {
        switch width {
        case ..<1400: return .large
        case ..<2200: return .xLarge
        default: return .xxLarge
        }
    }

    /// The window-based size only ever enlarges the user's own text size.
    static func typeSize(for width: CGFloat, user: DynamicTypeSize) -> DynamicTypeSize {
        max(user, typeSize(for: width))
    }

    static func controlSize(for width: CGFloat) -> ControlSize {
        width >= 1800 ? .large : .regular
    }
}

/// macOS's automatic Form style uses a centered two-column grid. These pages
/// contain navigation rows and long descriptions, so use a scrolling grouped
/// form consistently, including forms presented in sheets.
@available(iOS 26.0, macOS 26.0, *)
struct JHSettingsForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(macOS)
        GeometryReader { proxy in
            let available = max(0, proxy.size.width)
            let preferred = min(max(0, available - 32), JHAdaptiveChrome.settingsWidth(for: available))
            let formWidth = available <= 512 ? available : max(480, preferred)
            Form { content }
                .formStyle(.grouped)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .frame(width: formWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        #else
        Form { content }
        #endif
    }
}

extension View {
    /// Keyboard setup for endpoint, API address and proxy fields.
    func jhURLInput() -> some View {
        #if os(iOS)
        self.keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        self
        #endif
    }

    func jhPinInput() -> some View {
        #if os(iOS)
        self.keyboardType(.numberPad)
        #else
        self
        #endif
    }

    /// Extends the touch area on iOS by `outset` on each side without changing
    /// the layout. Pick it so the drawn size plus twice the outset reaches 44pt.
    func jhTouchTarget(outset: CGFloat = 16) -> some View {
        #if os(iOS)
        self.padding(outset)
            .contentShape(Rectangle())
            .padding(-outset)
        #else
        self
        #endif
    }

    func jhSettingsSheet() -> some View {
        #if os(macOS)
        self.frame(minWidth: 480, idealWidth: 600, minHeight: 420, idealHeight: 640)
        #else
        self
        #endif
    }
}
