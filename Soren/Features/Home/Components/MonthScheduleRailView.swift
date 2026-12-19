import SwiftUI
import UIKit

/// Draws canonical occupied civil days on a single horizontal time axis.
struct MonthScheduleRailView: View {
    @ScaledMetric(relativeTo: .footnote) private var dateLabelSize: CGFloat = 12

    let presentation: MonthSchedulePresentation
    let width: CGFloat

    var body: some View {
        let font = UIFont.systemFont(ofSize: dateLabelSize)
        let labelWidths = Dictionary(uniqueKeysWithValues: (1...max(1, presentation.daysInMonth)).map { day in
            let text = day.formatted()
            return (day, ceil((text as NSString).size(withAttributes: [.font: font]).width))
        })
        let layout = MonthScheduleRailLayout.make(
            presentation: presentation, width: width, labelWidths: labelWidths
        )

        if layout.isDrawable {
            rail(layout, font: font)
        } else {
            readableSchedule(layout)
        }
    }

    private func rail(_ layout: MonthScheduleRailLayout, font: UIFont) -> some View {
        let labelHeight = ceil(font.lineHeight)
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(SoftClubColor.subtleSeparator)
                .frame(width: layout.axisWidth, height: 0.5)
                .position(x: layout.width / 2, y: layout.axisY)
                .accessibilityHidden(true)

            ForEach(layout.markers) { marker in
                Capsule()
                    .fill(SoftClubColor.textPrimary)
                    .frame(width: marker.frame.width, height: marker.frame.height)
                    .position(x: marker.frame.midX, y: marker.frame.midY)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(accessibleDay(marker))
            }

            if let today = layout.todayFrame {
                Capsule()
                    .fill(SoftClubColor.signatureRed)
                    .frame(width: today.width, height: today.height)
                    .position(x: today.midX, y: today.midY)
                    .accessibilityLabel(String(localized: "Сегодня"))
            }

            ForEach(layout.labels) { label in
                Text(label.day.formatted())
                    .font(Font(font))
                    .foregroundStyle(SoftClubColor.textSecondary)
                    .fixedSize()
                    .position(x: label.x, y: layout.labelTop + labelHeight / 2)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: layout.width, height: layout.labelTop + labelHeight)
    }

    /// Extremely narrow proposals retain each occupied date and count as text.
    private func readableSchedule(_ layout: MonthScheduleRailLayout) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            if layout.showsToday {
                Text(String(localized: "Сегодня"))
                    .foregroundStyle(SoftClubColor.signatureRed)
            }
            ForEach(layout.markers) { marker in
                Text(accessibleDay(marker))
                    .foregroundStyle(SoftClubColor.textSecondary)
            }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func accessibleDay(_ marker: MonthScheduleRailLayout.Marker) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let dateText: String
        if let date = calendar.date(from: DateComponents(
            year: presentation.year, month: presentation.month, day: marker.day, hour: 12
        )) {
            let formatter = PresentationLocale.dateFormatter(template: "d MMMM yyyy", calendar: calendar)
            formatter.timeZone = calendar.timeZone
            dateText = formatter.string(from: date)
        } else {
            dateText = "\(marker.day).\(presentation.month).\(presentation.year)"
        }
        return "\(dateText), \(String(localized: "\(marker.count) списаний"))"
    }
}

/// Visual geometry only. Neither date positions nor underlying occurrence counts change.
struct MonthScheduleRailLayout {
    struct Marker: Identifiable {
        let day: Int
        let count: Int
        let frame: CGRect

        var id: Int { day }
    }

    struct Label: Identifiable {
        let day: Int
        let x: CGFloat
        let width: CGFloat

        var id: Int { day }
        var leading: CGFloat { x - width / 2 }
        var trailing: CGFloat { x + width / 2 }
    }

    let width: CGFloat
    let daysInMonth: Int
    let markers: [Marker]
    let labels: [Label]
    let todayFrame: CGRect?
    let showsToday: Bool
    let isDrawable: Bool

    // Reserve half of the full-size marker at either endpoint, including when
    // dense dates require a narrower marker. All dates share this coordinate space.
    private static let endpointInset: CGFloat = 2.5
    private static let markerGap: CGFloat = 2
    private static let labelGap: CGFloat = 6
    private static let markerMaxHeight: CGFloat = 20
    private static let todayGap: CGFloat = 4
    private static let todayHeight: CGFloat = 10
    private static let todayWidth: CGFloat = 1.5
    private static let labelBandGap: CGFloat = 4

    var axisWidth: CGFloat { max(0, width - 2 * Self.endpointInset) }
    var axisY: CGFloat { Self.markerMaxHeight }
    var labelTop: CGFloat { axisY + Self.todayGap + Self.todayHeight + Self.labelBandGap }

    func x(for day: Int) -> CGFloat {
        Self.position(for: day, daysInMonth: daysInMonth, width: width)
    }

    static func make(
        presentation: MonthSchedulePresentation,
        width: CGFloat,
        labelWidths: [Int: CGFloat]
    ) -> Self {
        let width = max(0, width)
        let days = max(1, presentation.daysInMonth)
        let counts = Dictionary(grouping: presentation.occurrences.map(\.day), by: { $0 })
            .mapValues(\.count)
        let occupied = counts.keys.filter { (1...days).contains($0) }.sorted()
        let positions = occupied.map { position(for: $0, daysInMonth: days, width: width) }
        let smallestSpacing = zip(positions, positions.dropFirst()).map { $1 - $0 }.min()
        let markerWidth = min(5, max(0, (smallestSpacing ?? 7) - markerGap))
        let axisY = markerMaxHeight
        let markers = zip(occupied, positions).map { day, x in
            let count = counts[day, default: 0]
            let height: CGFloat = count == 1 ? markerWidth : count == 2 ? 10 : markerMaxHeight
            let y = count == 1 ? axisY - height / 2 : axisY - height
            return Marker(day: day, count: count,
                          frame: CGRect(x: x - markerWidth / 2, y: y, width: markerWidth, height: height))
        }

        let showsToday = (1...days).contains(presentation.todayDay)
        let todayFrame = showsToday ? CGRect(
            x: position(for: presentation.todayDay, daysInMonth: days, width: width) - todayWidth / 2,
            y: axisY + todayGap, width: todayWidth, height: todayHeight
        ) : nil

        let candidates = occupied.isEmpty ? (days == 1 ? [1] : [1, days]) : occupied
        let labels = selectLabels(candidates, daysInMonth: days, width: width, labelWidths: labelWidths)
        let isDrawable = width >= 2 * endpointInset && markerWidth >= 1 && !labels.isEmpty
        return Self(width: width, daysInMonth: days, markers: markers, labels: labels,
                    todayFrame: todayFrame, showsToday: showsToday, isDrawable: isDrawable)
    }

    private static func position(for day: Int, daysInMonth: Int, width: CGFloat) -> CGFloat {
        let inset = min(endpointInset, width / 2)
        guard daysInMonth > 1 else { return width / 2 }
        return inset + CGFloat(day - 1) / CGFloat(daysInMonth - 1) * (width - 2 * inset)
    }

    private static func selectLabels(
        _ days: [Int], daysInMonth: Int, width: CGFloat, labelWidths: [Int: CGFloat]
    ) -> [Label] {
        guard let first = days.first, let last = days.last else { return [] }
        let priority = first == last ? [first] : [first, last] + Array(days.dropFirst().dropLast())
        var selected: [Label] = []
        for day in priority {
            guard let labelWidth = labelWidths[day], labelWidth > 0, labelWidth <= width else {
                if day == first { return [] }
                continue
            }
            let markerX = position(for: day, daysInMonth: daysInMonth, width: width)
            let labelX = min(width - labelWidth / 2, max(labelWidth / 2, markerX))
            let candidate = Label(day: day, x: labelX, width: labelWidth)
            if selected.allSatisfy({ candidate.trailing + labelGap <= $0.leading
                || $0.trailing + labelGap <= candidate.leading }) {
                selected.append(candidate)
            }
        }
        return selected.sorted { $0.day < $1.day }
    }
}
