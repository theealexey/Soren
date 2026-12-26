import SwiftUI
import UIKit

struct CalendarAgendaView: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let occurrences: [CalendarScheduleOccurrence]
    let availableWidth: CGFloat
    let openItem: (RecurringItem) -> Void

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(occurrences.indices, id: \.self) { index in
                let occurrence = occurrences[index]
                Button { openItem(occurrence.item) } label: {
                    CalendarAgendaRow(occurrence: occurrence, amountWidth: availableWidth - 2 * 14)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                if index < occurrences.count - 1 {
                    Rectangle()
                        .fill(SoftClubColor.subtleSeparator)
                        .frame(height: contrast == .increased ? 1 : 0.5)
                        .padding(.leading, 66)
                }
            }
        }
        .background(SoftClubColor.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(SoftClubColor.subtleBorder, lineWidth: 1)
            }
        }
    }
}

struct CalendarAgendaRowMetrics: DynamicProperty {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) var titleSize = 16.0
    @ScaledMetric(relativeTo: .subheadline) var metadataSize = 13.0
    @ScaledMetric(relativeTo: .headline) var amountSize = 16.0

    var ordinaryHeight: CGFloat {
        let labels = ceil(UIFont.systemFont(ofSize: titleSize, weight: .semibold).lineHeight) + 4
            + ceil(UIFont.systemFont(ofSize: metadataSize).lineHeight)
        let amount = ceil(UIFont.monospacedDigitSystemFont(ofSize: amountSize, weight: .semibold).lineHeight)
        let content = dynamicTypeSize.isAccessibilitySize
            ? 40 + labels + amount + 2 * Spacing.xs
            : max(40, labels, amount)
        return max(56, content + 2 * Spacing.xs)
    }
}

private struct CalendarAgendaRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var metrics = CalendarAgendaRowMetrics()
    let occurrence: CalendarScheduleOccurrence
    let amountWidth: CGFloat

    init(occurrence: CalendarScheduleOccurrence, amountWidth: CGFloat) {
        self.occurrence = occurrence
        self.amountWidth = amountWidth
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: Spacing.sm) {
                    icon
                    labels.fixedSize()
                    Spacer(minLength: 0)
                    amount(size: metrics.amountSize)
                }
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if dynamicTypeSize.isAccessibilitySize {
                    icon
                    labels
                } else {
                    HStack(alignment: .top, spacing: Spacing.sm) {
                        icon
                        labels
                    }
                }
                if let amountText {
                    CalendarFittedAmount(value: amountText, requestedSize: metrics.amountSize,
                                         standardSize: 16, availableWidth: amountWidth)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, Spacing.xs)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    private var icon: some View {
        Group {
            if let provider = occurrence.item.providerTemplate {
                ProviderIcon(provider: provider, size: .medium)
            } else {
                ProviderIcon(category: occurrence.item.category, size: .medium)
            }
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(occurrence.item.title)
                .font(.system(size: metrics.titleSize, weight: .semibold))
                .foregroundStyle(SoftClubColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(CalendarPresentation.metadata(for: occurrence))
                .font(.system(size: metrics.metadataSize, weight: .regular))
                .foregroundStyle(SoftClubColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var amountText: String? {
        occurrence.money.map { AmountLabel($0.amount, currency: $0.currencyCode).formattedAmount }
    }

    @ViewBuilder private func amount(size: CGFloat) -> some View {
        if let amountText {
            CalendarAmountText(value: amountText, size: size)
        }
    }
}

extension CalendarTextFit {
    static func amountSize(for text: String, requested: CGFloat, standard: CGFloat, width: CGFloat) -> CGFloat? {
        largestSize(requested: requested, minimum: min(requested, standard), width: width) { size in
            Self.width(of: text, font: .monospacedDigitSystemFont(ofSize: size, weight: .semibold))
        }
    }
}

private struct CalendarAmountText: View {
    let value: String
    let size: CGFloat

    var body: some View {
        Text(verbatim: value)
            .font(.system(size: size, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(SoftClubColor.textPrimary)
            .fixedSize()
    }
}

private struct CalendarFittedAmount: View {
    let value: String
    let requestedSize: CGFloat
    let standardSize: CGFloat
    let availableWidth: CGFloat

    var body: some View {
        if let size = CalendarTextFit.amountSize(for: value, requested: requestedSize,
                                                 standard: standardSize, width: availableWidth) {
            CalendarAmountText(value: value, size: size)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            ScrollView(.horizontal) {
                CalendarAmountText(value: value, size: min(requestedSize, standardSize))
            }
            .defaultScrollAnchor(.trailing)
        }
    }
}

struct CalendarMonthSummary: View {
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = 13.0
    @ScaledMetric(relativeTo: .headline) private var amountSize = 20.0
    let aggregation: RecurringSpendAggregationResult?
    let hasEvents: Bool
    let availableWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    title.fixedSize()
                    Spacer(minLength: 12)
                    total(size: amountSize)
                }
                VStack(alignment: .leading, spacing: Spacing.xxxs) {
                    title.fixedSize(horizontal: false, vertical: true)
                    if let amountText {
                        CalendarFittedAmount(value: amountText, requestedSize: amountSize,
                                             standardSize: 20, availableWidth: availableWidth)
                    } else {
                        total(size: amountSize).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            if let aggregation { explanation(aggregation) }
            if !hasEvents {
                Text(String(localized: "calendar.emptyMonth"))
                    .font(.system(size: labelSize, weight: .regular))
                    .foregroundStyle(SoftClubColor.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: some View {
        Text(String(localized: "Итого за месяц"))
            .font(.system(size: labelSize, weight: .medium))
            .foregroundStyle(SoftClubColor.textSecondary)
    }

    private var amountText: String? {
        aggregation?.total.map { AmountLabel($0.amount, currency: $0.currencyCode).formattedAmount }
    }

    @ViewBuilder private func total(size: CGFloat) -> some View {
        if let amountText {
            CalendarAmountText(value: amountText, size: size)
        } else {
            Text("—").foregroundStyle(SoftClubColor.textSecondary)
        }
    }

    @ViewBuilder private func explanation(_ aggregation: RecurringSpendAggregationResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            switch aggregation {
            case let .complete(_, metadata):
                staleRate(metadata)
            case let .partial(_, missingCodes, metadata):
                Text(String(localized: "Нет курсов для \(missingCodes.joined(separator: ", "))"))
                staleRate(metadata)
            case let .unavailable(_, missingCodes, _, metadata):
                Text(String(localized: "Курсы валют недоступны"))
                if !missingCodes.isEmpty {
                    Text(String(localized: "Нет курсов для \(missingCodes.joined(separator: ", "))"))
                }
                staleRate(metadata)
            }
        }
        .font(.system(size: labelSize, weight: .regular))
        .foregroundStyle(SoftClubColor.textSecondary)
    }

    @ViewBuilder private func staleRate(_ metadata: SpendAggregationRateMetadata?) -> some View {
        if let metadata, case .stale = metadata.freshness {
            Text(String(localized: "По сохранённому курсу"))
        }
    }
}
