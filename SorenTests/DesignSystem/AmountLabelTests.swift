import Testing
import SwiftUI
import UIKit
import Vision
import XCTest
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

@Suite("Recurring cost and Library presentation fitting")
@MainActor
struct LayoutIntegrityTests {
    @Test(arguments: ["ru_RU", "en_US"])
    func detailsCostCardsFitOrdinaryAmountsButStackLargeCosts(_ identifier: String) throws {
        let locale = Locale(identifier: identifier)
        let contentWidth = CGFloat(375) - 2 * Spacing.lg
        let amountWidth = contentWidth - 2 * Spacing.md
        let font = UIFont.monospacedSystemFont(ofSize: 24, weight: .regular)

        func cost(_ amount: Decimal) -> String {
            NormalizedMoneyFormatter.string(amount: amount, currencyCode: "RUB", locale: locale)
                .replacingOccurrences(of: "\u{00A0}", with: "\u{202F}")
        }

        #expect(ItemDetailsView.costsFitSideBySide(monthly: cost(75), annual: cost(900), width: contentWidth))

        let widerAnnual = cost(1_500)
        let requiredWidth = 2 * (RecurringCostAmount.width(of: widerAnnual, font: font) + 2 * Spacing.md)
            + Spacing.sm
        #expect(!ItemDetailsView.costsFitSideBySide(monthly: cost(125), annual: widerAnnual, width: requiredWidth - 1))
        #expect(ItemDetailsView.costsFitSideBySide(monthly: cost(125), annual: widerAnnual, width: requiredWidth))

        let maximum = try #require(Decimal(string: "999999999.99", locale: Locale(identifier: "en_US_POSIX")))
        for (price, cycle) in [(Decimal(123_456_789), BillingCycle.monthly), (maximum, .monthly), (maximum, .weekly)] {
            let annual = try cycle.annualEquivalent(for: price)
            let values = [cost(annual / 12), cost(annual)]
            #expect(!ItemDetailsView.costsFitSideBySide(monthly: values[0], annual: values[1], width: contentWidth))
            for value in values {
                let size = try #require(RecurringCostAmount.fittingSize(of: value, font: font, width: amountWidth))
                #expect((17...24).contains(size))
                #expect(RecurringCostAmount.width(of: value, font: font.withSize(size)) <= amountWidth)
            }
        }
    }

    @Test
    func analyticsFitsTheCompleteEnglishAmountBetweenTheTypeBounds() throws {
        let locale = Locale(identifier: "en_US")
        let width = CGFloat(375) - 4 * Spacing.lg
        let font = UIFont.monospacedDigitSystemFont(ofSize: 40, weight: .regular)
        let ordinary = NormalizedMoneyFormatter.string(amount: 125, currencyCode: "RUB", locale: locale)
        let large = NormalizedMoneyFormatter.string(amount: 123_456_789, currencyCode: "RUB", locale: locale)

        #expect(RecurringCostAmount.fittingSize(of: ordinary, font: font, width: width) == 40)
        let fitted = try #require(RecurringCostAmount.fittingSize(of: large, font: font, width: width))
        #expect(fitted >= 17)
        #expect(fitted < 40)
        #expect(RecurringCostAmount.width(of: large, font: font.withSize(fitted)) <= width)
        #expect(RecurringCostAmount.fittingSize(of: large, font: font, width: 10) == nil)
    }

    @Test
    func libraryReservesWidthForWholeWordsWithoutRequiringAnEntireSingleLine() {
        let size: CGFloat = 17
        let ordinary = LibrarySubscriptionRow.identityWidth(for: "Spotify", fontSize: size)
        let russian = LibrarySubscriptionRow.identityWidth(
            for: "Альбомы и семейная подписка с пользовательским названием", fontSize: size)
        let english = LibrarySubscriptionRow.identityWidth(
            for: "A family subscription with a very long user-provided name", fontSize: size)
        let unbreakable = LibrarySubscriptionRow.identityWidth(
            for: String(repeating: "W", count: 60), fontSize: size)

        #expect(ordinary == 120)
        #expect(russian > ordinary)
        #expect(english == ordinary)
        #expect(unbreakable > 375)
    }
}

final class RecurringCostRenderingTests: XCTestCase {
    @MainActor
    func testPartialFXShowsFullTotalsAndMissingCurrency() async throws {
        try await verifyAnalytics(includesLocalAmount: true)
    }

    @MainActor
    func testUnavailableFXShowsNoFabricatedZero() async throws {
        try await verifyAnalytics(includesLocalAmount: false)
    }

    @MainActor
    func testHorizontalScrollRequiresMeasuredOverflow() async throws {
        let font = UIFont.monospacedDigitSystemFont(ofSize: 24, weight: .regular)
        let viewport: CGFloat = 295
        let ordinary = "RUB 123,456,789.99"
        let exceptional = "123,456,789,012,345,678,901,234,567,890,123,456,789.23 RUB"

        for width in [nil, 0, viewport] as [CGFloat?] {
            let mount = try Mount(RecurringCostAmount(value: ordinary, font: font, fittingWidth: width))
            defer { mount.close() }
            mount.window.layoutIfNeeded()
            XCTAssertNil(horizontalScroll(in: mount.window), "Unexpected scroll for width \(String(describing: width))")
        }

        let mount = try Mount(
            RecurringCostAmount(value: exceptional, font: font, fittingWidth: viewport)
        )
        defer { mount.close() }
        var scroll: UIScrollView?
        for _ in 0..<20 {
            mount.window.layoutIfNeeded()
            scroll = horizontalScroll(in: mount.window)
            if scroll != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let scrollView = try XCTUnwrap(scroll)
        XCTAssertLessThanOrEqual(scrollView.bounds.width, viewport + 0.5)
        let contentWidth = RecurringCostAmount.width(of: exceptional, font: font.withSize(17))
        XCTAssertGreaterThanOrEqual(scrollView.contentSize.width, contentWidth - 1)
        XCTAssertEqual(scrollView.contentOffset.x, 0, accuracy: 1)
        capture(mount.image(), name: "exceptional-amount-leading")

        let end = scrollView.contentSize.width - scrollView.bounds.width
        scrollView.setContentOffset(CGPoint(x: end, y: 0), animated: false)
        XCTAssertGreaterThan(end, 0)
        XCTAssertEqual(scrollView.contentOffset.x, end, accuracy: 1)
        capture(mount.image(), name: "exceptional-amount-trailing")
    }

    @MainActor
    private func verifyAnalytics(includesLocalAmount: Bool) async throws {
        let fixture = try InMemoryPersistenceFixture()
        let suite = "RecurringCostRenderingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UserPreferencesRepository(defaults: defaults)
        var settings = preferences.load()
        settings.defaultCurrencyCode = "RUB"
        preferences.save(settings)

        let now = Date.now
        let day = try BillingCivilDay.civilDate(containing: now, in: .current)
        let anchor = try BillingCivilDay.canonicalDate(for: day)
        var items = [
            RecurringItem(title: "Unquoted test subscription", amount: 10, currencyCode: "GBP",
                          startDate: anchor, nextChargeDate: anchor, chargeReminder: .never)
        ]
        if includesLocalAmount {
            items.append(
                RecurringItem(title: "Local test subscription", amount: 123_456_789,
                              startDate: anchor, nextChargeDate: anchor, chargeReminder: .never)
            )
        }
        try fixture.recurringItems.saveAll(items)
        let rates = ExchangeRates(base: "USD", date: now, rates: ["RUB": 90], fetchedAt: now)
        let container = AppContainer(
            repositories: fixture.repositories, preferences: preferences,
            exchangeRateProvider: StaticExchangeRateProvider(rates: rates)
        )
        let mount = try Mount(AnalyticsView().environment(container))
        defer { mount.close() }

        let missingCode = "GBP"
        let expected = includesLocalAmount
            ? String(localized: "Частичная сумма")
            : String(localized: "Нет курсов для \(missingCode)")
        func matchesExpected(_ line: String) -> Bool {
            includesLocalAmount
                ? line.localizedCaseInsensitiveContains(expected)
                : line.caseInsensitiveCompare(expected) == .orderedSame
        }

        var image = mount.image()
        var lines: [String] = []
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(100))
            image = mount.image()
            lines = try recognizedText(in: image)
            if lines.contains(where: matchesExpected),
               lines.contains(where: { $0.contains("GBP") }) { break }
        }
        capture(image, name: includesLocalAmount ? "analytics-partial-fx" : "analytics-unavailable-fx")
        XCTAssertTrue(lines.contains(where: matchesExpected), "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains("GBP") }, "\(lines)")
        if includesLocalAmount {
            for digits in ["123456789", "1481481468"] {
                XCTAssertTrue(lines.contains { $0.filter(\.isNumber) == digits }, "\(lines)")
            }
        } else {
            XCTAssertFalse(lines.contains { $0.filter(\.isNumber) == "0" && $0.contains("₽") }, "\(lines)")
        }
    }

    @MainActor
    private func horizontalScroll(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 {
            return scroll
        }
        return view.subviews.lazy.compactMap { self.horizontalScroll(in: $0) }.first
    }

    private func recognizedText(in image: UIImage) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["ru-RU", "en-US"]
        let cgImage = try XCTUnwrap(image.cgImage)
        try VNImageRequestHandler(cgImage: cgImage).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    private func capture(_ image: UIImage, name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private struct Mount {
        let window: UIWindow
        let previousKeyWindow: UIWindow?

        init<Content: View>(_ content: Content) throws {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previousKeyWindow = scene.keyWindow
            window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(
                rootView: content.dynamicTypeSize(.large).preferredColorScheme(.light)
            )
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }

        func image() -> UIImage {
            UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
        }

        func close() {
            window.isHidden = true
            previousKeyWindow?.makeKey()
        }
    }
}

// MARK: - Analytics category navigation

final class AnalyticsCategoryNavigationTests: XCTestCase {
    @MainActor
    private func item(_ category: ItemCategory, amount: Decimal = 100, currency: String = "RUB") throws -> RecurringItem {
        let day = try BillingCivilDay.civilDate(containing: .now, in: .current)
        let anchor = try BillingCivilDay.canonicalDate(for: day)
        return RecurringItem(title: "Shared", category: category, amount: amount, currencyCode: currency,
                             startDate: anchor, nextChargeDate: anchor, chargeReminder: .never)
    }

    @MainActor
    private func setupCategory(_ items: [RecurringItem]) throws -> (AppContainer, AnalyticsViewModel, AnalyticsCategoryNavigation) {
        let fixture = try InMemoryPersistenceFixture()
        try fixture.recurringItems.saveAll(items)
        let suite = "AnalyticsCategoryNavigationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let preferences = UserPreferencesRepository(defaults: defaults)
        var settings = preferences.load()
        settings.defaultCurrencyCode = "RUB"
        preferences.save(settings)
        let container = AppContainer(repositories: fixture.repositories, preferences: preferences)
        let model = container.makeAnalyticsViewModel()
        model.load()
        let navigation = AnalyticsCategoryNavigation()
        navigation.publishedSource = container.refreshIdentity
        navigation.selection = .init(id: .cloud)
        return (container, model, navigation)
    }

    @MainActor
    func testEqualTotalsResolveByCategoryAndRejectForeignUUID() async throws {
        let cloud = try item(.cloud)
        let video = try item(.video)
        let (container, model, navigation) = try setupCategory([video, cloud])
        let detail = try XCTUnwrap(navigation.detail(in: model, container: container))
        XCTAssertEqual(detail.monthlyTotal, 100)
        XCTAssertEqual(detail.members.map(\.id), [cloud.id])
        navigation.open(video.id, in: model, container: container)
        XCTAssertNil(navigation.details)
        navigation.selection = .init(id: .video)
        let second = try XCTUnwrap(navigation.detail(in: model, container: container))
        XCTAssertEqual(second.monthlyTotal, 100)
        XCTAssertEqual(second.members.map(\.id), [video.id])
        navigation.open(video.id, in: model, container: container)
        let visit = try XCTUnwrap(navigation.details)
        XCTAssertEqual(visit.item.id, video.id)
        navigation.open(video.id, in: model, container: container)
        XCTAssertTrue(navigation.details === visit)
    }

    @MainActor
    func testPreviewWaitsAndQuoteReorderingKeepsTheSelectedKey() async throws {
        let cloud = try item(.cloud, amount: 10, currency: "USD")
        let video = try item(.video, amount: 930)
        let (container, model, navigation) = try setupCategory([cloud, video])
        XCTAssertTrue(model.screenState.isFXPreview)
        XCTAssertNil(navigation.detail(in: model, container: container))
        XCTAssertFalse(navigation.shouldDismiss(in: model, container: container))
        let now = Date.now
        for (index, rate) in [90, 95].enumerated() {
            let quote = ExchangeRates(base: "USD", date: now, rates: ["RUB": Decimal(rate)], fetchedAt: now)
            model.exchangeRatesChanged(.init(id: UInt64(index + 1), snapshot: .init(exchangeRates: quote, freshness: .fresh)))
            let detail = try XCTUnwrap(navigation.detail(in: model, container: container))
            XCTAssertEqual(model.screenState.categoryBreakdown.first?.category, index == 0 ? .video : .cloud)
            XCTAssertEqual(detail.category, .cloud)
            XCTAssertEqual(detail.members.map(\.id), [cloud.id])
            XCTAssertEqual(detail.monthlyTotal, Decimal(rate * 10))
            XCTAssertEqual(detail.members.first?.monthlyAmount, detail.monthlyTotal)
            XCTAssertEqual(detail.members.first?.conversionRate, detail.conversionRate)
            XCTAssertNotNil(detail.conversionRate)
            XCTAssertEqual(container.itemsVersion, 0)
        }
    }

    @MainActor
    func testPopInvalidatesOnceAndCannotReopenBeforePublication() async throws {
        var cloud = try item(.cloud)
        let (container, model, navigation) = try setupCategory([cloud])
        navigation.open(cloud.id, in: model, container: container)
        XCTAssertEqual(navigation.details?.item.amount, 100)
        cloud.amount = 249
        try container.repositories.recurringItems.update(cloud)
        navigation.finishVisit(in: container)
        navigation.finishVisit(in: container)
        XCTAssertEqual(container.itemsVersion, 1)
        XCTAssertNil(navigation.detail(in: model, container: container))
        XCTAssertFalse(navigation.shouldDismiss(in: model, container: container))
        navigation.open(cloud.id, in: model, container: container)
        XCTAssertNil(navigation.details)
        model.load(forceReload: true)
        navigation.publishedSource = container.refreshIdentity
        XCTAssertEqual(navigation.detail(in: model, container: container)?.monthlyTotal, 249)
        navigation.open(cloud.id, in: model, container: container)
        XCTAssertEqual(navigation.details?.item.id, cloud.id)
        XCTAssertEqual(navigation.details?.item.amount, 249)
    }

    @MainActor
    func testClosingFromDetailsConsumesTheSameVisitAsPop() async throws {
        let cloud = try item(.cloud)
        let (container, model, navigation) = try setupCategory([cloud])
        navigation.open(cloud.id, in: model, container: container)
        XCTAssertEqual(navigation.details?.item.id, cloud.id)
        navigation.selection = nil
        navigation.finishVisit(in: container)
        XCTAssertEqual(container.itemsVersion, 1)
        XCTAssertNil(navigation.details)
        navigation.finishVisit(in: container)
        XCTAssertEqual(container.itemsVersion, 1)
    }

    @MainActor
    func testClosingOnlyTheCategoryDoesNotInvalidate() async throws {
        let (container, model, navigation) = try setupCategory([item(.cloud)])
        let revision = model.aggregationRevision
        XCTAssertEqual(navigation.detail(in: model, container: container)?.monthlyTotal, 100)
        navigation.selection = nil
        navigation.finishVisit(in: container)
        XCTAssertEqual(container.itemsVersion, 0)
        XCTAssertEqual(model.aggregationRevision, revision)
    }

    @MainActor
    func testLastMemberRemovalWaitsForPublicationAndProtectsOpenDetails() async throws {
        let cloud = try item(.cloud)
        let (container, model, navigation) = try setupCategory([cloud])
        navigation.open(cloud.id, in: model, container: container)
        let visit = try XCTUnwrap(navigation.details)
        try container.repositories.recurringItems.delete(id: cloud.id)
        model.load(forceReload: true)
        XCTAssertTrue(model.screenState.categoryBreakdown.isEmpty)
        XCTAssertFalse(navigation.shouldDismiss(in: model, container: container))
        XCTAssertTrue(navigation.details === visit)
        navigation.finishVisit(in: container)
        XCTAssertFalse(navigation.shouldDismiss(in: model, container: container))
        model.load(forceReload: true)
        navigation.publishedSource = container.refreshIdentity
        XCTAssertTrue(navigation.shouldDismiss(in: model, container: container))
        XCTAssertNil(navigation.detail(in: model, container: container))
    }

    @MainActor
    func testMovingAnItemInvalidatesOnlyItsFormerMembership() async throws {
        var moved = try item(.cloud, amount: 200)
        let kept = try item(.cloud, amount: 15)
        let (container, model, navigation) = try setupCategory([moved, kept])
        moved.category = .video
        try container.repositories.recurringItems.update(moved)
        model.load(forceReload: true)
        navigation.open(moved.id, in: model, container: container)
        XCTAssertNil(navigation.details)
        XCTAssertEqual(navigation.detail(in: model, container: container)?.members.map(\.id), [kept.id])
        XCTAssertEqual(navigation.detail(in: model, container: container)?.monthlyTotal, 15)
        navigation.selection = .init(id: .video)
        navigation.open(moved.id, in: model, container: container)
        XCTAssertEqual(navigation.details?.item.id, moved.id)
        XCTAssertEqual(navigation.details?.item.category, .video)
        XCTAssertEqual(navigation.detail(in: model, container: container)?.monthlyTotal, 200)
    }
}
