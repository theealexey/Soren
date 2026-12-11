import SwiftUI

// MARK: - Tier Chip View

enum TierChipPricingPresentation: Equatable {
    case verified(money: Money, billingCycle: BillingCycle)
    case requiresReview
    case manualEntry
    case userModified
}

/// Compact card for selecting a plan tier in the Add Subscription flow.
/// Shows tier name, formatted price with billing cycle, and optional features line.
///
/// Usage:
/// ```swift
/// TierChipView(tier: tier, pricingPresentation: .manualEntry, isSelected: true)
/// ```
struct TierChipView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var titleSize = 15.0

    let tier: PlanTier
    let pricingPresentation: TierChipPricingPresentation
    let isSelected: Bool
    var fillsRowHeight = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            HStack(spacing: Spacing.xxs) {
                Text(localized(tier.name))
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(primaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(ColorTokens.onFilledControl)
                    .frame(width: Spacing.sm)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }

            switch pricingPresentation {
            case .verified(let money, let billingCycle):
                AmountLabel(
                    money.amount,
                    currency: money.currencyCode,
                    size: .tier,
                    cycle: cycleLabel(for: billingCycle),
                    tint: primaryForeground,
                    cycleTint: supportingForeground
                )

            case .requiresReview:
                Text(String(localized: "Проверьте цену"))
                    .font(Typography.caption)
                    .italic()
                    .foregroundStyle(supportingForeground)

            case .manualEntry:
                Text(String(localized: "Введите цену"))
                    .font(Typography.caption)
                    .italic()
                    .foregroundStyle(supportingForeground)

            case .userModified:
                Text(String(localized: "Цена вручную"))
                    .font(Typography.caption)
                    .italic()
                    .foregroundStyle(supportingForeground)
            }

            if let features = tier.features {
                Text(localized(features))
                    .font(Typography.footnote)
                    .foregroundStyle(supportingForeground)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            }
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.xs)
        .frame(
            minWidth: 100,
            maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil,
            maxHeight: fillsRowHeight ? .infinity : nil,
            alignment: .topLeading
        )
        .background(
            isSelected ? ColorTokens.filledControl : ColorTokens.surfaceElevated,
            in: RoundedRectangle(cornerRadius: CornerRadius.medium)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.medium)
                .strokeBorder(
                    isSelected ? .clear : ColorTokens.tierOutline,
                    lineWidth: 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: CornerRadius.medium))
        .animation(MotionTokens.snappy, value: isSelected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var primaryForeground: Color {
        isSelected ? ColorTokens.onFilledControl : ColorTokens.componentPrimary
    }

    private var supportingForeground: Color {
        isSelected ? ColorTokens.onFilledControl : ColorTokens.componentSupporting
    }

    private func cycleLabel(for billingCycle: BillingCycle) -> AmountLabel.CycleLabel {
        switch billingCycle {
        case .monthly: .monthly
        case .annual: .yearly
        case .weekly: .weekly
        default: .custom(billingCycle.shortName)
        }
    }

    private func localized(_ value: String) -> String {
        String(localized: String.LocalizationValue(value))
    }
}

// MARK: - Preview

#Preview {
    let tiers: [PlanTier] = [
        .init(id: "standard_ads", name: "Standard с рекламой", referenceAmount: 7.99, billingCycle: .monthly, features: "1080p, 2 экрана"),
        .init(id: "standard", name: "Standard", referenceAmount: 15.49, billingCycle: .monthly, features: "1080p, 2 экрана, скачивание"),
        .init(id: "premium", name: "Premium", referenceAmount: 22.99, billingCycle: .monthly, features: "4K HDR, 4 экрана"),
    ]

    ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Spacing.sm) {
            TierChipView(tier: tiers[0], pricingPresentation: .manualEntry, isSelected: false)
            TierChipView(tier: tiers[1], pricingPresentation: .requiresReview, isSelected: true)
            TierChipView(tier: tiers[2], pricingPresentation: .manualEntry, isSelected: false)
        }
        .padding(.horizontal, Spacing.lg)
    }
    .padding(.vertical, Spacing.lg)
    .background(ColorTokens.background)
}
