import SwiftUI

/// Opt-in formatting for normalized equivalents only. Stored and scheduled amounts keep their existing policy.
enum NormalizedMoneyFormatter {
    static func string(amount: Decimal, currencyCode: String,
                       locale: Locale = PresentationLocale.current,
                       style: NumberFormatter.Style = .currency) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale.language.languageCode?.identifier == "ru" ? Locale(identifier: "ru") : locale
        formatter.numberStyle = style
        formatter.currencyCode = currencyCode
        let places = SupportedCurrency.all.first { $0.code == currencyCode }?.decimalPlaces
            ?? formatter.maximumFractionDigits
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = places
        formatter.roundingMode = .halfUp
        var source = amount
        var rounded = Decimal.zero
        NSDecimalRound(&rounded, &source, places, .plain)
        return formatter.string(from: rounded as NSDecimalNumber)
            ?? String(localized: "normalization.unavailable")
    }
}

// MARK: - Amount Label

/// Formatted currency display with consistent styling.
/// Single source of truth for how money values appear in the app.
///
/// Usage:
/// ```swift
/// AmountLabel(1247.99, currency: "RUB", size: .hero)
/// AmountLabel(12.99, currency: "USD", size: .medium, cycle: .monthly)
/// ```
struct AmountLabel: View {
    let amount: Decimal
    let currencyCode: String
    let size: Size
    let cycle: CycleLabel?
    let tint: Color?
    let cycleTint: Color?
    let normalized: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var detailAmountSize = 34.0
    @ScaledMetric(relativeTo: .subheadline) private var detailPeriodSize = 17.0
    @ScaledMetric(relativeTo: .caption) private var tierAmountSize = 16.0
    @ScaledMetric(relativeTo: .caption2) private var tierPeriodSize = 13.0

    init(
        _ amount: Decimal,
        currency currencyCode: String = "RUB",
        size: Size = .medium,
        cycle: CycleLabel? = nil,
        tint: Color? = nil,
        normalized: Bool = false,
        cycleTint: Color? = nil
    ) {
        self.amount = amount
        self.currencyCode = currencyCode
        self.size = size
        self.cycle = cycle
        self.tint = tint
        self.cycleTint = cycleTint
        self.normalized = normalized
    }

    var body: some View {
        Group {
            switch size {
            case .detailHero:
                adaptiveAmount(amountSize: detailAmountSize, periodSize: detailPeriodSize, alignment: .center)
            case .tier:
                adaptiveAmount(amountSize: tierAmountSize, periodSize: tierPeriodSize, alignment: .leading)
            default:
                compactAmount
            }
        }
        .accessibilityLabel(accessibilityLabel)
    }

    private var compactAmount: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xxxs) {
            amountText(font: size.font)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .allowsTightening(true)

            periodText(font: size.cycleFont)
        }
    }

    private func adaptiveAmount(amountSize: CGFloat, periodSize: CGFloat, alignment: HorizontalAlignment) -> some View {
        let value = amountText(font: .system(size: amountSize, design: .monospaced)).fixedSize()
        let period = periodText(font: .system(size: periodSize, weight: .medium))
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.xxxs) {
                value
                period
            }
            .fixedSize()

            VStack(alignment: alignment, spacing: Spacing.xxxs) {
                value
                period.fixedSize()
            }

            VStack(alignment: alignment, spacing: Spacing.xxxs) {
                ScrollView(.horizontal) {
                    value
                }
                period
            }
        }
    }

    private func amountText(font: Font) -> some View {
        Text(formattedAmount)
            .font(font)
            .foregroundStyle(tint ?? ColorTokens.textPrimary)
            .contentTransition(.numericText(value: Double(truncating: amount as NSDecimalNumber)))
    }

    @ViewBuilder
    private func periodText(font: Font) -> some View {
        if let cycle {
            Text(cycle.label)
                .font(font)
                .foregroundStyle(cycleTint ?? ColorTokens.textTertiary)
                .accessibilityHidden(true)
        }
    }

    private var accessibilityLabel: String {
        let formatted = normalized ? NormalizedMoneyFormatter.string(amount: amount, currencyCode: currencyCode)
            : Self.formatter(for: currencyCode).string(from: amount as NSDecimalNumber) ?? "\(amount) \(currencyCode)"
        guard let cycle else { return formatted }
        return "\(formatted) \(cycle.accessibilityText)"
    }

    var formattedAmount: String {
        let formatted = normalized ? NormalizedMoneyFormatter.string(amount: amount, currencyCode: currencyCode)
            : Self.formatter(for: currencyCode).string(
            from: amount as NSDecimalNumber
        ) ?? "\(amount)"
        // NumberFormatter inserts a non-breaking space between value and
        // currency symbol for many locale/currency pairs (e.g. "0,99 $").
        // A narrow no-break space keeps the pair from wrapping while
        // tightening the visual gap.
        return formatted.replacingOccurrences(of: "\u{00A0}", with: "\u{202F}")
    }

    /// Formatter cache isolated to `@MainActor` — AmountLabel is a View
    /// (always on @MainActor), so cache access is never concurrent.
    @MainActor
    private static var formatterCache: [String: NumberFormatter] = [:]

    @MainActor
    private static func formatter(for currencyCode: String) -> NumberFormatter {
        if let cached = formatterCache[currencyCode] { return cached }
        let fmt = NumberFormatter()
        fmt.numberStyle = .currency
        fmt.currencyCode = currencyCode
        fmt.minimumFractionDigits = 0
        fmt.maximumFractionDigits = 2
        formatterCache[currencyCode] = fmt
        return fmt
    }
}

// MARK: - Size

extension AmountLabel {
    enum Size {
        /// 34pt — dashboard hero number.
        case hero
        /// 24pt — stat block, card amount.
        case large
        /// 17pt — list row, detail field.
        case medium
        /// 13pt — secondary amount, caption.
        case small
        case detailHero
        case tier

        var font: Font {
            switch self {
            case .hero: Typography.heroAmount
            case .large: Typography.amountLarge
            case .medium: Typography.amountMedium
            case .small: Typography.amountSmall
            case .detailHero: .system(size: 34, design: .monospaced)
            case .tier: .system(size: 16, design: .monospaced)
            }
        }

        fileprivate var cycleFont: Font {
            switch self {
            case .hero: Typography.body
            case .large: Typography.caption
            case .medium: Typography.caption
            case .small: Typography.footnote
            case .detailHero: .system(size: 17, weight: .medium)
            case .tier: .system(size: 13, weight: .medium)
            }
        }
    }
}

// MARK: - Cycle Label

extension AmountLabel {
    enum CycleLabel: Equatable {
        case monthly
        case yearly
        case weekly
        case custom(String)

        /// Short visual suffix: "/мес", "/год", etc.
        var label: String {
            switch self {
            case .monthly:          String(localized: "/мес")
            case .yearly:           String(localized: "/год")
            case .weekly:           String(localized: "/нед")
            case .custom(let text): "/\(text)"
            }
        }

        /// Spoken version for VoiceOver: "в месяц", "в год", etc.
        var accessibilityText: String {
            switch self {
            case .monthly:          String(localized: "в месяц")
            case .yearly:           String(localized: "в год")
            case .weekly:           String(localized: "в неделю")
            case .custom(let text): text
            }
        }
    }
}

// MARK: - Preview

#Preview {
    VStack(alignment: .leading, spacing: Spacing.md) {
        AmountLabel(71_247.99, currency: "RUB", size: .hero)
        AmountLabel(249.50, currency: "RUB", size: .large, cycle: .monthly)
        AmountLabel(12.99, currency: "USD", size: .medium, cycle: .monthly)
        AmountLabel(0.99, currency: "USD", size: .small, cycle: .weekly)
        AmountLabel(1499, currency: "RUB", size: .medium, cycle: .monthly, tint: ColorTokens.error)
    }
    .padding(Spacing.lg)
    .background(ColorTokens.background)
}
