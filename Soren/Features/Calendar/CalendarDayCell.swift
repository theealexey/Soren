import SwiftUI
import UIKit

enum CalendarTextFit {
    static func width(of text: String, font: UIFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    static func largestSize(
        requested: CGFloat, minimum: CGFloat, width: CGFloat,
        measuredWidth: (CGFloat) -> CGFloat
    ) -> CGFloat? {
        if measuredWidth(requested) <= width { return requested }
        guard measuredWidth(minimum) <= width else { return nil }
        var lower = minimum
        var upper = requested
        while upper - lower > 0.125 {
            let middle = (upper + lower) / 2
            if measuredWidth(middle) <= width { lower = middle } else { upper = middle }
        }
        return lower
    }

    static func dayLabels(locale: Locale) -> [String] {
        (1...31).map { $0.formatted(.number.grouping(.never).locale(locale)) }
    }

    static func gridSize(requested: CGFloat, labels: [String], weight: UIFont.Weight, column: CGFloat) -> CGFloat {
        largestSize(requested: requested, minimum: 1, width: column - Spacing.xxs) { size in
            let font = UIFont.systemFont(ofSize: size, weight: weight)
            return labels.map { width(of: $0, font: font) }.max() ?? 0
        } ?? requested
    }
}

struct CalendarDayCell: View {
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .caption2) private var counterSize = 10.0

    let presentation: CalendarDayPresentation
    let calendar: Calendar
    let columnWidth: CGFloat
    let numberSize: CGFloat
    let select: () -> Void

    var body: some View {
        if presentation.isInteractive {
            Button(action: select) { content }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(presentation.accessibilityLabel(calendar: calendar))
                .accessibilityAddTraits(presentation.isSelected ? .isSelected : [])
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(presentation.accessibilityLabel(calendar: calendar))
        }
    }

    private var circleSize: CGFloat { min(columnWidth - Spacing.xxs, max(32, numberSize * 2)) }
    private var markerHeight: CGFloat { max(14, ceil(counterSize * 1.25)) }

    private var content: some View {
        VStack(spacing: Spacing.xxxs) {
            Text(calendar.component(.day, from: presentation.day.date).formatted(.number.grouping(.never).locale(locale)))
                .font(.system(size: numberSize, weight: presentation.isSelected ? .semibold : .regular))
                .foregroundStyle(
                    presentation.isSelected ? ColorTokens.onFilledControl :
                        (presentation.isInteractive ? SoftClubColor.textPrimary : ColorTokens.componentSecondary)
                )
                .fixedSize()
                .frame(width: circleSize, height: circleSize)
                .background(presentation.isSelected ? ColorTokens.filledControl : .clear, in: Circle())

            Capsule()
                .fill(presentation.isToday ? SoftClubColor.signatureRed : .clear)
                .frame(width: 10, height: 2)

            marker
                .frame(width: columnWidth - Spacing.xxs, height: markerHeight)
                .accessibilityHidden(true)
        }
        .frame(width: columnWidth, height: max(58, circleSize + markerHeight + 10))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var marker: some View {
        let options = presentation.markerOptions
        if options.isEmpty {
            Color.clear
        } else {
            ViewThatFits(in: .horizontal) {
                ForEach(options, id: \.self) { option in
                    if option == .activity {
                        // This symbol only signals presence. The day label and agenda retain exact counts.
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(SoftClubColor.textPrimary)
                            .frame(width: 14, height: 14)
                    } else {
                        markerContent(option).fixedSize()
                    }
                }
            }
        }
    }

    private func markerContent(_ option: CalendarMarkerOption) -> some View {
        HStack(spacing: Spacing.xxxs) {
            if option.markCount > 0 {
                HStack(spacing: -Spacing.xxs) {
                    ForEach(Array(presentation.occurrences.prefix(option.markCount).enumerated()), id: \.offset) { index, occurrence in
                        CalendarProviderMark(occurrence: occurrence)
                            .zIndex(-Double(index))
                    }
                }
            }
            if let label = option.counter {
                Text(verbatim: label)
                    .font(.system(size: counterSize, weight: .semibold))
                    .foregroundStyle(SoftClubColor.textPrimary)
                    .fixedSize()
            }
        }
    }

}

private struct CalendarProviderMark: View {
    let occurrence: CalendarScheduleOccurrence

    var body: some View {
        Group {
            if let provider = occurrence.item.providerTemplate {
                ProviderIcon(provider: provider, size: .micro)
            } else {
                ProviderIcon(category: occurrence.item.category, size: .micro)
            }
        }
        .frame(width: 14, height: 14)
        .clipShape(RoundedRectangle(cornerRadius: Spacing.xxs, style: .continuous))
        .overlay {
            if occurrence.money == nil {
                RoundedRectangle(cornerRadius: Spacing.xxs, style: .continuous)
                    .strokeBorder(SoftClubColor.textSecondary, lineWidth: 1)
            }
        }
        .accessibilityHidden(true)
    }
}
