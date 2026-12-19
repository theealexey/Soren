import SwiftUI
import UIKit

struct UpcomingChargesSectionView: View {
    @ScaledMetric(relativeTo: .title3) private var sectionTitleSize: CGFloat = 20

    let presentation: UpcomingChargesPresentation
    let contentWidth: CGFloat
    let onSelectItem: (RecurringItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Ближайшие списания"))
                .font(.system(size: sectionTitleSize, weight: .semibold))
                .foregroundStyle(SoftClubColor.textPrimary)
                .accessibilityAddTraits(.isHeader)

            rows
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            if presentation.rows.isEmpty {
                Text(String(localized: "Нет ближайших списаний"))
                    .font(.subheadline)
                    .foregroundStyle(SoftClubColor.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
                    .padding(.horizontal, 16)
            } else {
                ForEach(Array(presentation.rows.enumerated()), id: \.element.id) { index, row in
                    Button {
                        onSelectItem(row.item)
                    } label: {
                        UpcomingChargeRow(presentation: row, contentWidth: contentWidth)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < presentation.rows.count - 1 {
                        Rectangle()
                            .fill(SoftClubColor.subtleSeparator)
                            .frame(height: 0.5)
                            .padding(.leading, 68)
                            .padding(.trailing, 16)
                    }
                }
            }
        }
        .modifier(OverviewSurface(role: .upcoming))
    }
}

private struct UpcomingChargeRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var dateSize: CGFloat = 15
    @ScaledMetric(relativeTo: .body) private var amountSize: CGFloat = 17

    let presentation: UpcomingChargePresentation
    let contentWidth: CGFloat

    private var amountFont: UIFont {
        .monospacedDigitSystemFont(ofSize: amountSize, weight: .medium)
    }

    private var horizontalIdentityWidth: CGFloat {
        contentWidth - ProviderIcon.Size.medium.frame - 2 * Spacing.sm
            - RecurringCostAmount.width(of: presentation.amount, font: amountFont)
    }

    private var minimumIdentityWidth: CGFloat {
        max(
            widestWord(in: presentation.providerName, font: .systemFont(ofSize: titleSize, weight: .medium)),
            widestWord(in: presentation.chargeDate, font: .systemFont(ofSize: dateSize))
        )
    }

    private func widestWord(in text: String, font: UIFont) -> CGFloat {
        var width: CGFloat = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .localized]) { word, _, _, _ in
            guard let word else { return }
            width = max(width, ceil((word as NSString).size(withAttributes: [.font: font]).width))
        }
        return width
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize || horizontalIdentityWidth < minimumIdentityWidth || horizontalIdentityWidth <= 0 {
                accessibilityLayout
            } else {
                normalLayout
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
    }

    private var normalLayout: some View {
        HStack(alignment: .center, spacing: 12) {
            artwork
            providerIdentity
                .frame(width: horizontalIdentityWidth, alignment: .leading)
            amount(fittingWidth: nil)
        }
    }

    private var accessibilityLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                artwork
                providerIdentity
            }

            amount(fittingWidth: contentWidth)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let provider = presentation.item.providerTemplate {
            ProviderIcon(provider: provider, size: .medium)
                .environment(
                    \.colorScheme,
                    presentation.item.providerID == "github_copilot" ? .light : colorScheme
                )
        } else {
            ProviderIcon(category: presentation.item.category, size: .medium)
        }
    }

    private var providerIdentity: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: presentation.providerName)
                .font(.system(size: titleSize, weight: .medium))
                .foregroundStyle(SoftClubColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: presentation.chargeDate)
                .font(.system(size: dateSize))
                .foregroundStyle(SoftClubColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func amount(fittingWidth: CGFloat?) -> some View {
        RecurringCostAmount(value: presentation.amount, font: amountFont, fittingWidth: fittingWidth)
            .foregroundStyle(SoftClubColor.textPrimary)
    }
}
