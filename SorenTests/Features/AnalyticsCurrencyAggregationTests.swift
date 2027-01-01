import Foundation
import SwiftUI
import Testing
import UIKit
import Vision
import XCTest
@testable import Soren

final class AnalyticsNativePresentationTests: XCTestCase {
    @MainActor
    func testCategoryLabelsAtSupportedWidths() throws {
        let categories = ItemCategory.allCases.enumerated().map { index, category in
            CategorySpend(category: category, monthlyTotal: [199, 7890.08, 9876543.21][index % 3],
                          itemCount: 1, proportion: Double(index + 1) / 18)
        }
        for width in [CGFloat(375), 402] {
            for size: DynamicTypeSize in [.large, .accessibility2] {
                let view = AnalyticsCategoryBreakdown(categories: categories, currency: "RUB")
                    .frame(width: width)
                    .background(SoftClubColor.canvas)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, nativeColorScheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size.width, width)
                XCTAssertGreaterThan(image.size.height, 18 * 20)
                attach(image, name: "categories-\(Int(width))-\(size)")
            }
        }
    }

    @MainActor
    func testForecastCardAtSimulatorWidth() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let width = scene.coordinateSpace.bounds.width
        let calendar = BillingCivilDay.calendar
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let ordinary = try XCTUnwrap(Decimal(string: "7890.07697"))
        let scenarios: [(String, [Decimal], DynamicTypeSize, Bool)] = [
            ("full", Array(repeating: 797, count: 6), .large, false),
            ("ordinary-collapsed", Array(repeating: ordinary, count: 6), .large, true),
            ("compact", [3_703_703.67, 6_172_839.45, 4_938_271.56, 4_938_271.56, 4_938_271.56, 6_172_839.45],
             .large, true),
            ("ax2", Array(repeating: ordinary, count: 6), .accessibility2, false),
        ]
        for (name, totals, size, hasDisclosure) in scenarios {
            let projections = try totals.enumerated().map { index, amount in
                MonthlyProjection(month: try XCTUnwrap(calendar.date(byAdding: .month, value: index, to: start)),
                                  total: amount)
            }
            let ready = XCTestExpectation(description: "Forecast \(name) laid out at \(Int(width)) pt")
            var height: CGFloat = 0
            var didResolve = false
            let card = AnalyticsForecastCard(projections: projections, currency: "RUB")
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                    height = newHeight
                    let isReady = size.isAccessibilitySize ? newHeight > 0
                        : hasDisclosure ? (290..<350).contains(newHeight) : (240..<280).contains(newHeight)
                    if !didResolve && isReady {
                        didResolve = true
                        ready.fulfill()
                    }
                }
            let host = UIHostingController(rootView: VStack(spacing: 0) {
                card
                Spacer(minLength: 0)
            }
            .background(SoftClubColor.canvas)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, nativeColorScheme)
            .ignoresSafeArea())
            let previousWindow = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1100)
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                previousWindow?.makeKey()
            }
            let result = await XCTWaiter.fulfillment(of: [ready], timeout: 5)
            XCTAssertEqual(result, .completed, "\(name) height = \(height)")
            guard height > 0 else { continue }
            let imageSize = CGSize(width: width, height: ceil(height))
            let image = UIGraphicsImageRenderer(size: imageSize).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            attach(image, name: "forecast-\(Int(width))-\(name)")
            let text = try recognizedText(in: image)
            XCTAssertEqual(text.contains(normalized(String(localized: "analytics.forecast.byMonth"))),
                           hasDisclosure, name)
            let firstTotal = try XCTUnwrap(totals.first)
            if hasDisclosure {
                let compactLabels = totals.compactMap { AnalyticsPresentation.compactForecastAmount($0) }
                XCTAssertTrue(compactLabels.contains { text.contains(normalized($0)) }, "\(name): \(text)")
                for total in Set(totals) {
                    let full = normalized(AnalyticsPresentation.forecastAmount(total, currency: "RUB"))
                    XCTAssertFalse(text.contains(full), "\(name) should start collapsed")
                }
            } else {
                let full = normalized(AnalyticsPresentation.forecastAmount(firstTotal, currency: "RUB"))
                XCTAssertEqual(text.components(separatedBy: full).count - 1, projections.count, name)
            }
        }
    }

    private var nativeColorScheme: ColorScheme {
        PresentationLocale.current.language.languageCode?.identifier == "ru" ? .light : .dark
    }

    private func recognizedText(in image: UIImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = [PresentationLocale.current.identifier.replacingOccurrences(of: "_", with: "-")]
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
        return normalized((request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " "))
    }

    private func normalized(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }
    }

    private func attach(_ image: UIImage, name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@Suite("Analytics currency aggregation")
@MainActor
struct AnalyticsCurrencyAggregationTests {
    private let sourceIdentity = AnalyticsViewModel.SourceIdentity(itemsVersion: 0, temporalRevision: 0)

    @Test("Forecast labels preserve positive fractional money", arguments: ["0.01", "0.0001", "124", "1000000.25"])
    func forecastLabelPrecision(source: String) throws {
        let value = try #require(Decimal(string: source, locale: Locale(identifier: "en_US_POSIX")))
        let label = AnalyticsPresentation.forecastAmount(value, currency: "RUB", locale: Locale(identifier: "en_US"))
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = "RUB"
        let parsed = try #require(formatter.number(from: label))
        #expect(parsed.decimalValue == value)
        #expect(label.contains("K") == false)
        #expect(label.contains("M") == false)
    }

    @Test("Forecast zero and nonzero are distinct in Russian and English", arguments: ["ru_RU", "en_US"])
    func forecastZeroLabel(localeID: String) throws {
        let tiny = try #require(Decimal(string: "0.0001"))
        let locale = Locale(identifier: localeID)
        #expect(AnalyticsPresentation.forecastAmount(tiny, currency: "JPY", locale: locale)
            != AnalyticsPresentation.forecastAmount(0, currency: "JPY", locale: locale))
    }

    @Test("Forecast uses currency minor units and compact labels keep zero distinct", arguments: ["ru_RU", "en_US"])
    func forecastCurrencyAndCompactLabels(localeID: String) throws {
        let locale = Locale(identifier: localeID)
        let precise = try #require(Decimal(string: "7890.07697"))
        let display = AnalyticsPresentation.forecastAmount(precise, currency: "RUB", locale: locale)
        let rubles = Decimal.FormatStyle.Currency(code: "RUB", locale: locale)
        #expect(try rubles.parseStrategy.parse(display) == Decimal(string: "7890.08"))
        let half = try #require(Decimal(string: "12.5"))
        let yen = Decimal.FormatStyle.Currency(code: "JPY", locale: locale)
        let wholeYen = AnalyticsPresentation.forecastAmount(half, currency: "JPY", locale: locale)
        #expect(try yen.parseStrategy.parse(wholeYen) == 13)

        let compact = try #require(AnalyticsPresentation.compactForecastAmount(precise, locale: locale))
        #expect(compact.contains(localeID == "ru_RU" ? "тыс." : "K"))
        #expect(compact.count < display.count)
        #expect(AnalyticsPresentation.compactForecastAmount(0, locale: locale) == "0")
        let tiny = try #require(Decimal(string: "0.0000000000000000000000001"))
        let compactTiny = try #require(AnalyticsPresentation.compactForecastAmount(tiny, locale: locale))
        #expect(compactTiny != "0")
    }

    @Test("Forecast selects one format from measured plot, adjacent labels and edge bounds")
    func forecastPlotChoosesFullOrCompact() {
        #expect(forecastMode(full: [42, 42, 42, 42, 42, 42]) == .full)
        #expect(forecastMode(full: [38, 38, 54, 54, 38, 38]) == .compact)
        #expect(forecastMode(full: [56, 20, 20, 20, 20, 20]) == .full)
        #expect(forecastMode(full: [57, 20, 20, 20, 20, 20]) == .compact)
        #expect(forecastMode(full: [20, 20, 20, 20, 20, 56]) == .compact)
        #expect(forecastMode(full: [42, 42, 42, 42, 42, 42], monthWidth: 20,
                             centers: [28, 83, 109, 193, 248, 303]) == .compact)
    }

    @Test("Forecast uses the exact list for unsafe month labels, compact labels or vertical clearance")
    func forecastPlotUsesListWhenLabelsCannotFit() {
        let longValues: [CGFloat] = [80, 80, 80, 80, 80, 80]
        #expect(forecastMode(full: longValues, monthWidth: 56) == .list)
        #expect(forecastMode(full: longValues, barTop: 26) == .list)
        #expect(forecastMode(full: longValues, compactWidth: 55) == .list)
        #expect(forecastMode(full: longValues, compactWidth: nil) == .list)
        #expect(forecastMode(full: longValues, centers: [28, 83]) == .list)
    }

    private func forecastMode(full: [CGFloat], monthWidth: CGFloat = 38, compactWidth: CGFloat? = 22,
                              barTop: CGFloat = 52, centers: [CGFloat] = [28, 83, 138, 193, 248, 303])
        -> AnalyticsPresentation.ForecastLabelMode {
        let labels = zip(centers, full).map { x, fullWidth in
            AnalyticsPresentation.ForecastLabelMetrics(barTop: CGPoint(x: x, y: barTop), monthWidth: monthWidth,
                                                       fullWidth: fullWidth, compactWidth: compactWidth)
        }
        return AnalyticsPresentation.forecastLabelMode(in: CGRect(x: 0, y: 12, width: 330, height: 140), labels: labels,
                                                       valueHeight: 12, clearance: 4)
    }

    @Test("All normalized screen consumers share the same annual basis", arguments: [
        BillingCycle.weekly, .monthly, .quarterly, .semiannual, .annual, .custom(days: 30)
    ])
    func crossScreenNormalization(cycle: BillingCycle) async throws {
        let today = try BillingCivilDay.canonicalDate(for: CivilDate(year: 2026, month: 10, day: 21))
        let anchor = try BillingCivilDay.canonicalDate(for: CivilDate(year: 2027, month: 1, day: 15))
        var source = item(title: "Normalized", amount: 100, currencyCode: "RUB", cycle: cycle,
            nextChargeDate: anchor, usageStatus: .unused)
        source.startDate = today
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let repository = InMemoryRecurringItemRepository(items: [source])
        let analytics = AnalyticsViewModel(getCurrentObligations: GetAnalyticsCurrentObligations(repository: repository),
            getForecast: GetAnalyticsForecast(repository: repository), preferences: fixture.repository,
            now: { today }, timeZone: { .gmt })
        let library = LibraryViewModel(getLibraryItems: GetLibraryItems(repository: repository),
            deleteRecurringItem: DeleteRecurringItem(repository: repository), preferences: fixture.repository,
            now: { today }, timeZone: { .gmt })
        let persistence = try InMemoryPersistenceFixture()
        try persistence.recurringItems.save(source)
        let details = ItemDetailsViewModel(item: source,
            repositories: RepositoryContainer(context: persistence.modelContainer.mainContext),
            exchangeRateProvider: StaticExchangeRateProvider(), now: { today }, timeZone: { .gmt })
        analytics.load()
        library.load()
        let annual = try source.annualEquivalent
        let monthly = try source.monthlyEquivalent
        #expect(analytics.screenState.summary.monthlyTotal == monthly)
        #expect(analytics.screenState.summary.yearlyProjection == annual)
        #expect(analytics.screenState.categoryBreakdown.first?.monthlyTotal == monthly)
        #expect(analytics.screenState.topItems.first?.monthlyAmount == monthly)
        #expect(analytics.screenState.unusedMonthlyCost == monthly)
        #expect(library.filteredMonthlyAggregation?.total?.amount == monthly)
        #expect(details.normalizedAnnualAmount == annual)
        #expect(details.normalizedMonthlyAmount == monthly)
        let insight = try await OverviewInsightUseCase(repository: repository).execute(today: today,
            calendar: BillingCivilDay.calendar, reportingCurrencyCode: "RUB", exchangeRateSnapshot: nil)
        guard case let .annualScale(total)? = insight else {
            Issue.record("Expected the normalized annual insight")
            return
        }
        #expect(total.amount == annual)
        #expect(try persistence.recurringItems.fetch(id: source.id) == source)
    }
    @Test("Normalization failure preserves independent forecast and recovers on a valid reload")
    func normalizationFailureAndRecovery() throws {
        let today = try CivilDate(year: 2026, month: 10, day: 21)
        let anchor = try BillingCivilDay.canonicalDate(for: today)
        var invalid = item(title: "Invalid", amount: 100, currencyCode: "RUB",
            cycle: .custom(days: 0), nextChargeDate: anchor, usageStatus: .unused)
        let normalizedRepository = InMemoryRecurringItemRepository(items: [invalid])
        let scheduled = item(title: "Scheduled", amount: 124, currencyCode: "RUB", nextChargeDate: anchor)
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let vm = AnalyticsViewModel(
            getCurrentObligations: GetAnalyticsCurrentObligations(repository: normalizedRepository),
            getForecast: GetAnalyticsForecast(repository: InMemoryRecurringItemRepository(items: [scheduled])),
            preferences: fixture.repository, now: { anchor }, timeZone: { .gmt })
        vm.load()
        #expect(vm.error == nil)
        #expect(vm.screenState.normalizationError as? BillingCycle.ValidationError == .invalidCustomDays(0))
        #expect(vm.screenState.summary.monthlyTotal == nil)
        #expect(vm.screenState.summary.yearlyProjection == nil)
        #expect(vm.screenState.monthlyAggregation == nil)
        #expect(vm.screenState.annualAggregation == nil)
        #expect(vm.screenState.unusedMonthlyCost == nil)
        #expect(vm.screenState.topItems.isEmpty)
        #expect(vm.screenState.categoryBreakdown.isEmpty)
        #expect(vm.screenState.monthlyProjections.count == 6)
        #expect(vm.screenState.monthlyProjections.allSatisfy { $0.total == 124 })
        invalid.billingCycle = .monthly
        try normalizedRepository.update(invalid)
        vm.load(forceReload: true)
        #expect(vm.screenState.normalizationError == nil)
        #expect(vm.screenState.summary.monthlyTotal == 100)
        #expect(vm.screenState.summary.yearlyProjection == 1200)
        #expect(vm.screenState.unusedMonthlyCost == 100)
    }

    @Test("Normalized contributions aggregate before currency rounding")
    func fractionalNormalizationAggregate() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let today = try BillingCivilDay.canonicalDate(for: CivilDate(year: 2026, month: 10, day: 21))
        let amount = try decimal("0.06")
        let items = ["A", "B"].map { item(title: $0, amount: amount, currencyCode: "RUB", cycle: .annual, nextChargeDate: today) }
        let repository = InMemoryRecurringItemRepository(items: items)
        let vm = AnalyticsViewModel(getCurrentObligations: GetAnalyticsCurrentObligations(repository: repository),
            getForecast: GetAnalyticsForecast(repository: repository), preferences: fixture.repository,
            now: { today }, timeZone: { .gmt })
        vm.load()
        #expect(vm.screenState.summary.monthlyTotal == (try decimal("0.01")))
        #expect(vm.screenState.summary.yearlyProjection == (try decimal("0.12")))
        #expect(vm.screenState.topItems.allSatisfy { $0.monthlyAmount == amount / 12 })
        #expect(vm.screenState.monthlyProjections.first?.total == amount * 2)
        #expect(repository.itemsForTesting.map(\.amount) == [amount, amount])
    }
    @MainActor
    private final class InMemoryRecurringItemRepository: RecurringItemRepository {
        private var items: [RecurringItem]

        init(items: [RecurringItem]) {
            self.items = items
        }

        func fetchAll() throws -> [RecurringItem] { items }
        var itemsForTesting: [RecurringItem] { items }
        func fetchActive() throws -> [RecurringItem] { items }
        func fetchUpcoming(within days: Int, from date: Date) throws -> [RecurringItem] { [] }
        func fetchByCategory(_ category: ItemCategory) throws -> [RecurringItem] {
            items.filter { $0.category == category }
        }
        func fetch(id: UUID) throws -> RecurringItem? { items.first { $0.id == id } }
        func save(_ item: RecurringItem) throws { items.append(item) }
        func update(_ item: RecurringItem) throws {
            guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
            items[index] = item
        }
        func delete(id: UUID) throws { items.removeAll { $0.id == id } }
        func saveAll(_ items: [RecurringItem]) throws { self.items.append(contentsOf: items) }
        func deleteAll() throws { items.removeAll() }
    }

    private enum RateProviderError: Error, Sendable {
        case unavailable
    }

    private enum RateResponse: Sendable {
        case success(ExchangeRateSnapshot)
        case failure(RateProviderError)
    }

    private actor RecordingExchangeRateProvider: ExchangeRateProvider {
        private var responses: [RateResponse]
        private var requestCount = 0

        let revisions: ExchangeRateRevisions?

        init(responses: [RateResponse], revisions: ExchangeRateRevisions? = nil) {
            self.revisions = revisions
            self.responses = responses
        }

        func latestSnapshot() async throws -> ExchangeRateSnapshot {
            requestCount += 1
            guard !responses.isEmpty else { throw RateProviderError.unavailable }
            switch responses.removeFirst() {
            case let .success(snapshot): return snapshot
            case let .failure(error): throw error
            }
        }

        func requests() -> Int { requestCount }
    }

    private actor ControlledExchangeRateProvider: ExchangeRateProvider {
        private var requestCount = 0
        private var pending: [Int: CheckedContinuation<ExchangeRateSnapshot, Error>] = [:]
        private var requestWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
        private var terminalSnapshot: ExchangeRateSnapshot?

        func latestSnapshot() async throws -> ExchangeRateSnapshot {
            let index = requestCount
            requestCount += 1
            return try await withCheckedThrowingContinuation { continuation in
                if let terminalSnapshot {
                    continuation.resume(returning: terminalSnapshot)
                } else {
                    pending[index] = continuation
                }
                for count in requestWaiters.keys.filter({ $0 <= requestCount }) {
                    requestWaiters.removeValue(forKey: count)?.forEach { $0.resume() }
                }
            }
        }

        func waitForRequests(_ expectedCount: Int) async {
            guard requestCount < expectedCount else { return }
            await withCheckedContinuation { continuation in
                requestWaiters[expectedCount, default: []].append(continuation)
            }
        }

        func succeedRequest(at index: Int, with snapshot: ExchangeRateSnapshot) {
            pending.removeValue(forKey: index)?.resume(returning: snapshot)
        }

        func succeedAllRequests(with snapshot: ExchangeRateSnapshot) {
            terminalSnapshot = snapshot
            let continuations = pending.values
            pending.removeAll()
            for continuation in continuations {
                continuation.resume(returning: snapshot)
            }
        }

        func isPending(_ index: Int) -> Bool { pending[index] != nil }

        func requests() -> Int { requestCount }
    }

    private struct PreferencesFixture {
        let repository: UserPreferencesRepository
        let defaults: UserDefaults
        let suiteName: String

        func save(currencyCode: String) {
            repository.save(UserPreferences(
                defaultCurrencyCode: currencyCode,
                defaultChargeReminder: .threeDaysBefore,
                chargeAlertDays: 3,
                trialAlertDays: 3
            ))
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private func preferences(currencyCode: String = "RUB") throws -> PreferencesFixture {
        let suiteName = "AnalyticsCurrencyAggregationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let fixture = PreferencesFixture(
            repository: UserPreferencesRepository(defaults: defaults),
            defaults: defaults,
            suiteName: suiteName
        )
        fixture.save(currencyCode: currencyCode)
        return fixture
    }

    private func decimal(_ value: String) throws -> Decimal {
        try #require(Decimal(string: value))
    }

    private func snapshot(
        rubRate: Decimal = 90,
        extraRates: [String: Decimal] = [:],
        freshness: ExchangeRateFreshness = .fresh
    ) -> ExchangeRateSnapshot {
        let now = Date.now
        var rates = extraRates
        rates["RUB"] = rubRate
        return ExchangeRateSnapshot(
            exchangeRates: ExchangeRates(
                base: "USD",
                date: now.addingTimeInterval(-3_600),
                rates: rates,
                fetchedAt: now
            ),
            freshness: freshness
        )
    }

    private func item(
        title: String,
        amount: Decimal,
        currencyCode: String,
        cycle: BillingCycle = .monthly,
        category: ItemCategory = .other,
        providerID: String? = nil,
        providerName: String? = nil,
        nextChargeDate: Date = .now,
        usageStatus: UsageStatus = .unknown
    ) -> RecurringItem {
        RecurringItem(
            title: title,
            providerID: providerID,
            providerName: providerName ?? title,
            category: category,
            amount: amount,
            currencyCode: currencyCode,
            billingCycle: cycle,
            startDate: BillingCivilDay.calendar.startOfDay(for: nextChargeDate),
            nextChargeDate: BillingCivilDay.calendar.startOfDay(for: nextChargeDate),
            usageStatus: usageStatus
        )
    }

    private func viewModel(
        items: [RecurringItem],
        preferences: UserPreferencesRepository,
        provider: any ExchangeRateProvider
    ) -> AnalyticsViewModel {
        AnalyticsViewModel(
            getCurrentObligations: GetAnalyticsCurrentObligations(
                repository: InMemoryRecurringItemRepository(items: items)
            ),
            getForecast: GetAnalyticsForecast(repository: InMemoryRecurringItemRepository(items: items)),
            preferences: preferences,
            aggregateRecurringSpend: AggregateRecurringSpendUseCase(),
            exchangeRateProvider: provider
        )
    }

    private func refresh(_ viewModel: AnalyticsViewModel) async {
        await viewModel.refreshCurrencyAggregation(revision: viewModel.aggregationRevision)
    }

    @Test("Mixed RUB and USD aggregate completely after one conversion snapshot")
    func mixedCurrenciesCompleteAggregation() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [
                item(title: "RUB", amount: 500, currencyCode: "RUB"),
                item(title: "USD", amount: 10, currencyCode: "USD")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        #expect(vm.screenState.monthlyAggregation?.isComplete == true)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 1_400)
        #expect(vm.screenState.monthlyAggregation?.total?.currencyCode == "RUB")
    }

    @Test("Same-currency Analytics never requests FX")
    func sameCurrencyDoesNotRequestFX() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [])
        let vm = viewModel(
            items: [
                item(title: "A", amount: 100, currencyCode: "RUB"),
                item(title: "B", amount: 500, currencyCode: "RUB")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        #expect(vm.screenState.monthlyAggregation?.total?.amount == 600)
        #expect(await provider.requests() == 0)
    }

    @Test("Missing rate never falls back to the raw foreign number")
    func missingRateHasNoRawFallback() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [
                item(title: "RUB", amount: 500, currencyCode: "RUB"),
                item(title: "GBP", amount: 100, currencyCode: "GBP")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        #expect(vm.screenState.monthlyAggregation?.total?.amount == 500)
        #expect(vm.screenState.monthlyAggregation?.total?.amount != 600)
    }

    @Test("Partial state retains every missing currency code")
    func partialRetainsMissingCurrencyCodes() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(freshness: .stale(age: 28_800)))
        ])
        let vm = viewModel(
            items: [
                item(title: "RUB", amount: 500, currencyCode: "RUB"),
                item(title: "EUR", amount: 10, currencyCode: "EUR"),
                item(title: "GBP", amount: 20, currencyCode: "GBP")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        guard case let .partial(total, codes, metadata) = vm.screenState.monthlyAggregation else {
            Issue.record("Expected partial Analytics aggregation")
            return
        }
        #expect(total.amount == 500)
        #expect(codes == ["EUR", "GBP"])
        #expect(metadata == nil)
    }

    @Test("Foreign-only unavailable data is not represented as zero")
    func unavailableIsNotZero() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(freshness: .stale(age: 28_800)))
        ])
        let vm = viewModel(
            items: [item(title: "GBP", amount: 10, currencyCode: "GBP")],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        guard case let .unavailable(_, missingCodes, _, metadata) = vm.screenState.monthlyAggregation else {
            Issue.record("Expected unavailable Analytics aggregation")
            return
        }
        #expect(missingCodes == ["GBP"])
        #expect(metadata == nil)
        #expect(vm.screenState.monthlyAggregation?.total == nil)
        #expect(!vm.screenState.isEmpty)
    }

    @Test("Stale snapshot metadata remains visible in Analytics state")
    func staleMetadataIsPreserved() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let age: TimeInterval = 28_800
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(freshness: .stale(age: age)))
        ])
        let vm = viewModel(
            items: [item(title: "USD", amount: 10, currencyCode: "USD")],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        #expect(vm.screenState.monthlyAggregation?.rateMetadata?.freshness == .stale(age: age))
    }

    // MARK: - Category drill-down

    private func member(_ key: UInt8, _ category: ItemCategory, _ amount: Decimal,
                        cycle: BillingCycle = .monthly, currency: String = "RUB") throws -> RecurringItem {
        RecurringItem(
            id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, key)),
            title: "Shared", providerName: "Shared", category: category, amount: amount,
            currencyCode: currency, billingCycle: cycle, startDate: try canonical(),
            nextChargeDate: try canonical(2026, 10, 21)
        )
    }

    @Test("Category identity survives identical providers, titles and tied totals", arguments: [100, 250])
    func categoryMembershipByIdentity(videoPrice: Int) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let cloud = try member(1, .cloud, 100)
        let video = try member(2, .video, Decimal(videoPrice))
        let music = try member(3, .music, 100)
        let repository = ForecastRepository([music, video, cloud])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository)
        vm.load()

        let state = vm.screenState
        #expect(state.categoryBreakdown.map(\.monthlyTotal) == [Decimal(videoPrice), 100, 100])
        for item in [cloud, video, music, cloud] {
            let group = try #require(state.categoryDetail(for: item.category))
            #expect(group.category == item.category)
            #expect(group.itemCount == 1)
            #expect(group.monthlyTotal == item.amount)
            #expect(group.members.map(\.id) == [item.id])
            #expect(group.members.map(\.navigationItem) == [item])
            #expect(group.members.first?.monthlyAmount == item.amount)
        }
        #expect(state.categoryDetail(for: .books) == nil)
    }

    @Test("Category members include rows below the cutoff and break equal contributions by UUID only in detail")
    func categoryMembersBeforeRankingLimit() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let first = try member(1, .cloud, 300)
        let second = try member(2, .cloud, 300)
        let rest = try (3...6).map { try member(UInt8($0), .cloud, Decimal(7 - $0) * 10) }
        let video = try member(7, .video, 500)
        let repository = ForecastRepository([second, first, video] + Array(rest.reversed()))
        let vm = try scheduledViewModel(repository, preferences: fixture.repository)
        vm.load()

        let group = try #require(vm.screenState.categoryDetail(for: .cloud))
        #expect(group.itemCount == 6)
        #expect(group.monthlyTotal == 700)
        #expect(group.members.map(\.id) == ([first, second] + rest).map(\.id))
        #expect(group.members.map(\.monthlyAmount) == [300, 300, 40, 30, 20, 10])
        #expect(vm.screenState.topItems.map(\.id) == [video.id, second.id, first.id, rest[0].id, rest[1].id])
    }

    @Test("Category rows retain the exact normalized contribution and the original annual navigation item")
    func categoryMembersPreservePrecision() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let annual = try member(1, .music, 1_200, cycle: .annual)
        let tiny = try member(2, .music, decimal("0.03"), cycle: .annual)
        let monthly = try member(3, .music, decimal("0.0049"))
        let vm = try scheduledViewModel(ForecastRepository([tiny, annual, monthly]), preferences: fixture.repository)
        vm.load()

        let group = try #require(vm.screenState.categoryDetail(for: .music))
        let amounts = try ["100", "0.0049", "0.0025"].map { try decimal($0) }
        let total = try decimal("100.0074")
        #expect(group.monthlyTotal == total)
        #expect(group.members.map(\.monthlyAmount) == amounts)
        #expect(group.members.map(\.navigationItem) == [annual, monthly, tiny])
        #expect(group.members.map(\.id) == [annual.id, monthly.id, tiny.id])
        #expect(group.members.allSatisfy { $0.currency == "RUB" && $0.conversionRate == nil })
        #expect(group.conversionRate == nil)
    }

    @Test("Members use current civil obligations including the end day, independent of next charge")
    func categoryMemberEligibility() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let statuses: [ItemStatus] = [.active, .dueSoon, .dueToday, .overdue, .failed,
                                      .trial, .paused, .cancelled, .archived]
        var items = try statuses.enumerated().map { index, status in
            var item = try member(UInt8(index), .cloud, Decimal(index + 1) * 10)
            item.status = status
            return item
        }
        items[0].endDate = try canonical(2026, 10, 21)
        var archived = try member(10, .cloud, 600)
        archived.archivedAt = try canonical()
        var future = try member(11, .cloud, 700)
        future.startDate = try canonical(2026, 10, 22)
        future.nextChargeDate = future.startDate
        var expired = try member(12, .cloud, 800)
        expired.endDate = try canonical(2026, 10, 20)
        let repository = ForecastRepository(items + [archived, future, expired])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository)
        vm.load()

        let group = try #require(vm.screenState.categoryDetail(for: .cloud))
        #expect(group.monthlyTotal == 150)
        #expect(group.itemCount == 5)
        #expect(group.members.map(\.id) == [items[4].id, items[3].id, items[2].id, items[1].id, items[0].id])
        #expect(group.members.map(\.monthlyAmount) == [50, 40, 30, 20, 10])
    }

    @Test("Shared FX publications reprice category and members together without refetching on lookup")
    func categoryRevisionAndLookup() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let revisions = ExchangeRateRevisions()
        let provider = RecordingExchangeRateProvider(responses: [], revisions: revisions)
        let annual = try member(1, .cloud, 120, cycle: .annual, currency: "USD")
        let local = try member(2, .cloud, 10)
        let video = try member(3, .video, 930)
        let repository = ForecastRepository([local, video, annual])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        vm.load()
        #expect(vm.screenState.categoryDetail(for: .cloud) == nil)
        let reads = repository.allReads
        let firstQuote = snapshot(rubRate: 90)
        revisions.accept(firstQuote, delivery: 1)
        let first = vm.screenState
        let cloud = try #require(first.categoryDetail(for: .cloud))
        #expect(first.appliedFXRevision == 1)
        #expect(first.categoryBreakdown.map(\.category) == [.video, .cloud])
        #expect(cloud.monthlyTotal == 910)
        #expect(cloud.members.map(\.monthlyAmount) == [900, 10])
        #expect(cloud.members.map(\.navigationItem) == [annual, local])
        #expect(cloud.members.first?.conversionRate == cloud.conversionRate)
        #expect(cloud.conversionRate != nil)
        #expect(cloud.members.last?.conversionRate == nil)

        let nextQuote = snapshot(rubRate: 95, freshness: .stale(age: 25_200))
        revisions.accept(nextQuote, delivery: 2)
        let second = vm.screenState
        let updated = try #require(second.categoryDetail(for: .cloud))
        #expect(second.appliedFXRevision == 2)
        #expect(second.categoryBreakdown.map(\.category) == [.cloud, .video])
        #expect(updated.monthlyTotal == 960)
        #expect(updated.members.map(\.monthlyAmount) == [950, 10])
        #expect(updated.members.map(\.id) == [annual.id, local.id])
        #expect(updated.members.allSatisfy { $0.currency == "RUB" })
        #expect(updated.members.first?.conversionRate == updated.conversionRate)
        #expect(updated.conversionRate?.freshness == .stale(age: 25_200))
        #expect(updated.members.last?.conversionRate == nil)
        #expect(second.categoryDetail(for: .video)?.members.map(\.id) == [video.id])
        #expect(first.categoryDetail(for: .cloud)?.monthlyTotal == 910)
        #expect(repository.allReads == reads)
        #expect(repository.activeReads == 0)
        #expect(repository.categoryReads == 0)
        #expect(repository.idReads == 0)
        #expect(await provider.requests() == 0)
    }

    @Test("Partial, unavailable and invalid calculations discard the entire previous category population")
    func categoryMembersRequireCompleteResults() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let local = try member(1, .music, 30)
        let foreign = try member(2, .cloud, 10, currency: "GBP")
        let repository = ForecastRepository([local])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository)
        vm.load()
        #expect(vm.screenState.categoryDetail(for: .music)?.members.map(\.id) == [local.id])

        repository.items = [local, foreign]
        vm.load(forceReload: true)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 30)
        #expect(vm.screenState.monthlyAggregation?.missingCurrencyCodes == ["GBP"])
        #expect(vm.screenState.categoryDetail(for: .music) == nil)
        #expect(vm.screenState.categoryDetail(for: .cloud) == nil)

        repository.items = [foreign]
        vm.load(forceReload: true)
        #expect(vm.screenState.monthlyAggregation?.total == nil)
        #expect(vm.screenState.monthlyAggregation?.missingCurrencyCodes == ["GBP"])
        #expect(vm.screenState.categoryBreakdown.isEmpty)

        repository.items = [local]
        vm.load(forceReload: true)
        #expect(vm.screenState.categoryDetail(for: .music)?.monthlyTotal == 30)
        repository.items = [try member(3, .music, 50, cycle: .custom(days: 0))]
        vm.load(forceReload: true)
        #expect(vm.screenState.normalizationError != nil)
        #expect(vm.screenState.categoryDetail(for: .music) == nil)
    }

    @Test("An obsolete FX completion cannot repopulate a category removed during refresh")
    func categoryMembershipRejectsObsoleteSource() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = ControlledExchangeRateProvider()
        let cloud = try member(1, .cloud, 10, currency: "USD")
        let video = try member(2, .video, 600)
        let repository = ForecastRepository([cloud, video])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        vm.load()
        let revision = vm.aggregationRevision
        let pending = Task { await vm.refreshCurrencyAggregation(revision: revision) }
        await provider.waitForRequests(1)
        #expect(vm.screenState.categoryBreakdown.isEmpty)

        repository.items = [video]
        vm.load(forceReload: true)
        let accepted = try #require(vm.screenState.categoryDetail(for: .video))
        #expect(accepted.members.map(\.id) == [video.id])
        #expect(accepted.monthlyTotal == 600)
        await provider.succeedRequest(at: 0, with: snapshot(rubRate: 95))
        await pending.value
        #expect(vm.screenState.categoryDetail(for: .cloud) == nil)
        #expect(vm.screenState.categoryDetail(for: .video) == accepted)
        #expect(vm.screenState.categoryBreakdown.map(\.monthlyTotal) == [600])
        #expect(await provider.requests() == 1)
    }

    @Test("Reload replaces membership even if item identity and category totals are unchanged")
    func categoryDisappearsAfterReload() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        var moved = try member(1, .cloud, 120)
        let repository = ForecastRepository([moved])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository)
        vm.load()
        #expect(vm.screenState.categoryDetail(for: .cloud)?.members.map(\.id) == [moved.id])
        moved.category = .video
        repository.items = [moved]
        vm.load(forceReload: true)
        #expect(vm.screenState.categoryDetail(for: .cloud) == nil)
        let video = try #require(vm.screenState.categoryDetail(for: .video))
        #expect(video.monthlyTotal == 120)
        #expect(video.members.map(\.navigationItem) == [moved])
        repository.items = []
        vm.load(forceReload: true)
        #expect(vm.screenState.categoryDetail(for: .video) == nil)
    }

    @Test("Category totals are grouped only after conversion")
    func categoryTotalsUseConvertedValues() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [
                item(title: "Video", amount: 10, currencyCode: "USD", category: .video),
                item(title: "Cloud", amount: 500, currencyCode: "RUB", category: .cloud)
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        #expect(vm.screenState.categoryBreakdown.first { $0.category == .video }?.monthlyTotal == 900)
        #expect(vm.screenState.categoryBreakdown.first { $0.category == .cloud }?.monthlyTotal == 500)
    }

    @Test("Provider totals are grouped by provider identity after conversion")
    func providerTotalsUseConvertedValues() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [
                item(
                    title: "Service A",
                    amount: 10,
                    currencyCode: "USD",
                    providerID: "provider_a",
                    providerName: "Provider A"
                ),
                item(
                    title: "Service B",
                    amount: 100,
                    currencyCode: "RUB",
                    providerID: "provider_a",
                    providerName: "Provider A"
                )
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        let group = try #require(vm.screenState.providerBreakdown.first)
        #expect(group.id == "provider_a")
        #expect(group.monthlyTotal == 1_000)
        #expect(group.itemCount == 2)
    }

    @Test("Top subscription ranking compares converted monthly contributions")
    func topRankingUsesConvertedValues() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [
                item(title: "USD winner", amount: 20, currencyCode: "USD"),
                item(title: "Raw-number winner", amount: 1_000, currencyCode: "RUB")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        #expect(vm.screenState.topItems.first?.title == "USD winner")
        #expect(vm.screenState.topItems.first?.monthlyAmount == 1_800)
    }

    @Test("Category percentages are produced only from a complete total")
    func completePercentagesUseComparableTotal() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [
                item(title: "Video", amount: 10, currencyCode: "USD", category: .video),
                item(title: "Cloud", amount: 900, currencyCode: "RUB", category: .cloud)
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        let proportion = vm.screenState.categoryBreakdown.reduce(0.0) { $0 + $1.proportion }
        #expect(abs(proportion - 1.0) < 0.000_001)
    }

    @Test("Partial aggregation suppresses rankings percentages charts and trends")
    func partialSuppressesComparativeOutputs() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [
                item(title: "RUB", amount: 500, currencyCode: "RUB"),
                item(title: "GBP", amount: 100, currencyCode: "GBP")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        #expect(vm.screenState.categoryBreakdown.isEmpty)
        #expect(vm.screenState.providerBreakdown.isEmpty)
        #expect(vm.screenState.topItems.isEmpty)
        #expect(vm.screenState.monthlyProjections.isEmpty)
        #expect(vm.screenState.trendComparison == nil)
        #expect(vm.screenState.unusedMonthlyCost == nil)
    }

    @Test("Unused rows stay visible but their cost requires a complete monthly total")
    func unusedCostRequiresCompleteMonth() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let local = item(title: "Local", amount: 500, currencyCode: "RUB", usageStatus: .unused)
        let other = item(title: "Foreign", amount: 2, currencyCode: "EUR", usageStatus: .frequentlyUsed)
        let restored = snapshot(extraRates: ["EUR": 1], freshness: .stale(age: 25_200))
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot()), .success(restored)])
        let vm = viewModel(items: [local, other], preferences: fixture.repository, provider: provider)

        vm.load()
        await refresh(vm)
        let missing = try #require(vm.screenState.monthlyAggregation)
        #expect(missing.missingCurrencyCodes == ["EUR"])
        #expect(!missing.isComplete)
        #expect(vm.screenState.unusedItems.map(\.id) == [local.id])
        #expect(vm.screenState.unusedMonthlyCost == nil)
        #expect(vm.screenState.unusedAggregation == nil)

        vm.load(forceReload: true)
        await refresh(vm)
        let monthly = try #require(vm.screenState.monthlyAggregation)
        #expect(monthly.isComplete)
        #expect(monthly.total?.amount == 680)
        #expect(monthly.rateMetadata == SpendAggregationRateMetadata(snapshot: restored))
        #expect(vm.screenState.unusedItems.map(\.id) == [local.id])
        #expect(vm.screenState.unusedMonthlyCost == 500)
        let unused = try #require(vm.screenState.unusedAggregation)
        let localCost = try Money(amount: 500, currencyCode: "RUB")
        #expect(unused == .complete(total: localCost, rateMetadata: nil))
        #expect(vm.screenState.status(for: unused, active: false).lines.isEmpty)
        #expect(await provider.requests() == 2)
    }

    @Test("Trend comparison uses complete reporting-currency month values")
    func trendUsesComparableValues() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [item(title: "USD", amount: 10, currencyCode: "USD")],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        let trend = try #require(vm.screenState.trendComparison)
        #expect(trend.earlierTotal == 900)
        #expect(trend.laterTotal == 900)
        #expect(trend.delta == 0)
        #expect(trend.currencyCode == "RUB")
    }

    @Test("One Analytics revision loads one snapshot for every grouping")
    func oneRevisionUsesOneSnapshot() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [
                item(title: "USD A", amount: 10, currencyCode: "USD", category: .video),
                item(title: "USD B", amount: 20, currencyCode: "USD", category: .cloud)
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)
        await refresh(vm)

        #expect(await provider.requests() == 1)
        #expect(!vm.screenState.categoryBreakdown.isEmpty)
        #expect(!vm.screenState.providerBreakdown.isEmpty)
        #expect(!vm.screenState.monthlyProjections.isEmpty)
    }

    @Test("Reporting currency change starts a new complete revision")
    func reportingCurrencyChangeRecalculates() async throws {
        let fixture = try preferences(currencyCode: "RUB")
        defer { fixture.cleanUp() }
        let sharedSnapshot = snapshot()
        let provider = RecordingExchangeRateProvider(responses: [
            .success(sharedSnapshot),
            .success(sharedSnapshot)
        ])
        let vm = viewModel(
            items: [
                item(title: "RUB", amount: 900, currencyCode: "RUB"),
                item(title: "USD", amount: 10, currencyCode: "USD")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)
        let rubRevision = vm.aggregationRevision
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 1_800)

        fixture.save(currencyCode: "USD")
        vm.load(forceReload: true)
        await refresh(vm)

        #expect(vm.aggregationRevision > rubRevision)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 20)
        #expect(vm.screenState.monthlyAggregation?.total?.currencyCode == "USD")
        #expect(await provider.requests() == 2)
    }

    @Test("Obsolete asynchronous snapshot cannot overwrite a newer revision")
    func obsoleteSnapshotCannotOverwriteNewerRevision() async throws {
        let fixture = try preferences(currencyCode: "RUB")
        defer { fixture.cleanUp() }
        let provider = ControlledExchangeRateProvider()
        let vm = viewModel(
            items: [
                item(title: "RUB", amount: 900, currencyCode: "RUB"),
                item(title: "USD", amount: 10, currencyCode: "USD")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        let oldRevision = vm.aggregationRevision
        let oldTask = Task { await vm.refreshCurrencyAggregation(revision: oldRevision) }
        await provider.waitForRequests(1)

        fixture.save(currencyCode: "USD")
        vm.load(forceReload: true)
        let newRevision = vm.aggregationRevision
        let newTask = Task { await vm.refreshCurrencyAggregation(revision: newRevision) }
        await provider.waitForRequests(2)

        await provider.succeedRequest(at: 1, with: snapshot(rubRate: 100))
        await newTask.value
        await provider.succeedRequest(at: 0, with: snapshot(rubRate: 50))
        await oldTask.value

        #expect(vm.screenState.monthlyAggregation?.total?.currencyCode == "USD")
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 19)
        #expect(vm.screenState.monthlyProjections.allSatisfy { $0.total == 19 })
        #expect(await provider.requests() == 2)
    }

    @Test("Original item amount and currency remain authoritative")
    func originalItemRemainsUnchanged() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let original = item(title: "Original", amount: 12, currencyCode: "USD")
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [original],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        let navigationItem = try #require(vm.screenState.topItems.first?.navigationItem)
        #expect(navigationItem.amount == original.amount)
        #expect(navigationItem.currencyCode == original.currencyCode)
        #expect(vm.screenState.topItems.first?.monthlyAmount == 1_080)
    }

    @Test("Billing-cycle normalization happens before ranking and aggregation")
    func billingCycleNormalizationPrecedesRanking() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot(rubRate: 2))])
        let annual = item(title: "Annual", amount: 1_200, currencyCode: "USD", cycle: .annual)
        let monthly = item(title: "Monthly", amount: 300, currencyCode: "RUB")
        let vm = viewModel(
            items: [annual, monthly],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        let expectedAnnual = try annual.monthlyEquivalent * 2
        #expect(vm.screenState.topItems.first?.title == "Monthly")
        #expect(vm.screenState.topItems.first { $0.title == "Annual" }?.monthlyAmount == expectedAnnual)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 300 + expectedAnnual)
    }

    @Test("Forecast chart buckets use the shared converted snapshot")
    func forecastBucketsUseConvertedValues() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = viewModel(
            items: [
                item(title: "USD", amount: 10, currencyCode: "USD"),
                item(title: "RUB", amount: 100, currencyCode: "RUB")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        #expect(vm.screenState.monthlyProjections.count == 6)
        #expect(vm.screenState.monthlyProjections.allSatisfy { $0.total == 1_000 })
        #expect(await provider.requests() == 1)
    }
}

// MARK: - Canonical Six-Month Forecast

extension AnalyticsCurrencyAggregationTests {
    @Test("Current-obligation status policy is independent of fetchActive", arguments: ItemStatus.allCases)
    func currentObligationStatus(status: ItemStatus) throws {
        let source = try scheduledItem(status: status)
        let repository = ForecastRepository([source])
        let result = try GetAnalyticsCurrentObligations(repository: repository).execute(today: civil(2026, 10, 21))
        let included = [.active, .dueSoon, .dueToday, .overdue, .failed].contains(status)
        #expect(result.map(\.id) == (included ? [source.id] : []))
        #expect(repository.allReads == 1)
        #expect(repository.activeReads == 0)
        let unchangedActive = try GetActiveItems(repository: repository).execute()
        let active = [.active, .dueSoon, .dueToday, .trial].contains(status)
        #expect(unchangedActive.map(\.id) == (active ? [source.id] : []))
    }

    @Test("Current obligations have inclusive Gregorian lifecycle bounds", arguments: [
        (20, nil, true), (21, nil, true), (22, nil, false),
        (19, 20, false), (19, 21, true), (19, 22, true)
    ] as [(Int, Int?, Bool)])
    func currentObligationDates(startDay: Int, endDay: Int?, included: Bool) throws {
        var source = try scheduledItem()
        source.startDate = try canonical(2026, 10, startDay)
        source.endDate = try endDay.map { try canonical(2026, 10, $0) }
        source.autoRenew = endDay == nil
        let result = try GetAnalyticsCurrentObligations(repository: ForecastRepository([source]))
            .execute(today: civil(2026, 10, 21))
        #expect(result.map(\.id) == (included ? [source.id] : []))
    }

    @Test("Archived timestamps exclude otherwise active obligations")
    func currentObligationArchive() throws {
        var source = try scheduledItem()
        source.archivedAt = try canonical(2026, 10, 20)
        let result = try GetAnalyticsCurrentObligations(repository: ForecastRepository([source]))
            .execute(today: civil(2026, 10, 21))
        #expect(result.isEmpty)
    }

    @Test("Current-obligation repository failures remain errors")
    func currentObligationReadFailure() throws {
        let repository = ForecastRepository([])
        repository.readError = .unavailable
        do {
            _ = try GetAnalyticsCurrentObligations(repository: repository).execute(today: civil())
            Issue.record("Expected the repository error")
        } catch RateProviderError.unavailable {
            #expect(repository.allReads == 1)
        }
    }

    @Test("Library and Analytics normalize identical obligations with one fixed quotation")
    func libraryAndAnalyticsCurrentCostParity() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let now = try canonical(2026, 10, 21)
        let quote = ExchangeRateSnapshot(
            exchangeRates: ExchangeRates(base: "USD", date: try canonical(2026, 10, 20),
                                         rates: ["RUB": 90], fetchedAt: now),
            freshness: .fresh
        )
        let provider = RecordingExchangeRateProvider(responses: [.success(quote), .success(quote)])
        let local = try scheduledItem(amount: 600)
        var annual = try scheduledItem(cycle: .annual, amount: 120, currency: "USD")
        annual.nextChargeDate = try canonical(2026, 11, 15)
        var trial = try scheduledItem(cycle: .annual, amount: 200, status: .trial)
        trial.nextChargeDate = try canonical(2026, 10, 25)
        trial.trialEndDate = trial.nextChargeDate
        var future = try scheduledItem(amount: 400)
        future.startDate = try canonical(2026, 11, 1)
        future.nextChargeDate = future.startDate
        let repository = InMemoryRecurringItemRepository(items: [local, annual, trial, future])
        let analytics = AnalyticsViewModel(
            getCurrentObligations: GetAnalyticsCurrentObligations(repository: repository),
            getForecast: GetAnalyticsForecast(repository: repository),
            preferences: fixture.repository, exchangeRateProvider: provider,
            now: { now }, timeZone: { .gmt }
        )
        let library = LibraryViewModel(
            getLibraryItems: GetLibraryItems(repository: repository),
            deleteRecurringItem: DeleteRecurringItem(repository: repository),
            preferences: fixture.repository, exchangeRateProvider: provider,
            now: { now }, timeZone: { .gmt }
        )
        library.load()
        analytics.load()
        await library.refreshCurrencyAggregation(revision: library.aggregationRevision)
        await refresh(analytics)
        // 600 RUB/month + (120 USD/year / 12) × 90 RUB/USD.
        let expected = RecurringSpendAggregationResult.complete(
            total: try Money(amount: 1_500, currencyCode: "RUB"),
            rateMetadata: SpendAggregationRateMetadata(snapshot: quote)
        )
        #expect(library.summaryCount == 4)
        #expect(analytics.screenState.includedItemCount == 2)
        #expect(library.filteredMonthlyAggregation == expected)
        #expect(analytics.screenState.monthlyAggregation == expected)
        #expect(analytics.screenState.annualAggregation?.total?.amount == 18_000)
        // A proven trial renewal is still a scheduled charge in all three timelines.
        let day = try civil(2026, 10, 21)
        let plan = try await CurrentMonthSubscriptionPlanUseCase(repository: repository).execute(
            today: now, calendar: BillingCivilDay.calendar, reportingCurrencyCode: "RUB", exchangeRateSnapshot: quote
        )
        let calendar = try GetCalendarSchedule(repository: repository).execute(month: day, today: day)
        #expect(plan?.plannedTotal.amount == 800)
        #expect(calendar.occurrences.compactMap { $0.money?.amount } == [600, 200])
        #expect(analytics.screenState.forecastMonths.first?.completeTotal == 800)
        #expect(analytics.screenState.forecastMonths.count == 6)
    }

    @Test("Current obligations reject noncanonical billing-day inputs")
    func currentObligationInvalidDate() throws {
        var source = try scheduledItem()
        source.startDate = source.startDate.addingTimeInterval(3_600)
        #expect(throws: BillingCivilDayError.nonCanonicalDate(source.startDate)) {
            try GetAnalyticsCurrentObligations(repository: ForecastRepository([source])).execute(today: civil())
        }
    }

    @Test("Included count localizes text and regional numeric formatting", arguments: ["ru_RU", "en_US"])
    func includedCountLocalization(localeID: String) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let sources = try (0..<1_234).map { _ in try scheduledItem() }
        let vm = try scheduledViewModel(ForecastRepository(sources), preferences: fixture.repository)
        vm.load()
        let locale = Locale(identifier: localeID)
        let language = localeID == "ru_RU" ? "ru" : "en"
        let url = try #require(Bundle.main.url(forResource: language, withExtension: "lproj"))
        let bundle = try #require(Bundle(url: url))
        let number = 1_234.formatted(.number.locale(locale))
        #expect(vm.screenState.includedItemCount == 1_234)
        #expect(vm.screenState.includedCountLabel(locale: locale, bundle: bundle) ==
            (localeID == "ru_RU" ? "Учтено: \(number)" : "Included: \(number)"))
    }

    private func annualItem(_ id: UInt8 = 1, anchor: CivilDate,
                            status: ItemStatus = .active, amount: Decimal = 1_200) throws -> RecurringItem {
        let date = try BillingCivilDay.canonicalDate(for: anchor)
        return RecurringItem(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, id)),
            title: "Annual", amount: amount, currencyCode: "RUB", billingCycle: .annual,
            startDate: try canonical(2020, 1, 1), nextChargeDate: date, status: status)
    }

    @Test("Annual rows use the nearest canonical anniversary", arguments: [
        (2025, 10, 15, 2026, 10, 21, 2027, 10, 15),
        (2026, 11, 15, 2026, 10, 21, 2026, 11, 15),
        (2026, 10, 21, 2026, 10, 21, 2026, 10, 21),
        (2024, 2, 29, 2027, 3, 1, 2028, 2, 29),
        (2040, 11, 15, 2026, 10, 21, 2026, 11, 15)
    ])
    func annualCanonicalDates(_ ay: Int, _ am: Int, _ ad: Int, _ ty: Int, _ tm: Int, _ td: Int,
                              _ ey: Int, _ em: Int, _ ed: Int) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let source = try annualItem(anchor: civil(ay, am, ad))
        let vm = try scheduledViewModel(ForecastRepository([source]), preferences: fixture.repository,
                                         today: civil(ty, tm, td))
        vm.load()
        let row = try #require(vm.screenState.annualItems.first)
        #expect(row.chargeState == .found(try civil(ey, em, ed)))
        #expect(row.projectionError == nil)
        #expect(row.item.nextChargeDate == source.nextChargeDate)
        #expect(row.subtitle.contains("Просрочено") == false)
        if ty == ey && tm == em && td == ed { #expect(row.subtitle == String(localized: "Сегодня")) }
    }

    @Test("Annual finite bounds are inclusive and absence stays visible", arguments: [14, 15])
    func annualFiniteResult(endDay: Int) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        var source = try annualItem(anchor: civil(2025, 11, 15))
        source.autoRenew = false
        source.endDate = try canonical(2026, 11, endDay)
        let vm = try scheduledViewModel(ForecastRepository([source]), preferences: fixture.repository)
        vm.load()
        let row = try #require(vm.screenState.annualItems.first)
        #expect(row.chargeState == (endDay == 15 ? .found(try civil(2026, 11, 15)) : .absent))
        #expect(row.projectionError == nil)
        if endDay == 14 { #expect(row.subtitle == String(localized: "analytics.annual.notScheduled")) }
    }

    @Test("Trial stays outside normalized annual rows while forecast retains its semantics", arguments: [true, false])
    func annualTrialResult(provenCharge: Bool) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        var source = try annualItem(anchor: civil(2026, 11, 15), status: .trial)
        source.startDate = try canonical(2026, 10, 1)
        source.trialEndDate = try canonical(2026, 11, provenCharge ? 15 : 14)
        let vm = try scheduledViewModel(ForecastRepository([source]), preferences: fixture.repository)
        vm.load()
        #expect(vm.screenState.annualItems.isEmpty)
        #expect(vm.screenState.includedItemCount == 0)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 0)
        if provenCharge {
            #expect(vm.screenState.forecastMonths[1].schedule.eventCount == 2)
            #expect(vm.screenState.forecastMonths[1].schedule.charges.count == 1)
        } else {
            #expect(vm.screenState.forecastMonths[1].schedule.monetaryCompleteness == .unavailable)
            #expect(vm.screenState.forecastMonths[1].schedule.charges.isEmpty)
            #expect(vm.screenState.forecastMonths[1].schedule.eventCount == 1)
        }
    }

    @Test("Annual rows sort by projected dates then error and absence with UUID ties")
    func annualProjectedOrdering() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let september = try annualItem(3, anchor: civil(2020, 9, 1))
        let november2 = try annualItem(2, anchor: civil(2026, 11, 15))
        let november1 = try annualItem(1, anchor: civil(2026, 11, 15))
        var error2 = try annualItem(5, anchor: civil(2026, 11, 15))
        error2.autoRenew = false
        var error1 = try annualItem(4, anchor: civil(2026, 11, 15))
        error1.autoRenew = false
        var absent2 = try annualItem(7, anchor: civil(2025, 11, 15))
        absent2.endDate = try canonical(2026, 10, 31)
        var absent1 = try annualItem(6, anchor: civil(2025, 11, 15))
        absent1.endDate = try canonical(2026, 10, 31)
        let vm = try scheduledViewModel(ForecastRepository([absent2, error2, september, november2,
                                                            absent1, november1, error1]), preferences: fixture.repository)
        vm.load()
        #expect(vm.screenState.annualItems.map(\.id) == [november1, november2, september, error1, error2, absent1, absent2].map(\.id))
        #expect(vm.screenState.annualItems.map(\.chargeState) == [
            .found(try civil(2026, 11, 15)), .found(try civil(2026, 11, 15)), .found(try civil(2027, 9, 1)),
            .unavailable, .unavailable, .absent, .absent
        ])
    }

    @Test("Normalized sections share current non-trial membership and leave forecast intact")
    func annualMembershipAndOtherSections() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        var sources = try ItemStatus.allCases.enumerated().map { index, status in
            try annualItem(UInt8(index + 1), anchor: civil(2026, 11, 15), status: status)
        }
        let active = sources.filter { [.active, .dueSoon, .dueToday, .overdue, .failed].contains($0.status) }
        for index in sources.indices {
            sources[index].usageStatus = .unused
            sources[index].category = .music
        }
        let monthly = try scheduledItem()
        sources.append(monthly)
        let repository = ForecastRepository(sources)
        let vm = try scheduledViewModel(repository, preferences: fixture.repository)
        vm.load()
        #expect(Set(vm.screenState.annualItems.map(\.id)) == Set(active.map(\.id)))
        #expect(repository.activeReads == 0)
        #expect(repository.allReads == 2)
        #expect(vm.screenState.summary.activeItemCount == active.count + 1)
        #expect(vm.screenState.summary.monthlyTotal == (try active.reduce(Decimal(100)) { try $0 + $1.monthlyEquivalent }))
        #expect(vm.screenState.includedItemCount == active.count + 1)
        #expect(vm.screenState.topItems.count == 5)
        #expect(Set(vm.screenState.topItems.map(\.id)).isSubset(of: Set((active + [monthly]).map(\.id))))
        #expect(Set(vm.screenState.unusedItems.map(\.id)) == Set(active.map(\.id)))
        #expect(vm.screenState.categoryBreakdown.first { $0.category == .music }?.itemCount == active.count)
        #expect(vm.screenState.unusedMonthlyCost == (try active.reduce(Decimal.zero) { try $0 + $1.monthlyEquivalent }))
        let expected = try forecast(sources, today: civil(2026, 10, 21))
        #expect(vm.screenState.forecastMonths.map(\.schedule) == expected)
    }

    @Test("Annual civil dates and countdowns are timezone stable", arguments: ["Pacific/Kiritimati", "America/Los_Angeles"])
    func annualTimezoneStability(zoneID: String) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let source = try annualItem(anchor: civil(2025, 11, 15))
        let zone = try #require(TimeZone(identifier: zoneID))
        let vm = try scheduledViewModel(ForecastRepository([source]), preferences: fixture.repository, zone: zone)
        vm.load()
        let row = try #require(vm.screenState.annualItems.first)
        #expect(row.chargeState == .found(try civil(2026, 11, 15)))
        #expect(vm.screenState.includedItemCount == 1)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == (try source.monthlyEquivalent))
        let formatter = PresentationLocale.dateFormatter(template: "d MMMM", calendar: BillingCivilDay.calendar)
        formatter.timeZone = .gmt
        let dateText = formatter.string(from: try canonical(2026, 11, 15))
        #expect(row.subtitle == String(localized: "Через \(25) дн. — \(dateText)"))
    }

    private final class ForecastRepository: RecurringItemRepository {
        var items: [RecurringItem]
        var allReads = 0
        var categoryReads = 0
        var idReads = 0
        var activeReads = 0
        var readError: RateProviderError?
        init(_ items: [RecurringItem]) { self.items = items }
        func fetchAll() throws -> [RecurringItem] {
            allReads += 1
            if let readError { throw readError }
            return items
        }
        func fetchActive() throws -> [RecurringItem] {
            activeReads += 1
            return items.filter {
                [.active, .dueSoon, .dueToday, .trial].contains($0.status) && $0.archivedAt == nil
            }
        }
        func fetchUpcoming(within days: Int, from date: Date) throws -> [RecurringItem] { [] }
        func fetchByCategory(_ category: ItemCategory) throws -> [RecurringItem] {
            categoryReads += 1
            return []
        }
        func fetch(id: UUID) throws -> RecurringItem? {
            idReads += 1
            return items.first { $0.id == id }
        }
        func save(_ item: RecurringItem) throws {}
        func update(_ item: RecurringItem) throws {}
        func delete(id: UUID) throws {}
        func saveAll(_ items: [RecurringItem]) throws {}
        func deleteAll() throws {}
    }

    private func civil(_ year: Int = 2026, _ month: Int = 10, _ day: Int = 1) throws -> CivilDate {
        try CivilDate(year: year, month: month, day: day)
    }

    private func canonical(_ year: Int = 2026, _ month: Int = 10, _ day: Int = 1) throws -> Date {
        try BillingCivilDay.canonicalDate(for: civil(year, month, day))
    }

    private func scheduledItem(cycle: BillingCycle = .monthly, amount: Decimal = 100,
                               status: ItemStatus = .active, currency: String = "RUB") throws -> RecurringItem {
        RecurringItem(title: "Schedule", amount: amount, currencyCode: currency, billingCycle: cycle,
                      startDate: try canonical(), nextChargeDate: try canonical(2026, 10, 15), status: status)
    }

    private func forecast(_ items: [RecurringItem], today: CivilDate? = nil) throws -> [AnalyticsForecastMonth] {
        try GetAnalyticsForecast(repository: ForecastRepository(items)).execute(today: today ?? civil())
    }

    private func chargeDates(_ months: [AnalyticsForecastMonth]) throws -> [CivilDate] {
        try months.flatMap(\.charges).map { try BillingCivilDay.civilDate(fromCanonicalDate: $0.date) }
    }

    private func scheduledViewModel(_ repository: ForecastRepository, preferences: UserPreferencesRepository,
                                    today: CivilDate? = nil, zone: TimeZone = .gmt,
                                    provider: any ExchangeRateProvider = StaticExchangeRateProvider()) throws -> AnalyticsViewModel {
        let today = try today ?? civil(2026, 10, 21)
        var local = BillingCivilDay.calendar
        local.timeZone = zone
        let instant = try #require(local.date(from: DateComponents(
            year: today.year, month: today.month, day: today.day, hour: 12
        )))
        return AnalyticsViewModel(getCurrentObligations: GetAnalyticsCurrentObligations(repository: repository),
                                  getForecast: GetAnalyticsForecast(repository: repository),
                                  preferences: preferences, exchangeRateProvider: provider,
                                  now: { instant }, timeZone: { zone })
    }

    @Test("Forecast presentation retains six equal Decimals and real zero months", arguments: [false, true])
    func forecastPresentationRetainsMonthlyAmounts(annual: Bool) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let amount = try #require(Decimal(string: "7890.07697"))
        let subscription = try scheduledItem(cycle: annual ? .annual : .monthly, amount: amount)
        let vm = try scheduledViewModel(ForecastRepository([subscription]), preferences: fixture.repository,
                                         today: civil())
        vm.load()
        #expect(vm.error == nil)
        let projections = vm.screenState.monthlyProjections
        let expected = annual ? [amount, 0, 0, 0, 0, 0] : Array(repeating: amount, count: 6)
        #expect(projections.map(\.total) == expected)
        #expect(projections.map(\.total) == vm.screenState.forecastMonths.compactMap(\.completeTotal))
        #expect(Set(projections.map(\.month)).count == 6)
    }

    @Test("Quarterly forecast uses monetary occurrences, not monthly equivalents")
    func quarterlyCanonicalAmounts() throws {
        let months = try forecast([scheduledItem(cycle: .quarterly, amount: 600)])
        #expect(months.map { $0.charges.reduce(Decimal.zero) { $0 + $1.amount } } == [600, 0, 0, 600, 0, 0])
        #expect(try chargeDates(months) == [civil(2026, 10, 15), civil(2027, 1, 15)])
        #expect(try months.map { try BillingCivilDay.civilDate(fromCanonicalDate: $0.range.lowerBound) }
                == [civil(2026, 10), civil(2026, 11), civil(2026, 12), civil(2027, 1), civil(2027, 2), civil(2027, 3)])
        #expect(months.last?.range.upperBound == (try canonical(2027, 4)))
    }

    @Test("Elapsed current-month days remain scheduled occurrences")
    func monthlyIncludesElapsedDays() throws {
        let months = try forecast([scheduledItem()], today: civil(2026, 10, 21))
        #expect(try chargeDates(months) == (10...15).map {
            try civil($0 <= 12 ? 2026 : 2027, $0 <= 12 ? $0 : $0 - 12, 15)
        })
        #expect(months.allSatisfy { $0.charges.map(\.amount) == [100] })
    }

    @Test("Weekly forecast preserves every monetary occurrence")
    func weeklyCountsEveryCharge() throws {
        var item = try scheduledItem(cycle: .weekly)
        item.nextChargeDate = try canonical()
        let months = try forecast([item])
        #expect(months.map { $0.charges.count } == [5, 4, 5, 4, 4, 4])
        #expect(try chargeDates([months[0]]) == [1, 8, 15, 22, 29].map { try civil(2026, 10, $0) })
        #expect(months[0].charges.reduce(Decimal.zero) { $0 + $1.amount } == 500)
    }

    @Test("Annual forecast contains the full charge only in its occurrence month")
    func annualFullOccurrence() throws {
        var item = try scheduledItem(cycle: .annual, amount: 1_200)
        item.nextChargeDate = try canonical(2026, 12, 15)
        let months = try forecast([item])
        #expect(months.map { $0.charges.reduce(Decimal.zero) { $0 + $1.amount } } == [0, 0, 1_200, 0, 0, 0])
        #expect(try chargeDates(months) == [civil(2026, 12, 15)])
    }

    @Test("Month-end forecast retains the original January 31 anchor")
    func monthEndRecovery() throws {
        var item = try scheduledItem()
        item.startDate = try canonical(2026, 1)
        item.nextChargeDate = try canonical(2026, 1, 31)
        let months = try forecast([item], today: civil(2026, 1, 20))
        #expect(try chargeDates(months) == [civil(2026, 1, 31), civil(2026, 2, 28), civil(2026, 3, 31),
                                            civil(2026, 4, 30), civil(2026, 5, 31), civil(2026, 6, 30)])
    }

    @Test("Leap-day annual forecast recovers the original leap day", arguments: [2027, 2028])
    func leapDayRecovery(year: Int) throws {
        var item = try scheduledItem(cycle: .annual)
        item.startDate = try canonical(2024, 2)
        item.nextChargeDate = try canonical(2024, 2, 29)
        #expect(try chargeDates(forecast([item], today: civil(year, 2))) == [civil(year, 2, year == 2028 ? 29 : 28)])
    }

    @Test("Same-day occurrences from separate items are never collapsed")
    func sameDayChargesRemainSeparate() throws {
        let first = try scheduledItem(amount: 100)
        let second = try scheduledItem(amount: 250)
        let months = try forecast([first, second])
        #expect(months.allSatisfy { $0.charges.count == 2 && $0.charges.reduce(Decimal.zero) { $0 + $1.amount } == 350 })
    }

    @Test("Forecast lifecycle eligibility follows the projector", arguments: ItemStatus.allCases.filter { $0 != .trial })
    func canonicalLifecycle(status: ItemStatus) throws {
        let item = try scheduledItem(status: status)
        let months = try forecast([item])
        let included = [.active, .dueSoon, .dueToday, .overdue, .failed].contains(status)
        #expect(months.flatMap(\.charges).count == (included ? 6 : 0))
        #expect(months.allSatisfy { $0.monetaryCompleteness == .complete })
    }

    @Test("Trial boundary is not an extra monetary charge")
    func trialBoundaryDistinctFromCharge() throws {
        var item = try scheduledItem(status: .trial)
        item.trialEndDate = item.nextChargeDate
        let months = try forecast([item])
        #expect(months[0].eventCount == 2)
        #expect(months[0].charges.count == 1)
        #expect(months[0].charges.first?.amount == 100)
        item.nextChargeDate = try canonical(2026, 10, 16)
        let unknown = try forecast([item])
        #expect(unknown[0].eventCount == 1)
        #expect(unknown.flatMap(\.charges).isEmpty)
        #expect(unknown.allSatisfy { $0.monetaryCompleteness == .unavailable })
    }

    @Test("Finite bounds include start and end, but not later occurrences")
    func finiteBoundsInclusive() throws {
        var item = try scheduledItem()
        item.startDate = try canonical(2026, 11, 15)
        item.autoRenew = false
        item.endDate = try canonical(2026, 12, 15)
        #expect(try chargeDates(forecast([item])) == [civil(2026, 11, 15), civil(2026, 12, 15)])
        #expect(try forecast([item], today: civil(2027, 1)).flatMap(\.charges).isEmpty)
    }

    @Test("Six-month boundary is stable in positive and negative local timezones",
          arguments: ["Pacific/Kiritimati", "America/Los_Angeles"])
    func forecastCivilTimezoneStability(zoneID: String) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let zone = try #require(TimeZone(identifier: zoneID))
        let vm = try scheduledViewModel(ForecastRepository([scheduledItem()]), preferences: fixture.repository,
                                         today: civil(2026, 10, 1), zone: zone)
        vm.load()
        #expect(vm.error == nil)
        #expect(vm.screenState.monthlyProjections.map(\.month) == (try forecast([scheduledItem()]).map { $0.range.lowerBound }))
        #expect(vm.screenState.monthlyProjections.map(\.total) == [100, 100, 100, 100, 100, 100])
    }

    @Test("Forecast and current-obligation snapshots each fetch once and retain their calculations")
    func forecastPopulationAndSummaryRemainIndependent() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let repository = try ForecastRepository([scheduledItem(cycle: .quarterly, amount: 600),
                                                 scheduledItem(status: .overdue), scheduledItem(status: .failed)])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository)
        vm.load()
        #expect(repository.allReads == 2)
        #expect(repository.activeReads == 0)
        #expect(vm.screenState.includedItemCount == 3)
        let expected = try repository.items.reduce(Decimal.zero) { try $0 + $1.monthlyEquivalent }
        #expect(vm.screenState.monthlyAggregation?.total?.amount == expected)
        #expect(vm.screenState.summary.yearlyProjection == expected * 12)
        #expect(vm.screenState.topItems.count == 3)
        #expect(vm.screenState.monthlyProjections.map(\.total) == [800, 200, 200, 800, 200, 200])
        let originalAnchor = repository.items[0].nextChargeDate
        await refresh(vm)
        #expect(repository.allReads == 2)
        #expect(repository.items[0].nextChargeDate == originalAnchor)
        repository.items.removeLast()
        vm.load(forceReload: true)
        #expect(repository.allReads == 4)
        #expect(vm.screenState.monthlyProjections[0].total == 700)
    }

    @Test("Forecast-only conversion carries its own stale provenance and unions missing currencies")
    func forecastProvenanceAcrossMonths() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        func futureTrial(_ month: Int, _ currency: String) throws -> RecurringItem {
            var trial = try scheduledItem(cycle: .annual, status: .trial, currency: currency)
            trial.nextChargeDate = try canonical(month == 1 ? 2027 : 2026, month, 15)
            trial.trialEndDate = trial.nextChargeDate
            return trial
        }
        let acquired = try canonical(2026, 10, 20)
        let stale = ExchangeRateSnapshot(
            exchangeRates: ExchangeRates(base: "USD", date: acquired.addingTimeInterval(-3_600),
                                         rates: ["RUB": 90], fetchedAt: acquired),
            freshness: .stale(age: 25_200)
        )
        let provider = RecordingExchangeRateProvider(responses: [.success(stale)])
        let repository = try ForecastRepository([
            futureTrial(11, "USD"), futureTrial(12, "GBP"), futureTrial(1, "EUR")
        ])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        vm.load()
        await refresh(vm)
        let state = vm.screenState
        #expect(state.monthlyAggregation?.rateMetadata == nil)
        #expect(state.forecastMonths.count == 6)
        #expect(state.forecastMonths.compactMap { $0.aggregation.rateMetadata } == [SpendAggregationRateMetadata(snapshot: stale)])
        #expect(state.forecastFXResult?.metadata?.freshness == .stale(age: 25_200))
        let gaps = state.forecastMonths.map { $0.aggregation.missingCurrencyCodes }
        #expect(gaps == [[], [], ["GBP"], ["EUR"], [], []])
        #expect(state.forecastMissingCurrencyCodes == ["EUR", "GBP"])
        #expect(state.forecastFXResult?.completeness == .partial)
        #expect(state.monthlyProjections.isEmpty)
        #expect(state.trendComparison == nil)
    }

    @Test("Forecast-only foreign charges request FX and retain incomplete results")
    func forecastOnlyCurrenciesAndMissingRates() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        var trial = try scheduledItem(status: .trial, currency: "GBP")
        trial.trialEndDate = trial.nextChargeDate
        let repository = ForecastRepository([trial])
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot())])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        vm.load()
        await refresh(vm)
        #expect(await provider.requests() == 1)
        #expect(repository.allReads == 2)
        #expect(vm.screenState.summary.activeItemCount == 0)
        #expect(vm.screenState.isEmpty == false)
        #expect(vm.screenState.monthlyProjections.isEmpty)
        #expect(vm.screenState.forecastMonths.count == 6)
        #expect(vm.screenState.status(for: vm.screenState.monthlyAggregation, active: false).lines.isEmpty)
        #expect(vm.screenState.forecastStatus(active: false).lines.contains { $0.contains("GBP") })
        #expect(vm.screenState.forecastMonths.allSatisfy {
            $0.aggregation.total == nil && $0.aggregation.missingCurrencyCodes == ["GBP"] && $0.completeTotal == nil
        })
    }

    @Test("Partial forecast is retained distinctly from a complete total")
    func partialForecastRetainsKnownMoney() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let repository = try ForecastRepository([scheduledItem(), scheduledItem(currency: "GBP")])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository)
        vm.load()
        #expect(vm.screenState.monthlyProjections.isEmpty)
        #expect(vm.screenState.forecastMonths.allSatisfy {
            $0.aggregation.isComplete == false && $0.aggregation.total?.amount == 100
                && $0.aggregation.missingCurrencyCodes == ["GBP"] && $0.completeTotal == nil
        })
    }

    @Test("Unknown trial money never becomes a complete zero forecast")
    func unavailableScheduleIsNotZero() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        var item = try scheduledItem(status: .trial)
        item.trialEndDate = try canonical(2026, 10, 14)
        let vm = try scheduledViewModel(ForecastRepository([item]), preferences: fixture.repository)
        vm.load()
        #expect(vm.screenState.forecastMonths.count == 6)
        #expect(vm.screenState.forecastMonths.allSatisfy { $0.completeTotal == nil })
        #expect(vm.screenState.monthlyProjections.isEmpty)
    }

    @Test("Repository failure is surfaced rather than replaced with an empty forecast")
    func forecastReadFailurePropagates() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let repository = ForecastRepository([])
        repository.readError = .unavailable
        let vm = try scheduledViewModel(repository, preferences: fixture.repository)
        vm.load()
        #expect(vm.error != nil)
        #expect(vm.isLoaded == false)
    }

    @Test("Cancelled FX response cannot complete the forecast")
    func cancelledForecastFXIsIgnored() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = ControlledExchangeRateProvider()
        let repository = try ForecastRepository([scheduledItem(status: .failed, currency: "USD")])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        vm.load()
        let revision = vm.aggregationRevision
        let task = Task { await vm.refreshCurrencyAggregation(revision: revision) }
        await provider.waitForRequests(1)
        #expect(vm.isRefreshingFX)
        task.cancel()
        await provider.succeedRequest(at: 0, with: snapshot())
        await task.value
        #expect(!vm.isRecalculating)
        #expect(vm.screenState.fxResult?.isPreview == true)
        #expect(vm.screenState.monthlyProjections.isEmpty)
        #expect(vm.screenState.forecastMonths.allSatisfy { $0.aggregation.isComplete == false })
        #expect(repository.allReads == 2)
    }

    @Test("Reload reads changed subscriptions, reporting currency and forecast without unnecessary FX")
    func pullRefreshReloadsSourceAndPreferences() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [])
        let original = try scheduledItem(amount: 100)
        let repository = ForecastRepository([original])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        await vm.refresh(sourceIdentity: sourceIdentity)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 100)

        let replacement = try scheduledItem(amount: 250, currency: "USD")
        repository.items = [replacement]
        fixture.save(currencyCode: "USD")
        await vm.refresh(sourceIdentity: sourceIdentity)

        #expect(vm.screenState.defaultCurrency == "USD")
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 250)
        #expect(vm.screenState.annualAggregation?.total?.amount == 3_000)
        #expect(vm.screenState.topItems.map(\.id) == [replacement.id])
        #expect(vm.screenState.categoryBreakdown.map(\.monthlyTotal) == [250])
        #expect(vm.screenState.monthlyProjections.map(\.total) == Array(repeating: 250, count: 6))
        #expect(repository.allReads == 4)
        #expect(await provider.requests() == 0)
    }

    @Test("Analytics retains the confirmed amount and quote until a replacement calculation completes")
    func retainPublishedQuoteDuringRefresh() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = ControlledExchangeRateProvider()
        let repository = try ForecastRepository([scheduledItem(amount: 10, currency: "USD")])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        let initial = Task { await vm.refresh(sourceIdentity: sourceIdentity) }
        await provider.waitForRequests(1)
        let stale = snapshot(freshness: .stale(age: 21_600))
        await provider.succeedRequest(at: 0, with: stale)
        await initial.value
        let previous = vm.screenState.monthlyAggregation
        #expect(previous?.total?.amount == 900)
        #expect(previous?.rateMetadata == SpendAggregationRateMetadata(snapshot: stale))

        let reload = Task { await vm.refresh(sourceIdentity: sourceIdentity) }
        await provider.waitForRequests(2)
        #expect(vm.isRefreshingFX)
        #expect(vm.screenState.monthlyAggregation == previous)
        let retained = vm.screenState.status(for: vm.screenState.monthlyAggregation, active: vm.isRecalculating)
        #expect(retained.showsAmount && retained.isPending)
        #expect(retained.lines.last == MetricStatus(previous).lines.last)
        #expect(vm.screenState.fxResult?.isPreview == false)
        await provider.succeedRequest(at: 1, with: snapshot(rubRate: 95))
        await reload.value
        #expect(!vm.isRecalculating)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 950)
        #expect(vm.screenState.fxResult?.metadata?.freshness == .fresh)
    }

    @Test("Refresh and concurrent caller await one delayed FX result")
    func pullRefreshConcurrentCallersAwaitFX() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = ControlledExchangeRateProvider()
        let repository = try ForecastRepository([scheduledItem(amount: 10, currency: "USD")])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        var ownerFinished = false
        let owner = Task {
            await vm.refresh(sourceIdentity: sourceIdentity)
            ownerFinished = true
            #expect(vm.screenState.monthlyAggregation?.total?.amount == 900)
        }
        await provider.waitForRequests(1)
        #expect(!ownerFinished)
        #expect(vm.isRefreshingFX)
        #expect(vm.screenState.fxResult?.isPreview == true)
        #expect(vm.screenState.monthlyAggregation?.total == nil)

        let revision = vm.aggregationRevision
        let (entered, entry) = AsyncStream<Void>.makeStream()
        var joinedFinished = false
        let joined = Task {
            entry.yield(())
            entry.finish()
            await vm.refreshCurrencyAggregation(revision: revision)
            joinedFinished = true
            #expect(vm.screenState.monthlyAggregation?.total?.amount == 900)
        }
        var iterator = entered.makeAsyncIterator()
        _ = await iterator.next()
        #expect(!joinedFinished)
        #expect(!ownerFinished)
        await provider.succeedAllRequests(with: snapshot())
        await owner.value
        await joined.value

        #expect(ownerFinished && joinedFinished)
        #expect(!vm.isRecalculating)
        #expect(vm.screenState.fxResult?.isPreview == false)
        #expect(vm.screenState.monthlyProjections.map(\.total) == Array(repeating: 900, count: 6))
        #expect(await provider.requests() == 1)
    }

    @Test("Concurrent public refresh calls share one reload and FX result")
    func concurrentPublicRefreshesCoalesce() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = ControlledExchangeRateProvider()
        let repository = try ForecastRepository([scheduledItem(amount: 10, currency: "USD")])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        let first = Task { await vm.refresh(sourceIdentity: sourceIdentity) }
        await provider.waitForRequests(1)
        let revision = vm.aggregationRevision

        let (entered, entry) = AsyncStream<Void>.makeStream()
        let second = Task {
            entry.yield(())
            entry.finish()
            await vm.refresh(sourceIdentity: sourceIdentity)
            #expect(vm.screenState.monthlyAggregation?.total?.amount == 900)
        }
        var iterator = entered.makeAsyncIterator()
        _ = await iterator.next()
        #expect(vm.aggregationRevision == revision)
        #expect(repository.allReads == 2)

        await provider.succeedAllRequests(with: snapshot())
        await first.value
        await second.value
        #expect(await provider.requests() == 1)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 900)

        repository.items = try [scheduledItem(amount: 20, currency: "USD")]
        await vm.refresh(sourceIdentity: sourceIdentity)
        #expect(vm.aggregationRevision > revision)
        #expect(repository.allReads == 4)
        #expect(await provider.requests() == 2)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 1_800)
    }

    @Test("Cancelling the initiating waiter preserves FX for a remaining waiter")
    func cancellingInitiatorPreservesSharedFX() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = ControlledExchangeRateProvider()
        let repository = try ForecastRepository([scheduledItem(amount: 10, currency: "USD")])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        let first = Task { await vm.refresh(sourceIdentity: sourceIdentity) }
        await provider.waitForRequests(1)
        let revision = vm.aggregationRevision

        let (entered, entry) = AsyncStream<Void>.makeStream()
        var secondFinished = false
        let second = Task {
            entry.yield(())
            entry.finish()
            await vm.refreshCurrencyAggregation(revision: revision)
            secondFinished = true
            #expect(vm.screenState.monthlyAggregation?.total?.amount == 900)
        }
        var iterator = entered.makeAsyncIterator()
        _ = await iterator.next()
        first.cancel()
        await first.value
        #expect(!secondFinished)
        #expect(await provider.isPending(0))

        await provider.succeedAllRequests(with: snapshot())
        await second.value
        #expect(secondFinished)
        #expect(await provider.requests() == 1)
        #expect(repository.allReads == 2)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == 900)
    }

    // Supersession releases the public waiter before the suspended worker returns.
    // The worker inherits this binding, so the stream ends only after its defer runs.
    private final class RefreshLifetime: Sendable {
        @TaskLocal static var current: RefreshLifetime?
        private let completion: AsyncStream<Void>.Continuation

        init(_ completion: AsyncStream<Void>.Continuation) {
            self.completion = completion
        }

        deinit { completion.finish() }
    }

    @Test("Only the replacement source owns Analytics FX activity", .timeLimit(.minutes(1)), arguments: [false, true])
    func replacementOwnsFXActivity(requiresFX: Bool) async throws {
        let fixture = try preferences(currencyCode: "RUB")
        defer { fixture.cleanUp() }
        let provider = ControlledExchangeRateProvider()
        let repository = try ForecastRepository([scheduledItem(amount: 10, currency: "USD")])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        let (finished, completion) = AsyncStream<Void>.makeStream()
        let original = Task {
            await RefreshLifetime.$current.withValue(RefreshLifetime(completion)) {
                await vm.refresh(sourceIdentity: sourceIdentity)
            }
        }
        await provider.waitForRequests(1)
        let originalRevision = vm.aggregationRevision
        #expect(vm.isRecalculating)
        #expect(vm.isRefreshingFX)

        repository.items = try [scheduledItem(amount: 20, currency: requiresFX ? "USD" : "RUB")]
        let identity = AnalyticsViewModel.SourceIdentity(itemsVersion: 1, temporalRevision: 0)
        let replacement = Task { await vm.refresh(sourceIdentity: identity) }
        if requiresFX {
            await provider.waitForRequests(2)
        } else {
            await replacement.value
        }
        await original.value
        #expect(vm.aggregationRevision > originalRevision)
        #expect(await provider.isPending(0))
        #expect(vm.isRecalculating == requiresFX)
        #expect(vm.isRefreshingFX == requiresFX)
        if !requiresFX {
            #expect(vm.screenState.fxResult == nil)
            #expect(vm.screenState.monthlyAggregation?.total?.amount == 20)
        }

        await provider.succeedRequest(at: 0, with: snapshot(rubRate: 50))
        for await _ in finished { Issue.record("Unexpected completion payload") }
        #expect(vm.isRecalculating == requiresFX)
        #expect(vm.isRefreshingFX == requiresFX)
        if requiresFX {
            #expect(await provider.isPending(1))
            #expect(vm.screenState.monthlyAggregation?.total == nil)
            await provider.succeedRequest(at: 1, with: snapshot(rubRate: 100))
            await replacement.value
        }
        #expect(!vm.isRecalculating)
        #expect(!vm.isRefreshingFX)
        #expect(vm.screenState.monthlyAggregation?.total?.amount == (requiresFX ? 2_000 : 20))
        #expect(await provider.requests() == (requiresFX ? 2 : 1))
    }

    @Test("Superseded refresh finishes before late FX and cannot publish obsolete results", arguments: [false, true])
    func pullRefreshSupersededOrCancelled(cancelFirst: Bool) async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = ControlledExchangeRateProvider()
        let repository = try ForecastRepository([scheduledItem(amount: 10, currency: "USD")])
        let vm = try scheduledViewModel(repository, preferences: fixture.repository, provider: provider)
        let obsolete = Task {
            await vm.refresh(sourceIdentity: sourceIdentity)
            #expect(await provider.isPending(0))
        }
        await provider.waitForRequests(1)
        if cancelFirst { obsolete.cancel() }
        let oldRevision = vm.aggregationRevision
        repository.items = try [scheduledItem(amount: 20, currency: "USD")]
        let updatedIdentity = AnalyticsViewModel.SourceIdentity(itemsVersion: 1, temporalRevision: 0)
        let replacement = Task { await vm.refresh(sourceIdentity: updatedIdentity) }
        await provider.waitForRequests(2)
        #expect(vm.aggregationRevision > oldRevision)
        let replacing = vm.screenState.status(for: vm.screenState.monthlyAggregation, active: vm.isRecalculating)
        #expect(!replacing.showsAmount)
        #expect(replacing.isPending)
        #expect(repository.allReads == 4)

        await provider.succeedRequest(at: 1, with: snapshot(rubRate: 100))
        await replacement.value
        await provider.succeedRequest(at: 0, with: snapshot(rubRate: 50))
        await obsolete.value

        #expect(vm.screenState.monthlyAggregation?.total?.amount == 2_000)
        let final = vm.screenState.status(for: vm.screenState.monthlyAggregation, active: vm.isRecalculating)
        #expect(final.showsAmount && final.lines.isEmpty)
        #expect(vm.screenState.monthlyProjections.map(\.total) == Array(repeating: 2_000, count: 6))
        #expect(await provider.requests() == 2)
    }

    @Test("Partial, unavailable and stale FX terminate refresh with truthful diagnostics", arguments: ["partial", "unavailable", "stale"])
    func pullRefreshTerminalDiagnostics(kind: String) async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let subscriptions: [RecurringItem]
        let response: RateResponse
        switch kind {
        case "partial":
            subscriptions = try [scheduledItem(amount: 500), scheduledItem(amount: 10, currency: "GBP")]
            response = .success(snapshot())
        case "unavailable":
            subscriptions = try [scheduledItem(amount: 10, currency: "GBP")]
            response = .failure(.unavailable)
        default:
            subscriptions = try [scheduledItem(amount: 10, currency: "USD")]
            response = .success(snapshot(freshness: .stale(age: 28_800)))
        }
        let provider = RecordingExchangeRateProvider(responses: [response])
        let vm = try scheduledViewModel(ForecastRepository(subscriptions), preferences: fixture.repository, provider: provider)
        await vm.refresh(sourceIdentity: sourceIdentity)
        await vm.refreshCurrencyAggregation(revision: vm.aggregationRevision)

        #expect(!vm.isRecalculating)
        #expect(vm.screenState.fxResult?.isPreview == false)
        switch kind {
        case "partial":
            #expect(vm.screenState.fxResult?.completeness == .partial)
            guard case let .partial(total, codes, _) = vm.screenState.monthlyAggregation else {
                Issue.record("Expected partial aggregation")
                return
            }
            #expect(total.amount == 500)
            #expect(codes == ["GBP"])
            #expect(vm.screenState.monthlyProjections.isEmpty)
        case "unavailable":
            #expect(vm.screenState.fxResult?.completeness == .unavailable)
            guard case let .unavailable(_, codes, _, _) = vm.screenState.monthlyAggregation else {
                Issue.record("Expected unavailable aggregation")
                return
            }
            #expect(codes == ["GBP"])
            #expect(vm.screenState.monthlyAggregation?.total == nil)
            #expect(vm.screenState.monthlyProjections.isEmpty)
        default:
            #expect(vm.screenState.monthlyAggregation?.isComplete == true)
            #expect(vm.screenState.monthlyAggregation?.total?.amount == 900)
            #expect(vm.screenState.monthlyAggregation?.rateMetadata?.freshness == .stale(age: 28_800))
            #expect(vm.screenState.monthlyProjections.map(\.total) == Array(repeating: 900, count: 6))
        }
        #expect(await provider.requests() == 1)
    }

}

@Suite("Financial metric presentation")
@MainActor
struct FinancialPresentationTests {
    private let day = Date(timeIntervalSince1970: 1_767_225_600)

    private func quote(_ date: Date?, stale: Bool = true) -> ExchangeRateSnapshot {
        ExchangeRateSnapshot(
            exchangeRates: ExchangeRates(base: "USD", date: day, rates: ["RUB": 90], fetchedAt: day),
            freshness: stale ? .stale(age: 30_000) : .fresh,
            verifiedProviderDate: date
        )
    }

    @Test func localAndConvertedMetricsRemainIndependent() throws {
        let rub = try Money(amount: 150, currencyCode: "RUB")
        let domestic = RecurringSpendAggregationResult.complete(total: rub, rateMetadata: nil)
        let converted = RecurringSpendAggregationResult.complete(
            total: rub, rateMetadata: SpendAggregationRateMetadata(snapshot: quote(day)))
        let local = MetricStatus(domestic, active: true)
        #expect(local.lines.isEmpty)
        #expect(local.showsAmount)
        #expect(MetricStatus(.complete(total: rub, rateMetadata:
            SpendAggregationRateMetadata(snapshot: quote(day, stale: false)))).lines.isEmpty)
        let retained = MetricStatus(converted, active: true)
        #expect(retained.showsAmount)
        #expect(retained.lines.count == 2)
        #expect(retained.lines.last == MetricStatus(converted).lines.last)
        #expect(MetricStatus(domestic, active: true).lines.isEmpty)
        #expect(MetricStatus(converted, preview: true).showsAmount == false)
    }

    @Test func visibleGroupsUseOnlyTheirContributingRates() throws {
        let rub = try Money(amount: 500, currencyCode: "RUB")
        let converted = SpendAggregationRateMetadata(snapshot: quote(nil))
        var state = AnalyticsScreenState.empty
        state.categoryRate = converted
        state.unusedAggregation = .complete(total: rub, rateMetadata: nil)
        #expect(MetricStatus(metadata: state.categoryRate, active: false).lines.count == 1)
        #expect(MetricStatus(metadata: state.topRate, active: true).lines.isEmpty)
        #expect(state.status(for: state.unusedAggregation, active: true).lines.isEmpty)
        #expect(!state.status(for: state.unusedAggregation, active: true).isPending)
    }

    @Test func previewCancellationAndTerminalPartial() throws {
        let subtotal = RecurringSpendAggregationResult.partial(
            total: try Money(amount: 30, currencyCode: "RUB"), missingCurrencyCodes: ["USD", "EUR", "USD"],
            rateMetadata: nil)
        let loading = MetricStatus(subtotal, active: true, preview: true)
        #expect(loading.lines.count == 1)
        #expect(!loading.showsAmount)
        #expect(MetricStatus(subtotal, preview: true).lines.isEmpty)
        let settled = MetricStatus(subtotal)
        #expect(settled.isPartial && settled.showsAmount)
        #expect(settled.lines.count == 2)
        #expect(settled.lines[1].contains("EUR, USD"))
        let strict = MetricStatus(subtotal, requiresComplete: true)
        #expect(!strict.showsAmount && !strict.isPartial)
        #expect(strict.lines == [settled.lines[1]])
        let pending = MetricStatus(subtotal, active: true, preview: true, requiresComplete: true)
        #expect(pending == loading)
        #expect(MetricStatus(subtotal, preview: true, requiresComplete: true).lines.isEmpty)
        let zero = try Money(amount: .zero, currencyCode: "RUB")
        let empty = MetricStatus(.complete(total: zero, rateMetadata: nil), requiresComplete: true)
        #expect(empty.showsAmount && empty.lines.isEmpty)
        #expect(MetricStatus(nil, incomplete: true).lines.count == 1)
        #expect(!MetricStatus(subtotal, incomplete: true).showsAmount)
        #expect(MetricStatus(nil, failed: true).lines != MetricStatus(nil, incomplete: true).lines)
    }

    @Test func forecastCombinesEveryMonthAndSeparatesSchedule() throws {
        let local = RecurringSpendAggregationResult.complete(
            total: try Money(amount: 100, currencyCode: "RUB"), rateMetadata: nil)
        let stale = RecurringSpendAggregationResult.complete(
            total: try Money(amount: 190, currencyCode: "RUB"),
            rateMetadata: SpendAggregationRateMetadata(snapshot: quote(nil)))
        let totals: [RecurringSpendAggregationResult] = [local, stale, local, local, local, local]
        #expect(MetricStatus(local).lines.isEmpty)
        #expect(MetricStatus.forecast(totals, incomplete: false).lines == MetricStatus(stale).lines)
        var broken = totals
        for (index, code) in [(0, "USD"), (2, "EUR"), (5, "USD")] {
            broken[index] = .unavailable(reportingCurrencyCode: "RUB", missingCurrencyCodes: [code],
                                         reason: .noConvertibleAmounts, rateMetadata: nil)
        }
        let status = MetricStatus.forecast(broken, incomplete: true)
        #expect(status.lines.contains { $0.contains("EUR, USD") })
        #expect(status.lines.contains(MetricStatus.forecast([], incomplete: true).lines[0]))
        #expect(!status.showsAmount)
    }

    @Test(arguments: ["ru", "en"])
    func localizedStatus(_ language: String) throws {
        let locale = Locale(identifier: language)
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        let rub = try Money(amount: 1, currencyCode: "RUB")
        func result(_ date: Date?) -> RecurringSpendAggregationResult {
            .complete(total: rub, rateMetadata: SpendAggregationRateMetadata(snapshot: quote(date)))
        }
        let missing = RecurringSpendAggregationResult.unavailable(
            reportingCurrencyCode: "RUB", missingCurrencyCodes: ["EUR"],
            reason: .noConvertibleAmounts, rateMetadata: nil)
        let absent = MetricStatus(missing, snapshot: quote(nil), locale: locale, bundle: bundle)
        #expect(absent.lines == [language == "ru" ? "Нет курсов для EUR" : "Missing rates for EUR"])
        let unknown = MetricStatus(missing, locale: locale, bundle: bundle)
        #expect(unknown.lines == [language == "ru" ? "Не удалось пересчитать: EUR" : "Couldn’t convert: EUR"])
        let status = MetricStatus(result(nil), locale: locale, bundle: bundle)
        #expect(status.lines == [language == "ru" ? "Дата курса неизвестна" : "Exchange rate date unknown"])
        let date = try #require(ISO8601DateFormatter().date(from: "2020-12-31T23:59:59Z"))
        let label = try #require(MetricStatus(result(date), locale: locale, bundle: bundle).lines.first)
        #expect(label.contains("2020") && label.contains("31"))
        #expect(label.hasPrefix(language == "ru" ? "По курсу от " : "Using rates from "))
    }
}
