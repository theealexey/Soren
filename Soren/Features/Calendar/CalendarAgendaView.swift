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
                        .padding(.leading, 62)
                }
            }
        }
        .background(SoftClubColor.elevatedSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(SoftClubColor.subtleBorder, lineWidth: 1)
            }
        }
    }
}

private struct CalendarAgendaRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var titleSize = 16.0
    @ScaledMetric(relativeTo: .subheadline) private var metadataSize = 13.0
    @ScaledMetric(relativeTo: .headline) private var amountSize = 16.0
    let occurrence: CalendarScheduleOccurrence
    let amountWidth: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: Spacing.sm) {
                    icon
                    labels.fixedSize()
                    Spacer(minLength: 0)
                    amount(size: amountSize)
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
                    let size = CalendarTextFit.amountSize(for: amountText, requested: amountSize,
                                                          standard: 16, width: amountWidth)
                    amount(size: size ?? 16).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 68)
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
        .scaleEffect(0.9)
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(occurrence.item.title)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(SoftClubColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(CalendarPresentation.metadata(for: occurrence))
                .font(.system(size: metadataSize, weight: .regular))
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

struct CalendarMonthSummary: View {
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = 13.0
    @ScaledMetric(relativeTo: .headline) private var amountSize = 17.0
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
                    let size = amountText.flatMap {
                        CalendarTextFit.amountSize(for: $0, requested: amountSize, standard: 17, width: availableWidth)
                    }
                    total(size: size ?? 17).frame(maxWidth: .infinity, alignment: .trailing)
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
