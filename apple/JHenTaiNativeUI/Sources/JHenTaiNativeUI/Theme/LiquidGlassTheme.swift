import SwiftUI

/// Curated Apple Liquid Glass accent/theme color presets persisted via `@AppStorage`.
public enum JHAccentColorPreset: String, CaseIterable, Identifiable, Sendable {
    case system
    case indigo
    case purple
    case pink
    case orange
    case green
    case monochrome

    public static let storageKey = "jhentai.native.accentColor"

    public var id: String { rawValue }

    public var l10nKey: String {
        switch self {
        case .system: return "colorSystem"
        case .indigo: return "colorIndigo"
        case .purple: return "colorPurple"
        case .pink: return "colorPink"
        case .orange: return "colorOrange"
        case .green: return "colorGreen"
        case .monochrome: return "colorMono"
        }
    }

    public var swatchColor: Color {
        switch self {
        case .system: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        case .orange: return .orange
        case .green: return .green
        case .monochrome: return .primary
        }
    }

    /// Tint color applied to `JHenTaiRootView` (`nil` lets Apple system blue apply natively).
    public var tintColor: Color? {
        switch self {
        case .system: return nil
        default: return swatchColor
        }
    }

    public static func resolve(_ raw: String) -> Color? {
        (JHAccentColorPreset(rawValue: raw) ?? .system).tintColor
    }

    /// Concrete accent color for custom views (such as macOS sidebar rows)
    /// where AppKit ignores SwiftUI's `.tint(_:)`.
    public static func effectiveColor(_ raw: String) -> Color {
        (JHAccentColorPreset(rawValue: raw) ?? .system).tintColor ?? .accentColor
    }
}

private struct JHAccentColorEnvironmentKey: EnvironmentKey {
    static let defaultValue: Color = .accentColor
}

public extension EnvironmentValues {
    var jhAccentColor: Color {
        get { self[JHAccentColorEnvironmentKey.self] }
        set { self[JHAccentColorEnvironmentKey.self] = newValue }
    }
}

/// E-Hentai / ExHentai category badge colors matching JHenTai's visual identity.
public enum EHCategoryStyle {
    public static func color(for category: String) -> Color {
        switch category.lowercased() {
        case "doujinshi": return Color(red: 0.91, green: 0.29, blue: 0.29)
        case "manga": return Color(red: 0.96, green: 0.56, blue: 0.16)
        case "artist cg", "artistcg": return Color(red: 0.87, green: 0.72, blue: 0.16)
        case "game cg", "gamecg": return Color(red: 0.30, green: 0.69, blue: 0.31)
        case "western": return Color(red: 0.55, green: 0.76, blue: 0.29)
        case "non-h": return Color(red: 0.16, green: 0.71, blue: 0.86)
        case "image set", "imageset": return Color(red: 0.25, green: 0.48, blue: 0.90)
        case "cosplay": return Color(red: 0.61, green: 0.35, blue: 0.71)
        case "asian porn", "asianporn": return Color(red: 0.85, green: 0.44, blue: 0.68)
        case "misc": return Color(red: 0.56, green: 0.56, blue: 0.60)
        default: return Color.accentColor
        }
    }

    public static func tagColor(from argb: Int?) -> Color? {
        guard let argb else { return nil }
        let a = Double((argb >> 24) & 0xFF) / 255.0
        let r = Double((argb >> 16) & 0xFF) / 255.0
        let g = Double((argb >> 8) & 0xFF) / 255.0
        let b = Double(argb & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: a > 0 ? a : 1.0)
    }
}

/// Reusable iOS/macOS 26+ Liquid Glass surface modifier with interactive support.
@available(iOS 26.0, macOS 26.0, *)
public extension View {
    func jhGlassCapsule(interactive: Bool = false) -> some View {
        self.glassEffect(
            interactive ? .regular.interactive() : .regular,
            in: Capsule()
        )
    }

    func jhGlassCard(cornerRadius: CGFloat = 18, interactive: Bool = false) -> some View {
        self.glassEffect(
            interactive ? .regular.interactive() : .regular,
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
    }
}

/// Compact category pill badge used on gallery cards and detail headers.
public struct CategoryBadge: View {
    public let category: String

    public init(category: String) {
        self.category = category
    }

    public var body: some View {
        Text(category)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(EHCategoryStyle.color(for: category), in: Capsule())
    }
}

/// Tag pill supporting watched/highlighted tag colors from Dart.
public struct TagPillView: View {
    public let tag: TagDTO

    public init(tag: TagDTO) {
        self.tag = tag
    }

    public var body: some View {
        let bg = EHCategoryStyle.tagColor(from: tag.backgroundColor)
        let fg = EHCategoryStyle.tagColor(from: tag.color)

        Text(tag.displayText)
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(fg ?? (bg != nil ? .white : .primary))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                bg ?? Color.secondary.opacity(0.14),
                in: Capsule()
            )
    }
}

/// Star rating display for galleries.
public struct RatingBadgeView: View {
    public let rating: Double
    public let hasRated: Bool

    public init(rating: Double, hasRated: Bool = false) {
        self.rating = rating
        self.hasRated = hasRated
    }

    public var body: some View {
        HStack(spacing: 3) {
            Image(systemName: hasRated ? "star.fill" : "star.leadinghalf.filled")
                .font(.caption2)
                .foregroundStyle(hasRated ? .blue : .orange)
            Text(String(format: "%.1f", rating))
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
        }
    }
}
