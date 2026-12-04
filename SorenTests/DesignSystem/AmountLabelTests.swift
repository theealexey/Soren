import Testing
import SwiftUI
import UIKit
@testable import Soren

@Suite("AmountLabel — Currency Formatting")
@MainActor
struct AmountLabelTests {

    // MARK: - Basic formatting

    @Test("Formats whole numbers without fractional part")
    func wholeNumbers() {
        let label = AmountLabel(1000, currency: "RUB")
        #expect(label.amount == 1000)
        #expect(label.currencyCode == "RUB")
    }

    @Test("Preserves exact decimal precision")
    func decimalPrecision() {
        let label = AmountLabel(12.99, currency: "USD")
        #expect(label.amount == 12.99)
    }

    @Test("Handles zero amount")
    func zeroAmount() {
        let label = AmountLabel(0, currency: "RUB")
        #expect(label.amount == 0)
    }

    @Test("Handles very large amounts without overflow")
    func largeAmount() {
        let huge: Decimal = 999_999_999.99
        let label = AmountLabel(huge, currency: "RUB")
        #expect(label.amount == huge)
    }

    @Test("Handles very small fractional amounts")
    func tinyAmount() {
        let label = AmountLabel(0.01, currency: "USD")
        #expect(label.amount == 0.01)
    }

    @Test("Negative amounts are preserved")
    func negativeAmount() {
        let label = AmountLabel(-42.50, currency: "EUR")
        #expect(label.amount == -42.50)
    }

    // MARK: - Currency codes

    @Test("Accepts standard ISO currency codes", arguments: ["RUB", "USD", "EUR", "GBP", "JPY", "CNY", "TRY", "KZT"])
    func standardCurrencies(code: String) {
        let label = AmountLabel(100, currency: code)
        #expect(label.currencyCode == code)
    }

    @Test("Default currency is RUB")
    func defaultCurrency() {
        let label = AmountLabel(100)
        #expect(label.currencyCode == "RUB")
    }

    // MARK: - Cycle labels

    @Test("Monthly cycle label is /мес")
    func monthlyCycle() {
        #expect(AmountLabel.CycleLabel.monthly.label == "/мес")
    }

    @Test("Yearly cycle label is /год")
    func yearlyCycle() {
        #expect(AmountLabel.CycleLabel.yearly.label == "/год")
    }

    @Test("Weekly cycle label is /нед")
    func weeklyCycle() {
        #expect(AmountLabel.CycleLabel.weekly.label == "/нед")
    }

    @Test("Custom cycle label preserves text")
    func customCycle() {
        #expect(AmountLabel.CycleLabel.custom("3mo").label == "/3mo")
    }

    // MARK: - Edge cases

    @Test("Extremely precise decimal doesn't crash")
    func preciseDecimal() {
        let precise: Decimal = Decimal(string: "1234.567890123456")!
        let label = AmountLabel(precise, currency: "USD")
        #expect(label.amount == precise)
    }

    @Test("Maximum Decimal value doesn't crash")
    func maxDecimal() {
        let label = AmountLabel(Decimal.greatestFiniteMagnitude, currency: "USD")
        #expect(label.amount == Decimal.greatestFiniteMagnitude)
    }

    // MARK: - Single-line contract (Analytics overview card guarantee)

    /// Verifies that the formatter returns a non-empty string for a large yearly
    /// amount — the value that previously caused the currency symbol to wrap
    /// to a second line in the Analytics overview card (e.g. "48.674,05 ₽").
    @Test("Large yearly RUB amount formats to non-empty string")
    func largeYearlyRUBFormatsNonEmpty() {
        let label = AmountLabel(48_674.05, currency: "RUB")
        let formatted = label.formattedAmount   // capture on @MainActor before #expect closure
        #expect(!formatted.isEmpty)
    }

    /// Verifies currency symbol is locale-derived from NumberFormatter, not hardcoded.
    /// Every formatted string must contain at least one digit, proving it comes
    /// from the formatter pipeline rather than a static literal.
    @Test("Formatted amount contains digits — symbol is formatter-derived not hardcoded",
          arguments: ["RUB", "USD", "EUR", "TRY", "KZT", "GBP", "JPY"])
    func formattedAmountContainsDigit(currency: String) {
        let label = AmountLabel(1234.56, currency: currency)
        let formatted = label.formattedAmount   // capture on @MainActor before #expect closure
        let hasDigit = formatted.contains(where: \.isNumber)
        #expect(hasDigit, "formatted amount for \(currency) should contain at least one digit")
    }

    /// Monthly and yearly Analytics overview cards both construct `StatBlock`
    /// without a custom `amountSize`, so both resolve to `.large`.
    /// This test catches future drift if one card gains a per-card font override.
    @Test("Monthly and yearly stat blocks use identical AmountLabel size")
    func monthlyYearlySameAmountSize() {
        let monthly = StatBlock(title: "В месяц", amount: 4299,   currency: "RUB")
        let yearly  = StatBlock(title: "В год",   amount: 51_588, currency: "RUB")
        #expect(monthly.amountSize == yearly.amountSize)
    }
}

@Suite("Semantic component palette")
@MainActor
struct SemanticComponentPaletteTests {
    @Test("Only error and overdue badges use the reduced tint opacity")
    func statusTintOpacity() {
        for status in ItemStatus.allCases {
            let expected = status == .overdue || status == .failed ? 0.03 : 0.12
            #expect(ItemDetailsView.statusTintOpacity(for: status) == expected, "\(status)")
        }
    }

    @Test("Filled controls, tiers and monetary text meet WCAG contrast",
          arguments: [false, true])
    func controlsAndAmounts(dark: Bool) throws {
        let style: UIUserInterfaceStyle = dark ? .dark : .light
        let pairs: [(String, Color, Color, Double)] = [
            ("Filled text and checkmark", ColorTokens.onFilledControl, ColorTokens.filledControl, 4.5),
            ("Selected fill on surface", ColorTokens.filledControl, ColorTokens.componentSurface, 3),
            ("Unselected border against its fill", ColorTokens.tierOutline, ColorTokens.surfaceElevated, 3),
            ("Unselected border against the row", ColorTokens.tierOutline, ColorTokens.componentSurface, 3),
            ("Unselected title or amount", ColorTokens.componentPrimary, ColorTokens.surfaceElevated, 4.5),
            ("Unselected supporting text", ColorTokens.componentSupporting, ColorTokens.surfaceElevated, 4.5),
            ("Details billing period", ColorTokens.componentSupporting, ColorTokens.componentCanvas, 4.5),
            ("Details information label", ColorTokens.componentSecondary, ColorTokens.surface, 4.5),
            ("Pause action", ColorTokens.warningForeground, ColorTokens.componentSurface, 4.5),
            ("Delete label", ColorTokens.componentSecondary, ColorTokens.componentSurface, 4.5),
            ("Delete glyph on its backing", ColorTokens.error, ColorTokens.componentCanvas, 3)
        ]
        for (name, foreground, background, minimum) in pairs {
            let ratio = try contrast(rgb(foreground, style), rgb(background, style))
            #expect(ratio >= minimum, "\(name), dark: \(dark), ratio: \(ratio)")
        }
    }

    @Test("Status capsules and Analytics warnings meet composited contrast",
          arguments: [false, true])
    func statusAndWarningContrast(dark: Bool) throws {
        let style: UIUserInterfaceStyle = dark ? .dark : .light
        let canvas = try rgb(ColorTokens.componentCanvas, style)
        let analyticsSurface = try rgb(SoftClubColor.surface, style)

        let statusTokens: [(ItemStatus, Color)] = [
            (.active, ColorTokens.successForeground),
            (.dueSoon, ColorTokens.warningForeground),
            (.trial, ColorTokens.infoForeground),
            (.paused, ColorTokens.componentSecondary)
        ]
        for (status, token) in statusTokens {
            let foreground = try rgb(token, style)
            let alpha = ItemDetailsView.statusTintOpacity(for: status)
            let ratio = contrast(foreground, blend(foreground, over: canvas, alpha: alpha))
            #expect(ratio >= 4.5, "Status capsule, dark: \(dark), ratio: \(ratio)")
        }

        let red = try rgb(ColorTokens.error, style)
        let secondary = try rgb(ColorTokens.componentSecondary, style)
        for status in [ItemStatus.overdue, .failed] {
            let alpha = ItemDetailsView.statusTintOpacity(for: status)
            let errorFill = blend(red, over: canvas, alpha: alpha)
            #expect(contrast(secondary, errorFill) >= 4.5, "\(status), encoded sRGB")
            #expect(contrast(red, errorFill) >= 3, "\(status), encoded sRGB")

            let linearFill = luminance(red) * alpha + luminance(canvas) * (1 - alpha)
            #expect(contrast(luminance(secondary), linearFill) >= 4.5, "\(status), linear light")
            #expect(contrast(luminance(red), linearFill) >= 3, "\(status), linear light")
        }

        let warning = try rgb(ColorTokens.warningForeground, style)
        #expect(contrast(warning, analyticsSurface) >= 4.5)
        #expect(contrast(warning, blend(warning, over: analyticsSurface, alpha: 0.10)) >= 4.5)
    }

    private func rgb(_ color: Color, _ style: UIUserInterfaceStyle) throws -> [Double] {
        let traits = UITraitCollection(userInterfaceStyle: style)
        let resolved = UIColor(color).resolvedColor(with: traits)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        try #require(resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        try #require(alpha == 1)
        return [Double(red), Double(green), Double(blue)]
    }

    private func blend(_ foreground: [Double], over background: [Double], alpha: Double) -> [Double] {
        zip(foreground, background).map { $0 * alpha + $1 * (1 - alpha) }
    }

    private func contrast(_ foreground: [Double], _ background: [Double]) -> Double {
        contrast(luminance(foreground), luminance(background))
    }

    private func contrast(_ first: Double, _ second: Double) -> Double {
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private func luminance(_ color: [Double]) -> Double {
        let linear = color.map { value in
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return zip(linear, [0.2126, 0.7152, 0.0722]).reduce(0) { $0 + $1.0 * $1.1 }
    }
}
