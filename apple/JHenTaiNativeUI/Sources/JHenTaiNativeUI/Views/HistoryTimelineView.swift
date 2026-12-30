import Foundation
import SwiftUI

public struct HistoryTimelineItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let gallery: GalleryDTO
    public let dayKey: String
    public let timeText: String
    public let readDate: String?

    public init(
        id: String,
        gallery: GalleryDTO,
        dayKey: String,
        timeText: String,
        readDate: String?
    ) {
        self.id = id
        self.gallery = gallery
        self.dayKey = dayKey
        self.timeText = timeText
        self.readDate = readDate
    }
}

public struct HistoryTimelineDayGroup: Identifiable, Sendable, Equatable {
    public var id: String { dayKey }
    public let dayKey: String
    public let dateLabel: String
    public let items: [HistoryTimelineItem]

    public init(dayKey: String, dateLabel: String, items: [HistoryTimelineItem]) {
        self.dayKey = dayKey
        self.dateLabel = dateLabel
        self.items = items
    }
}

public enum HistoryTimelineGrouping {
    public static func dedupeKey(for gallery: GalleryDTO) -> String {
        let day = resolvedDayKey(for: gallery, calendar: .current)
        if !day.isEmpty {
            return "\(gallery.gid)::\(day)"
        }
        return "\(gallery.gid)::\(gallery.lastReadTime ?? "")"
    }

    public static func group(
        galleries: [GalleryDTO],
        l10n: JHL10n,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [HistoryTimelineDayGroup] {
        let todayKey = formatDayKey(now, calendar: calendar)
        let yesterdayDate = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        let yesterdayKey = formatDayKey(yesterdayDate, calendar: calendar)

        var groups: [HistoryTimelineDayGroup] = []
        var groupIndexByKey: [String: Int] = [:]

        for gallery in galleries {
            let parsedDate = parseReadTime(gallery.lastReadTime)
            let rawDayKey: String
            if let explicit = gallery.readDate, !explicit.isEmpty {
                rawDayKey = explicit
            } else if let parsedDate {
                rawDayKey = formatDayKey(parsedDate, calendar: calendar)
            } else {
                rawDayKey = ""
            }
            let dayKey = rawDayKey.isEmpty ? "unknown" : rawDayKey
            let label = formatDateLabel(
                dayKey: dayKey,
                todayKey: todayKey,
                yesterdayKey: yesterdayKey,
                l10n: l10n
            )
            let timeText = formatTimeText(parsedDate, calendar: calendar)
            let item = HistoryTimelineItem(
                id: "\(gallery.gid)::\(dayKey)",
                gallery: gallery,
                dayKey: dayKey,
                timeText: timeText,
                readDate: rawDayKey.isEmpty ? nil : rawDayKey
            )

            if let idx = groupIndexByKey[dayKey] {
                let existing = groups[idx]
                if !existing.items.contains(where: { $0.id == item.id }) {
                    groups[idx] = HistoryTimelineDayGroup(
                        dayKey: existing.dayKey,
                        dateLabel: existing.dateLabel,
                        items: existing.items + [item]
                    )
                }
            } else {
                groupIndexByKey[dayKey] = groups.count
                groups.append(
                    HistoryTimelineDayGroup(
                        dayKey: dayKey,
                        dateLabel: label,
                        items: [item]
                    )
                )
            }
        }
        return groups
    }

    public static func parseReadTime(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        // Fast zero-allocation ASCII parser for standard ISO-8601 / Dart timestamps.
        if let fastDate = parseISO8601Fast(trimmed) {
            return fastDate
        }

        let isoWithFractional = ISO8601DateFormatter()
        isoWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoWithFractional.date(from: trimmed) {
            return date
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: trimmed) {
            return date
        }

        let localFormats = [
            "yyyy-MM-dd'T'HH:mm:ss.SSSSSS",
            "yyyy-MM-dd'T'HH:mm:ss.SSS",
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd HH:mm:ss.SSSSSS",
            "yyyy-MM-dd HH:mm:ss.SSS",
            "yyyy-MM-dd HH:mm:ss",
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        for format in localFormats {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }
        return nil
    }

    private static func parseISO8601Fast(_ s: String) -> Date? {
        let bytes = Array(s.utf8)
        guard bytes.count >= 19,
              bytes[4] == 45, // '-'
              bytes[7] == 45, // '-'
              bytes[10] == 84 || bytes[10] == 32, // 'T' or ' '
              bytes[13] == 58, // ':'
              bytes[16] == 58  // ':'
        else { return nil }

        func parseDigits(_ start: Int, _ count: Int) -> Int? {
            guard start + count <= bytes.count else { return nil }
            var value = 0
            for i in start..<(start + count) {
                let d = Int(bytes[i]) - 48
                guard d >= 0 && d <= 9 else { return nil }
                value = value * 10 + d
            }
            return value
        }

        guard let year = parseDigits(0, 4),
              let month = parseDigits(5, 2),
              let day = parseDigits(8, 2),
              let hour = parseDigits(11, 2),
              let minute = parseDigits(14, 2),
              let second = parseDigits(17, 2),
              month >= 1 && month <= 12,
              day >= 1 && day <= 31,
              hour >= 0 && hour <= 23,
              minute >= 0 && minute <= 59,
              second >= 0 && second <= 59
        else { return nil }

        var idx = 19
        var nanosecond = 0
        if idx < bytes.count, bytes[idx] == 46 { // '.'
            idx += 1
            let fracStart = idx
            var scale = 100_000_000
            while idx < bytes.count {
                let d = Int(bytes[idx]) - 48
                guard d >= 0 && d <= 9 else { break }
                if scale > 0 {
                    nanosecond += d * scale
                    scale /= 10
                }
                idx += 1
            }
            if idx == fracStart { return nil }
        }

        var timeZone: TimeZone = .current
        if idx < bytes.count {
            let tzByte = bytes[idx]
            if tzByte == 90 || tzByte == 122 { // 'Z' or 'z'
                idx += 1
                guard idx == bytes.count, let utc = TimeZone(secondsFromGMT: 0) else { return nil }
                timeZone = utc
            } else if tzByte == 43 || tzByte == 45 { // '+' or '-'
                let sign = tzByte == 43 ? 1 : -1
                idx += 1
                guard let tzHour = parseDigits(idx, 2) else { return nil }
                idx += 2
                var tzMin = 0
                if idx < bytes.count {
                    if bytes[idx] == 58 { idx += 1 }
                    guard let parsedMin = parseDigits(idx, 2) else { return nil }
                    tzMin = parsedMin
                    idx += 2
                }
                guard idx == bytes.count, tzHour <= 23, tzMin <= 59,
                      let tz = TimeZone(secondsFromGMT: sign * (tzHour * 3600 + tzMin * 60)) else {
                    return nil
                }
                timeZone = tz
            } else {
                return nil
            }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        comps.nanosecond = nanosecond
        return calendar.date(from: comps)
    }

    private static func resolvedDayKey(for gallery: GalleryDTO, calendar: Calendar) -> String {
        if let explicit = gallery.readDate, !explicit.isEmpty {
            return explicit
        }
        if let parsed = parseReadTime(gallery.lastReadTime) {
            return formatDayKey(parsed, calendar: calendar)
        }
        return ""
    }

    private static func formatDayKey(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else {
            return ""
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func formatTimeText(_ date: Date?, calendar: Calendar) -> String {
        guard let date else { return "--:--" }
        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else {
            return "--:--"
        }
        return String(format: "%02d:%02d", hour, minute)
    }

    private static func formatDateLabel(
        dayKey: String,
        todayKey: String,
        yesterdayKey: String,
        l10n: JHL10n
    ) -> String {
        if dayKey == "unknown" {
            return l10n.t("unknownDate")
        }
        if dayKey == todayKey {
            return "\(l10n.t("today")) · \(dayKey)"
        }
        if dayKey == yesterdayKey {
            return "\(l10n.t("yesterday")) · \(dayKey)"
        }
        return dayKey
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct HistoryTimelineView: View {
    let galleries: [GalleryDTO]
    let l10n: JHL10n
    let onOpen: (GalleryDTO) -> Void
    let onAppear: (GalleryDTO) -> Void
    var onDelete: ((HistoryTimelineItem) -> Void)? = nil

    @State private var availableWidth: CGFloat = 0
    @State private var cachedGroups: [HistoryTimelineDayGroup]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        galleries: [GalleryDTO],
        l10n: JHL10n,
        onOpen: @escaping (GalleryDTO) -> Void,
        onAppear: @escaping (GalleryDTO) -> Void,
        onDelete: ((HistoryTimelineItem) -> Void)? = nil
    ) {
        self.galleries = galleries
        self.l10n = l10n
        self.onOpen = onOpen
        self.onAppear = onAppear
        self.onDelete = onDelete
        _cachedGroups = State(
            initialValue: HistoryTimelineGrouping.group(galleries: galleries, l10n: l10n)
        )
    }

    var body: some View {
        let groups = cachedGroups
        let isWide = availableWidth >= 560

        Group {
            if availableWidth <= 0 {
                Color.clear.frame(height: 1)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        let isFirst = index == 0
                        let isLast = index == groups.count - 1
                        if isWide {
                            wideDayRow(group: group, isFirst: isFirst, isLast: isLast)
                        } else {
                            narrowDayRow(group: group)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: galleries) { _, newGalleries in
            cachedGroups = HistoryTimelineGrouping.group(galleries: newGalleries, l10n: l10n)
        }
        .onChange(of: l10n.language) { _, _ in
            cachedGroups = HistoryTimelineGrouping.group(galleries: galleries, l10n: l10n)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            guard width > 0 else { return }
            let wasWide = availableWidth >= 560
            let nowWide = width >= 560
            if availableWidth <= 0 || wasWide != nowWide || abs(width - availableWidth) > 24 {
                availableWidth = width
            }
        }
    }

    private func wideDayRow(group: HistoryTimelineDayGroup, isFirst: Bool, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 4) {
                Text(group.dateLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
                Text("\(group.items.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            }
            .frame(width: 112, alignment: .trailing)
            .padding(.top, 2)

            ZStack(alignment: .top) {
                Rectangle()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(width: 2)
                    .padding(.top, isFirst ? 10 : 0)
                    .frame(maxHeight: isLast ? 14 : .infinity, alignment: .top)
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 10, height: 10)
                    .padding(.top, 5)
            }
            .frame(width: 14)

            dayCardGrid(items: group.items)
                .padding(.bottom, isLast ? 8 : 20)
        }
    }

    private func narrowDayRow(group: HistoryTimelineDayGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 9, height: 9)
                Text(group.dateLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("\(group.items.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                Spacer()
            }

            dayCardGrid(items: group.items)
        }
        .padding(.bottom, 18)
    }

    private func dayCardGrid(items: [HistoryTimelineItem]) -> some View {
        let columns = [GridItem(.adaptive(minimum: 144, maximum: 168), spacing: 12, alignment: .top)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(items) { item in
                HistoryTimelineCard(item: item)
                    .galleryZoomSource(id: item.gallery.id, cornerRadius: 14)
                    .galleryCardInteractiveMotion()
                    .scrollTransition { [reduceMotion] content, phase in
                        content
                            .opacity(phase.isIdentity || reduceMotion ? 1 : 0.78)
                            .scaleEffect(phase.isIdentity || reduceMotion ? 1 : 0.98)
                    }
                    .onTapGesture { onOpen(item.gallery) }
                    .onAppear { onAppear(item.gallery) }
                    .contextMenu {
                        if let onDelete {
                            Button(role: .destructive) {
                                onDelete(item)
                            } label: {
                                Label(l10n.t("delete"), systemImage: "trash")
                            }
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct HistoryTimelineCard: View {
    let item: HistoryTimelineItem

    var body: some View {
        let gallery = item.gallery
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color.clear
                    .aspectRatio(0.72, contentMode: .fit)
                    .overlay {
                        EHNativeImage(
                            url: gallery.coverUrl,
                            localPath: gallery.coverPath,
                            galleryId: gallery.gid,
                            maxPixelSize: 480
                        )
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .overlay(alignment: .topLeading) {
                Text(item.timeText)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(6)
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 4) {
                    if gallery.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.pink)
                            .padding(4)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    if let pageCount = gallery.pageCount {
                        Text("\(pageCount)P")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.55), in: Capsule())
                    }
                }
                .padding(6)
            }

            NativeTranslatedText(gallery.title)
                .font(.caption.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack(spacing: 4) {
                CategoryBadge(category: gallery.category)
                Spacer(minLength: 2)
                if let language = gallery.language, !language.isEmpty {
                    Text(Self.languageCode(for: language))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(7)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private static func languageCode(for raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "chinese", "zh", "zh-cn", "zh-tw", "zh-hans", "zh-hant": return "ZH"
        case "japanese", "ja", "jp": return "JA"
        case "english", "en": return "EN"
        case "korean", "ko", "kr": return "KO"
        case "french", "fr": return "FR"
        case "german", "de": return "DE"
        case "spanish", "es": return "ES"
        case "russian", "ru": return "RU"
        case "italian", "it": return "IT"
        case "portuguese", "pt": return "PT"
        default: return String(raw.prefix(2)).uppercased()
        }
    }
}
