import Foundation
import Observation
import Testing
import os
@testable import Soren

private typealias CurrencyPlanStub = @Sendable (
    Date, Calendar, String, ExchangeRateSnapshot?
) async throws -> MonthlySubscriptionPlan?

@Suite("Home Overview integration and currency coherence")
@MainActor
struct HomeCurrencyAggregationTests {
    private final class Repository: RecurringItemRepository {
        var items: [RecurringItem]
        var fetchError: Error?

        init(items: [RecurringItem]) { self.items = items }

        func fetchAll() throws -> [RecurringItem] {
            if let fetchError { throw fetchError }
            return items
        }
        func fetchActive() throws -> [RecurringItem] { try fetchAll().filter(\.status.countsInTotals) }
        func fetchUpcoming(within days: Int, from date: Date) throws -> [RecurringItem] {
            if let fetchError { throw fetchError }
            let cutoff = Calendar.current.date(byAdding: .day, value: days, to: date) ?? date
            return items.filter { $0.nextChargeDate >= date && $0.nextChargeDate <= cutoff }
        }
        func fetchByCategory(_ category: ItemCategory) throws -> [RecurringItem] {
            try fetchAll().filter { $0.category == category }
        }
        func fetch(id: UUID) throws -> RecurringItem? { try fetchAll().first { $0.id == id } }
        func save(_ item: RecurringItem) throws { items.append(item) }
        func update(_ item: RecurringItem) throws {}
        func delete(id: UUID) throws { items.removeAll { $0.id == id } }
        func saveAll(_ items: [RecurringItem]) throws { self.items.append(contentsOf: items) }
        func deleteAll() throws { items.removeAll() }
    }

    private actor RecordingRates: ExchangeRateProvider {
        private let result: Result<ExchangeRateSnapshot, RateError>
        private var count = 0

        init(_ result: Result<ExchangeRateSnapshot, RateError>) { self.result = result }
        func latestSnapshot() async throws -> ExchangeRateSnapshot {
            count += 1
            return try result.get()
        }
        func requests() -> Int { count }
    }

    private actor DeferredRates: ExchangeRateProvider {
        private var continuations: [CheckedContinuation<ExchangeRateSnapshot, Error>] = []
        private var requestCount = 0
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func latestSnapshot() async throws -> ExchangeRateSnapshot {
            requestCount += 1
            let currentWaiters = waiters
            waiters.removeAll()
            currentWaiters.forEach { $0.resume() }
            return try await withCheckedThrowingContinuation { continuations.append($0) }
        }

        func waitForRequests(_ count: Int) async {
            guard requestCount < count else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func resume(at index: Int, snapshot: ExchangeRateSnapshot) {
            guard continuations.indices.contains(index) else { return }
            continuations.remove(at: index).resume(returning: snapshot)
        }
    }

    private actor DeferredPlans {
        private var pending: [Int: CheckedContinuation<MonthlySubscriptionPlan, Never>] = [:]
        private var started = 0
        private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

        func calculate() async -> MonthlySubscriptionPlan {
            let index = started
            started += 1
            return await withCheckedContinuation { continuation in
                pending[index] = continuation
                let ready = waiters.filter { $0.0 <= started }
                waiters.removeAll { $0.0 <= started }
                ready.forEach { $0.1.resume() }
            }
        }

        func waitForCalculations(_ count: Int) async {
            guard started < count else { return }
            await withCheckedContinuation { waiters.append((count, $0)) }
        }

        func pendingIndices() -> Set<Int> { Set(pending.keys) }

        func complete(_ index: Int, with plan: MonthlySubscriptionPlan) -> Bool {
            guard let continuation = pending.removeValue(forKey: index) else { return false }
            continuation.resume(returning: plan)
            return true
        }
    }

    private actor CurrencyRecorder {
        private var values: [String] = []
        func append(_ value: String) { values.append(value) }
        func last() -> String? { values.last }
    }

    private actor PlanSequence {
        private var values: [MonthlySubscriptionPlan]
        init(_ values: [MonthlySubscriptionPlan]) { self.values = values }
        func next() -> MonthlySubscriptionPlan? {
            guard !values.isEmpty else { return nil }
            return values.removeFirst()
        }
    }

    private enum RateError: Error { case unavailable }
    private enum RepositoryError: Error { case unavailable }

    private func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "ru_RU")
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow") ?? .gmt
        return calendar
    }

    private func today() throws -> Date {
        try #require(calendar().date(from: DateComponents(year: 2026, month: 8, day: 13, hour: 12)))
    }

    private func date(day: Int, month: Int = 8) throws -> Date {
        try #require(calendar().date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
    }

    private func item(
        title: String,
        amount: Decimal = 100,
        currencyCode: String = "RUB",
        day: Int,
        month: Int = 8,
        status: ItemStatus = .active,
        autoRenew: Bool = true,
        endDate: Date? = nil,
        archivedAt: Date? = nil
    ) throws -> RecurringItem {
        RecurringItem(
            title: title,
            providerID: nil,
            providerName: "",
            amount: amount,
            currencyCode: currencyCode,
            billingCycle: .monthly,
            startDate: try date(day: 1),
            nextChargeDate: try date(day: day, month: month),
            autoRenew: autoRenew,
            endDate: endDate,
            status: status,
            archivedAt: archivedAt
        )
    }

    private func money(_ amount: Decimal, _ currency: String = "RUB") throws -> Money {
        try Money(amount: amount, currencyCode: currency)
    }

    private func plan(
        amount: Decimal,
        count: Int = 3,
        remaining: Decimal? = nil,
        remainingCount: Int? = nil,
        currency: String = "RUB"
    ) throws -> MonthlySubscriptionPlan {
        MonthlySubscriptionPlan(
            plannedTotal: try money(amount, currency),
            chargeCount: count,
            remainingTotal: try money(remaining ?? amount, currency),
            remainingChargeCount: remainingCount ?? count
        )
    }

    private func snapshot(rubRate: Decimal = 90) -> ExchangeRateSnapshot {
        let date = Date(timeIntervalSince1970: 1_786_610_400)
        return ExchangeRateSnapshot(
            exchangeRates: ExchangeRates(
                base: "USD",
                date: date,
                rates: ["RUB": rubRate],
                fetchedAt: date
            ),
            freshness: .fresh
        )
    }

    private func preferences(currency: String = "RUB") throws -> (UserPreferencesRepository, UserDefaults, String) {
        let suite = "HomeCurrencyAggregationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let repository = UserPreferencesRepository(defaults: defaults)
        repository.save(UserPreferences(
            defaultCurrencyCode: currency,
            defaultChargeReminder: .threeDaysBefore,
            chargeAlertDays: 3,
            trialAlertDays: 3
        ))
        return (repository, defaults, suite)
    }

    private func viewModel<Provider: ExchangeRateProvider>(
        items: [RecurringItem] = [],
        provider: Provider,
        reportingCurrency: String = "RUB",
        plan: @escaping CurrencyPlanStub,
        insight: @escaping OverviewInsightCalculation = { _, _, _, _ in nil }
    ) throws -> (HomeViewModel, UserDefaults, String, Repository) {
        let repository = Repository(items: items)
        let (preferences, defaults, suite) = try preferences(currency: reportingCurrency)
        let fixedToday = try today()
        return (
            HomeViewModel(
                getUpcomingCharges: GetUpcomingCharges(repository: repository),
                preferences: preferences,
                exchangeRateProvider: provider,
                calculateCurrentMonth: { today, calendar, code, rates in
                    CurrentMonthSubscriptionPlanSnapshot(
                        plan: try await plan(today, calendar, code, rates),
                        scheduledCharges: [],
                        statusCounts: SubscriptionStatusCounts(active: 0, trial: 0, paused: 0)
                    )
                },
                calculateOverviewInsight: insight,
                now: { fixedToday },
                calendar: calendar()
            ),
            defaults,
            suite,
            repository
        )
    }

    private func digits(_ value: String) -> String { String(value.filter(\.isNumber)) }

    // MARK: Insight mapping

    @Test("Annual Scale maps as the supplied financial insight")
    func annualScale() async throws {
        let monthly = try plan(amount: 797)
        let annual = OverviewInsight.annualScale(try money(9_564))
        let (vm, defaults, suite, _) = try viewModel(
            provider: RecordingRates(.failure(.unavailable)),
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in annual }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.overviewInsight?.kind == .annualScale)
        #expect(digits(vm.overviewInsight?.primary ?? "") == "9564")
    }

    @Test("Dense Week with total keeps amount and date range")
    func denseWeekTotal() async throws {
        let first = try date(day: 15)
        let last = try date(day: 20)
        let insight = OverviewInsight.denseWeek(.init(
            firstChargeDate: first,
            lastChargeDate: last,
            itemIDs: [UUID(), UUID(), UUID()],
            total: try money(797)
        ))
        let monthly = try plan(amount: 797)
        let (vm, defaults, suite, _) = try viewModel(
            provider: RecordingRates(.failure(.unavailable)),
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in insight }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.overviewInsight?.kind == .denseWeek)
        #expect(vm.overviewInsight?.supporting.contains("797") == true)
    }

    @Test("Dense Week without total never invents money")
    func denseWeekNoTotal() async throws {
        let insight = OverviewInsight.denseWeek(.init(
            firstChargeDate: try date(day: 15),
            lastChargeDate: try date(day: 20),
            itemIDs: [UUID(), UUID(), UUID()],
            total: nil
        ))
        let monthly = try plan(amount: 797)
        let (vm, defaults, suite, _) = try viewModel(
            provider: RecordingRates(.failure(.unavailable)),
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in insight }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.overviewInsight?.supporting.contains("₽") == false)
        #expect(vm.overviewInsight?.supporting.contains("15") == true)
    }

    @Test("Trial Attention without terms contains only the truthful title")
    func trialWithoutTerms() async throws {
        let insight = OverviewInsight.attention(.trialEnding(.init(
            itemID: UUID(),
            itemTitle: "Apple Music",
            trialEndDate: try date(day: 16),
            renewalTerms: nil
        )))
        let monthly = try plan(amount: 767)
        let (vm, defaults, suite, _) = try viewModel(
            provider: RecordingRates(.failure(.unavailable)),
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in insight }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.overviewInsight?.kind == .trialAttention)
        #expect(vm.overviewInsight?.supporting == "Apple Music")
    }

    @Test("Trial Attention includes only proven renewal terms")
    func trialWithTerms() async throws {
        let insight = OverviewInsight.attention(.trialEnding(.init(
            itemID: UUID(),
            itemTitle: "Apple Music",
            trialEndDate: try date(day: 14),
            renewalTerms: .init(amount: try money(169), billingCycle: .monthly)
        )))
        let monthly = try plan(amount: 169)
        let (vm, defaults, suite, _) = try viewModel(
            provider: RecordingRates(.failure(.unavailable)),
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in insight }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.overviewInsight?.supporting.contains("169") == true)
        #expect(vm.overviewInsight?.supporting.contains(String(localized: "затем")) == true)
    }

    @Test("Same-day Attention remains valid without aggregate money")
    func sameDayNoTotal() async throws {
        let insight = OverviewInsight.attention(.sameDayRenewals(.init(
            chargeDate: try date(day: 15),
            itemIDs: [UUID(), UUID(), UUID()],
            total: nil
        )))
        let monthly = try plan(amount: 797)
        let (vm, defaults, suite, _) = try viewModel(
            provider: RecordingRates(.failure(.unavailable)),
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in insight }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.overviewInsight?.kind == .sameDayAttention)
        #expect(vm.overviewInsight?.supporting.contains("₽") == false)
    }

    @Test("Same-day Attention maps a complete total")
    func sameDayTotal() async throws {
        let insight = OverviewInsight.attention(.sameDayRenewals(.init(
            chargeDate: try date(day: 15),
            itemIDs: [UUID(), UUID(), UUID()],
            total: try money(797)
        )))
        let monthly = try plan(amount: 797)
        let (vm, defaults, suite, _) = try viewModel(
            provider: RecordingRates(.failure(.unavailable)),
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in insight }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.overviewInsight?.supporting.contains("797") == true)
    }

    @Test("Nil Domain insight stays nil")
    func nilInsight() async throws {
        let monthly = try plan(amount: 797)
        let (vm, defaults, suite, _) = try viewModel(
            provider: RecordingRates(.failure(.unavailable)),
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.overviewInsight == nil)
    }

    @Test("ViewModel maps the supplied insight without re-selecting priority")
    func noPriorityDuplication() async throws {
        let supplied = OverviewInsight.denseWeek(.init(
            firstChargeDate: try date(day: 15),
            lastChargeDate: try date(day: 18),
            itemIDs: [UUID(), UUID(), UUID()],
            total: nil
        ))
        let monthly = try plan(amount: 797)
        let (vm, defaults, suite, _) = try viewModel(
            provider: RecordingRates(.failure(.unavailable)),
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in supplied }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.overviewInsight?.kind == .denseWeek)
    }

    // MARK: Home revalidation with production calculations

    private func liveHome<Provider: ExchangeRateProvider>(
        items: [RecurringItem], provider: Provider
    ) throws -> (HomeViewModel, UserDefaults, String) {
        // The real insight projection requires canonical billing dates. The older
        // presentation stubs use local noon to exercise calendar formatting.
        let zone = calendar().timeZone
        func canonical(_ date: Date) throws -> Date {
            try BillingCivilDay.canonicalDate(for: BillingCivilDay.civilDate(containing: date, in: zone))
        }
        let scheduled = try items.map { item in
            var copy = item
            copy.startDate = try canonical(item.startDate)
            copy.nextChargeDate = try canonical(item.nextChargeDate)
            return copy
        }
        let repository = Repository(items: scheduled)
        let month = CurrentMonthSubscriptionPlanUseCase(repository: repository)
        let insight = OverviewInsightUseCase(repository: repository)
        let (preferences, defaults, suite) = try preferences()
        let fixedToday = try today()
        let vm = HomeViewModel(
            getUpcomingCharges: GetUpcomingCharges(repository: repository),
            preferences: preferences,
            exchangeRateProvider: provider,
            calculateCurrentMonth: { date, calendar, code, rates in
                try await month.executeSnapshot(
                    today: date, calendar: calendar, reportingCurrencyCode: code, exchangeRateSnapshot: rates
                )
            },
            calculateInsightResult: { date, calendar, code, rates in
                try await insight.executeResult(
                    today: date, calendar: calendar, reportingCurrencyCode: code, exchangeRateSnapshot: rates
                )
            },
            now: { fixedToday },
            calendar: calendar()
        )
        return (vm, defaults, suite)
    }

    private actor MemoryCache: ExchangeRateCache {
        private var rates: ExchangeRates?
        func load() -> ExchangeRates? { rates }
        func save(_ rates: ExchangeRates) { self.rates = rates }
    }

    // The other tabs revalue synchronously. Home awaits two domain calculations.
    // Wait for the observable publication, never a scheduling delay or another reload.
    private func waitForHome(_ home: HomeViewModel, id: UInt64) async {
        if home.screenState.appliedFXRevision == id { return }
        await withCheckedContinuation { continuation in
            _ = withObservationTracking {
                home.screenState.appliedFXRevision
            } onChange: {
                continuation.resume()
            }
        }
    }

    private struct ControlledPublications: ExchangeRateProvider {
        let revisions: ExchangeRateRevisions? = ExchangeRateRevisions()
        let initial: ExchangeRateSnapshot

        func latestSnapshot() async throws -> ExchangeRateSnapshot {
            await revisions?.accept(initial, delivery: 1)
            return initial
        }
    }

    @Test("Cancelling a reload during local projection retains the committed FX owner", .timeLimit(.minutes(1)))
    func cancelledBeforeFXPreparation() async throws {
        let provider = ControlledPublications(initial: snapshot())
        let gate = DeferredPlans()
        let first = try plan(amount: 90)
        let later = try plan(amount: 95)
        let replacement = try plan(amount: 777, currency: "EUR")
        let (home, defaults, suite, _) = try viewModel(provider: provider, plan: { _, _, currency, rates in
            if currency == "EUR", rates == nil { return await gate.calculate() }
            guard let rates else { return nil }
            if currency == "EUR" { return replacement }
            return rates.rates["RUB"] == 90 ? first : later
        })
        defer { defaults.removePersistentDomain(forName: suite) }
        await home.load()
        let committed = home.screenState
        #expect(committed.appliedFXRevision == 1)
        let prefs = UserPreferencesRepository(defaults: defaults)
        var settings = prefs.load()
        settings.defaultCurrencyCode = "EUR"
        prefs.save(settings)
        let reload = Task { await home.load(forceReload: true) }
        await gate.waitForCalculations(1)
        reload.cancel()
        #expect(await gate.complete(0, with: replacement))
        await reload.value
        #expect(home.screenState == committed)

        provider.revisions?.accept(snapshot(rubRate: 95), delivery: 2)
        await waitForHome(home, id: 2)
        #expect(home.screenState.appliedFXRevision == 2)
        #expect(digits(home.monthlyPlan.primary) == "95")
    }

    @Test("Cancelled prepared inputs cannot replace the owner of deferred or future quotes", .timeLimit(.minutes(1)))
    func cancelledAfterFXPreparation() async throws {
        let provider = ControlledPublications(initial: snapshot())
        let gate = DeferredPlans()
        let first = try plan(amount: 90)
        let second = try plan(amount: 95)
        let third = try plan(amount: 98)
        let replacement = try plan(amount: 777, currency: "EUR")
        let (home, defaults, suite, _) = try viewModel(provider: provider, plan: { _, _, currency, rates in
            guard let rates else { return nil }
            if currency == "EUR" {
                if rates.rates["RUB"] == 90 { return await gate.calculate() }
                return replacement
            }
            switch rates.rates["RUB"] {
            case 90: return first
            case 95: return second
            default: return third
            }
        })
        defer { defaults.removePersistentDomain(forName: suite) }
        await home.load()
        let committed = home.screenState
        #expect(committed.appliedFXRevision == 1)
        let prefs = UserPreferencesRepository(defaults: defaults)
        var settings = prefs.load()
        settings.defaultCurrencyCode = "EUR"
        prefs.save(settings)
        let reload = Task { await home.load(forceReload: true) }
        await gate.waitForCalculations(1)
        #expect(home.screenState == committed)
        provider.revisions?.accept(snapshot(rubRate: 95), delivery: 2)
        reload.cancel()
        #expect(await gate.complete(0, with: replacement))
        await reload.value
        await waitForHome(home, id: 2)
        #expect(home.screenState.appliedFXRevision == 2)
        #expect(digits(home.monthlyPlan.primary) == "95")

        provider.revisions?.accept(snapshot(rubRate: 98), delivery: 3)
        await waitForHome(home, id: 3)
        #expect(home.screenState.appliedFXRevision == 3)
        #expect(digits(home.monthlyPlan.primary) == "98")
    }

    @Test("Cancellation on a cold load leaves no input for shared quotations", .timeLimit(.minutes(1)))
    func cancelledColdFXProjection() async throws {
        let provider = ControlledPublications(initial: snapshot())
        provider.revisions?.accept(snapshot(), delivery: 1)
        let gate = DeferredPlans()
        let obsolete = try plan(amount: 90)
        let next = try plan(amount: 95)
        let (home, defaults, suite, _) = try viewModel(provider: provider, plan: { _, _, _, rates in
            guard let rates else { return nil }
            if rates.rates["RUB"] == 90 { return await gate.calculate() }
            return next
        })
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = home.screenState
        let load = Task { await home.load() }
        await gate.waitForCalculations(1)
        load.cancel()
        #expect(await gate.complete(0, with: obsolete))
        await load.value
        provider.revisions?.accept(snapshot(rubRate: 95), delivery: 2)
        #expect(home.screenState == initial)
        #expect(!home.isRecalculating)
        #expect(home.screenState.fxResult == nil)
        await home.load()
        #expect(home.screenState.appliedFXRevision == 2)
        #expect(digits(home.monthlyPlan.primary) == "95")
    }

    @Test("A delayed FX projection cannot overwrite a newer accepted quotation", .timeLimit(.minutes(1)))
    func obsoleteFXProjection() async throws {
        let provider = ControlledPublications(initial: snapshot())
        let delayed = DeferredPlans()
        let current = try plan(amount: 95)
        let obsolete = try plan(amount: 90)
        let (home, defaults, suite, _) = try viewModel(provider: provider, plan: { _, _, _, rates in
            guard let rates else { return nil }
            if rates.rates["RUB"] == 90 { return await delayed.calculate() }
            return current
        })
        defer { defaults.removePersistentDomain(forName: suite) }
        let load = Task { await home.load() }
        await delayed.waitForCalculations(1)
        let preview = home.screenState
        #expect(preview.isLoaded)
        #expect(preview.isFXPreview)
        #expect(home.planStatus.isPending)
        #expect(!home.planStatus.showsAmount)
        #expect(!preview.hasError)
        #expect(preview.appliedFXRevision == nil)
        #expect(home.isRefreshingFX)
        #expect(home.isRecalculating)
        let newer = snapshot(rubRate: 95)
        provider.revisions?.accept(newer, delivery: 2)
        #expect(home.screenState == preview)
        provider.revisions?.accept(snapshot(), delivery: 1)
        #expect(home.isRefreshingFX)
        #expect(home.isRecalculating)
        #expect(home.screenState == preview)
        #expect(await delayed.complete(0, with: obsolete))
        await load.value
        await waitForHome(home, id: 2)
        #expect(home.screenState.appliedFXRevision == 2)
        #expect(digits(home.monthlyPlan.primary) == "95")
        #expect(!home.screenState.isFXPreview)
        #expect(!home.isRefreshingFX)
        #expect(!home.isRecalculating)
        #expect(!home.screenState.hasError)
    }

    @Test("One accepted revision revalues four retained tabs without a refresh loop", .timeLimit(.minutes(1)))
    func sharedFXRevision() async throws {
        let start = try today()
        let clock = OSAllocatedUnfairLock(initialState: start)
        let requests = OSAllocatedUnfairLock(initialState: 0)
        let provider = OpenExchangeRateProvider(cache: MemoryCache(), now: { clock.withLock { $0 } }) { _ in
            let call = requests.withLock { count in
                count += 1
                return count
            }
            guard call <= 2 else { throw RateError.unavailable }
            let date = call == 1 ? "Tue, 14 Jul 2026 00:00:00 +0000" : "Wed, 15 Jul 2026 00:00:00 +0000"
            let json = """
            {"result":"success","base_code":"USD","time_last_update_utc":"\(date)","rates":{"RUB":\(call == 1 ? 90 : 95)}}
            """
            return ExchangeRateHTTPResponse(data: Data(json.utf8), statusCode: 200)
        }

        let charge = try BillingCivilDay.canonicalDate(for: CivilDate(year: 2026, month: 8, day: 15))
        let began = try BillingCivilDay.canonicalDate(for: CivilDate(year: 2025, month: 8, day: 15))
        var local = try item(title: "Monthly", amount: 600, day: 15)
        local.startDate = began
        local.nextChargeDate = charge
        var annual = try item(title: "Annual", amount: 120, currencyCode: "USD", day: 15)
        annual.startDate = began
        annual.nextChargeDate = charge
        annual.billingCycle = .annual
        let items = [local, annual]
        let (home, defaults, suite) = try liveHome(items: items, provider: provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UserPreferencesRepository(defaults: defaults)
        let repository = Repository(items: items)
        let library = LibraryViewModel(
            getLibraryItems: GetLibraryItems(repository: repository),
            deleteRecurringItem: DeleteRecurringItem(repository: repository),
            preferences: preferences, exchangeRateProvider: provider, now: { start }, timeZone: { .gmt }
        )
        func makeCalendar() -> CalendarViewModel {
            CalendarViewModel(repository: repository, preferences: preferences,
                              exchangeRateProvider: provider, now: { start }, timeZone: { .gmt })
        }
        let schedule = makeCalendar()
        let analytics = AnalyticsViewModel(
            getCurrentObligations: GetAnalyticsCurrentObligations(repository: repository),
            getForecast: GetAnalyticsForecast(repository: repository),
            preferences: preferences, exchangeRateProvider: provider, now: { start }, timeZone: { .gmt }
        )

        let channel = try #require((provider as any ExchangeRateProvider).revisions)
        func verify(_ id: UInt64, scheduled: Decimal, normalized: Decimal) {
            let accepted = channel.current.map { SpendAggregationRateMetadata(snapshot: $0.snapshot) }
            for state in [home.screenState.fxResult, schedule.fxResult, library.fxResult, analytics.screenState.fxResult] {
                #expect(state?.appliedRevision == id)
                #expect(state?.completeness == .complete)
                #expect(state?.isPreview == false)
                #expect(state?.metadata == accepted)
            }
            #expect(home.screenState.appliedFXRevision == id)
            #expect(schedule.appliedFXRevision == id)
            #expect(library.appliedFXRevision == id)
            #expect(analytics.appliedFXRevision == id)
            #expect(home.screenState.monthlyAggregation?.planned.total?.amount == scheduled)
            #expect(schedule.monthlyAggregation?.total?.amount == scheduled)
            #expect(schedule.selectedDayAggregation?.total?.amount == scheduled)
            #expect(library.filteredMonthlyAggregation?.total?.amount == normalized)
            #expect(analytics.screenState.monthlyAggregation?.total?.amount == normalized)
            #expect(analytics.screenState.annualAggregation?.total?.amount == normalized * 12)
        }

        library.load()
        schedule.load()
        schedule.selectDate(charge)
        analytics.load()
        async let libraryLoad: Void = library.refreshCurrencyAggregation(revision: library.aggregationRevision)
        async let calendarLoad: Void = schedule.refreshCurrencyAggregation(revision: schedule.aggregationRevision)
        async let analyticsLoad: Void = analytics.refreshCurrencyAggregation(revision: analytics.aggregationRevision)
        await home.load()
        _ = await (libraryLoad, calendarLoad, analyticsLoad)
        let first = try #require(channel.current)
        verify(first.id, scheduled: 11_400, normalized: 1_500)
        #expect(requests.withLock { $0 } == 1)

        clock.withLock { $0.addTimeInterval(21_600) }
        await analytics.refresh(sourceIdentity: .init(itemsVersion: 1, temporalRevision: 0))
        let second = try #require(channel.current)
        #expect(second.id > first.id)
        await waitForHome(home, id: second.id)
        verify(second.id, scheduled: 12_000, normalized: 1_550)
        let late = makeCalendar()
        late.load()
        #expect(late.appliedFXRevision == second.id)
        #expect(late.monthlyAggregation?.total?.amount == 12_000)
        await late.refreshCurrencyAggregation(revision: late.aggregationRevision)
        #expect(requests.withLock { $0 } == 2)

        library.activeFilter = .paused
        #expect(library.filteredItems.isEmpty)
        library.activeFilter = .all
        schedule.selectDate(start)
        #expect(schedule.selectedDayCharges.isEmpty)
        schedule.selectDate(charge)
        clock.withLock { $0.addTimeInterval(21_600) }
        await schedule.refreshCurrencyAggregation(revision: schedule.aggregationRevision)
        let stale = try #require(channel.current)
        #expect(stale.id > second.id)
        #expect(stale.snapshot.exchangeRates == second.snapshot.exchangeRates)
        #expect(stale.snapshot.freshness == .stale(age: 21_600))
        await waitForHome(home, id: stale.id)
        verify(stale.id, scheduled: 12_000, normalized: 1_550)
        #expect(requests.withLock { $0 } == 3)
        let provenance = SpendAggregationRateMetadata(snapshot: stale.snapshot)
        #expect(home.screenState.monthlyAggregation?.planned.rateMetadata == provenance)
        #expect(schedule.monthlyAggregation?.rateMetadata == provenance)
        #expect(library.filteredMonthlyAggregation?.rateMetadata == provenance)
        #expect(analytics.screenState.monthlyAggregation?.rateMetadata == provenance)

        var settings = preferences.load()
        settings.defaultCurrencyCode = "USD"
        preferences.save(settings)
        schedule.load(forceReload: true)
        #expect(schedule.reportingCurrencyCode == "USD")
        #expect(schedule.monthlyAggregation?.total?.amount == 120 + 600 / Decimal(95))
        #expect(schedule.selectedDate == charge)

        // USD-only input after a source change must not validate the expired quote.
        repository.items = [annual]
        library.load()
        await library.refreshCurrencyAggregation(revision: library.aggregationRevision)
        #expect(library.filteredMonthlyAggregation?.total?.amount == 10)
        #expect(library.filteredMonthlyAggregation?.rateMetadata == nil)
        #expect(requests.withLock { $0 } == 3)
    }

    @Test("Home revalidates a complete plan through the provider at six hours and retains stale fallback")
    func revalidateCompletePlan() async throws {
        let start = try today()
        let clock = OSAllocatedUnfairLock(initialState: start)
        let requests = OSAllocatedUnfairLock(initialState: 0)
        let provider = OpenExchangeRateProvider(cache: MemoryCache(), now: { clock.withLock { $0 } }) { _ in
            let call = requests.withLock { count in
                count += 1
                return count
            }
            guard call <= 2 else { throw RateError.unavailable }
            let date = call == 1 ? "Tue, 14 Jul 2026 00:00:00 +0000" : "Wed, 15 Jul 2026 00:00:00 +0000"
            let json = """
            {"result":"success","base_code":"USD","time_last_update_utc":"\(date)","rates":{"RUB":\(call == 1 ? 90 : 95)}}
            """
            return ExchangeRateHTTPResponse(data: Data(json.utf8), statusCode: 200)
        }
        let usd = try item(title: "USD", amount: 1, currencyCode: "USD", day: 15)
        let (vm, defaults, suite) = try liveHome(items: [usd], provider: provider)
        defer { defaults.removePersistentDomain(forName: suite) }

        await vm.load()
        let initial = try #require(vm.screenState.monthlyAggregation)
        #expect(initial.planned.total?.amount == 90)
        #expect(initial.planned.rateMetadata?.fetchedAt == start)
        #expect(initial.planned.rateMetadata?.freshness == .fresh)
        #expect(requests.withLock { $0 } == 1)

        clock.withLock { $0.addTimeInterval(21_599) }
        await vm.load(forceReload: true)
        #expect(vm.screenState.monthlyAggregation == initial)
        #expect(requests.withLock { $0 } == 1)

        clock.withLock { $0.addTimeInterval(1) }
        await vm.load(forceReload: true)
        let updated = try #require(vm.screenState.monthlyAggregation)
        #expect(requests.withLock { $0 } == 2)
        #expect(updated.planned.total?.amount == 95)
        #expect(updated.remaining.total?.amount == 95)
        #expect(updated.planned.rateMetadata?.fetchedAt == start.addingTimeInterval(21_600))
        #expect(updated.planned.rateMetadata?.providerDate != initial.planned.rateMetadata?.providerDate)
        #expect(digits(vm.monthlyPlan.primary) == "95")
        #expect(digits(vm.overviewInsight?.primary ?? "") == "1140")

        clock.withLock { $0.addTimeInterval(21_600) }
        await vm.load(forceReload: true)
        let fallback = try #require(vm.screenState.monthlyAggregation)
        #expect(requests.withLock { $0 } == 3)
        #expect(fallback.planned.isComplete)
        #expect(fallback.planned.total?.amount == 95)
        #expect(fallback.planned.rateMetadata?.freshness == .stale(age: 21_600))
        #expect(fallback.remaining.rateMetadata == fallback.planned.rateMetadata)
        #expect(vm.planStatus.showsAmount && !vm.planStatus.isPartial)
        #expect(digits(vm.monthlyPlan.primary) == "95")
        #expect(vm.planStatus.lines == MetricStatus(fallback.planned).lines)
        #expect(vm.planStatus.lines.count == 1)
        #expect(vm.screenState.insightRateMetadata == fallback.planned.rateMetadata)
    }

    @Test("Only eligible calculations can request rates on reload")
    func domesticReload() async throws {
        let local = try item(title: "RUB", day: 15)
        let paused = try item(title: "USD", currencyCode: "USD", day: 20, status: .paused)
        let rates = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite) = try liveHome(items: [local, paused], provider: rates)
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        await vm.load(forceReload: true)
        #expect(await rates.requests() == 0)
        #expect(vm.screenState.monthlyAggregation?.planned.total?.amount == 100)
        #expect(vm.screenState.monthlyAggregation?.planned.rateMetadata == nil)
        #expect(vm.screenState.insightRateMetadata == nil)
        #expect(vm.screenState.fxResult == nil)
        #expect(!vm.isRefreshingFX)
        #expect(digits(vm.overviewInsight?.primary ?? "") == "1200")
    }

    @Test("Annual scale alone needs FX beyond both projection windows")
    func annualOnlyConversion() async throws {
        var annual = try item(title: "USD", amount: 10, currencyCode: "USD", day: 20, month: 11)
        annual.billingCycle = .annual
        let rates = RecordingRates(.success(snapshot()))
        let (vm, defaults, suite) = try liveHome(items: [annual], provider: rates)
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(await rates.requests() == 1)
        #expect(vm.monthSchedule?.occurrences.isEmpty == true)
        #expect(vm.screenState.monthlyAggregation?.planned.total?.amount == 0)
        #expect(vm.screenState.monthlyAggregation?.planned.rateMetadata == nil)
        #expect(vm.overviewInsight?.kind == .annualScale)
        #expect(vm.planStatus.lines.isEmpty)
        #expect(vm.planStatus.showsAmount)
        #expect(digits(vm.overviewInsight?.primary ?? "") == "900")
        #expect(vm.screenState.insightRateMetadata == SpendAggregationRateMetadata(snapshot: snapshot()))
    }

    @Test("Partial FX preserves conversion provenance without displaying a subtotal as a complete plan")
    func partialConversion() async throws {
        let items = [
            try item(title: "USD", amount: 1, currencyCode: "USD", day: 15),
            try item(title: "EUR", currencyCode: "EUR", day: 20)
        ]
        let stale = ExchangeRateSnapshot(exchangeRates: snapshot().exchangeRates, freshness: .stale(age: 25_200))
        let (vm, defaults, suite) = try liveHome(items: items, provider: RecordingRates(.success(stale)))
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        let aggregation = try #require(vm.screenState.monthlyAggregation)
        let subtotal = try money(90)
        #expect(aggregation.planned == .partial(
            total: subtotal, missingCurrencyCodes: ["EUR"], rateMetadata: SpendAggregationRateMetadata(snapshot: stale)
        ))
        #expect(aggregation.remaining == aggregation.planned)
        #expect(vm.planStatus.lines.contains { $0.contains("EUR") })
        #expect(!vm.planStatus.showsAmount)
        #expect(!vm.planStatus.isPartial)
        #expect(vm.planStatus.lines.count == 1)
        let libraryStyle = MetricStatus(aggregation.planned, snapshot: stale)
        #expect(libraryStyle.showsAmount && libraryStyle.isPartial)
        #expect(libraryStyle.lines.first == String(localized: "Частичная сумма"))
        #expect(libraryStyle.lines.count == 3)
        #expect(vm.planStatus.lines == Array(libraryStyle.lines.dropFirst().dropLast()))
        #expect(vm.monthlyPlan.primaryStyle == .statement)
        #expect(vm.overviewInsight == nil)
        #expect(vm.screenState.insightAggregation?.missingCurrencyCodes == ["EUR"])
        #expect(vm.screenState.insightRateMetadata == SpendAggregationRateMetadata(snapshot: stale))
        #expect(vm.screenState.fxResult?.completeness == .partial)
        #expect(vm.screenState.fxResult?.isPreview == false)
    }

    @Test("The selected local same-day insight does not inherit monthly FX")
    func localInsightWithConvertedPlan() async throws {
        let items = try [
            item(title: "A", day: 15), item(title: "B", day: 15), item(title: "C", day: 15),
            item(title: "USD", currencyCode: "USD", day: 25)
        ]
        let (vm, defaults, suite) = try liveHome(items: items, provider: RecordingRates(.success(snapshot())))
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.screenState.monthlyAggregation?.planned.rateMetadata != nil)
        #expect(vm.screenState.insightAggregation?.total?.amount == 300)
        #expect(vm.screenState.insightRateMetadata == nil)
    }

    @Test("A cancelled reload cannot publish over a complete Home snapshot")
    func cancelledReload() async throws {
        let rates = DeferredRates()
        let usd = try item(title: "USD", amount: 1, currencyCode: "USD", day: 15)
        let (vm, defaults, suite) = try liveHome(items: [usd], provider: rates)
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = Task { await vm.load() }
        await rates.waitForRequests(1)
        await rates.resume(at: 0, snapshot: snapshot())
        await first.value
        let accepted = vm.screenState
        #expect(accepted.monthlyAggregation?.planned.total?.amount == 90)

        let reload = Task { await vm.load(forceReload: true) }
        await rates.waitForRequests(2)
        #expect(vm.isRefreshingFX)
        #expect(vm.screenState == accepted)
        reload.cancel()
        await rates.resume(at: 0, snapshot: snapshot(rubRate: 95))
        await reload.value
        #expect(!vm.isRecalculating)
        #expect(vm.screenState == accepted)
    }

    // MARK: FX completeness

    @Test("Complete mixed-currency FX updates the Hero")
    func mixedFXHero() async throws {
        let provider = RecordingRates(.success(snapshot()))
        let items = [try item(title: "USD", amount: 2, currencyCode: "USD", day: 15)]
        let completePlan = try plan(amount: 180)
        let (vm, defaults, suite, _) = try viewModel(
            items: items,
            provider: provider,
            plan: { _, _, _, snapshot in
                snapshot == nil ? nil : completePlan
            }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(digits(vm.monthlyPlan.primary) == "180")
    }

    @Test("Missing FX leaves the Hero unavailable rather than partial")
    func missingFXHero() async throws {
        let provider = RecordingRates(.failure(.unavailable))
        let items = [try item(title: "USD", amount: 2, currencyCode: "USD", day: 15)]
        let (vm, defaults, suite, _) = try viewModel(
            items: items,
            provider: provider,
            plan: { _, _, _, _ in nil }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.monthlyPlan.primary == String(localized: "План недоступен"))
    }

    @Test("Missing FX is never converted to zero")
    func missingFXNotZero() async throws {
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in nil }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(!vm.monthlyPlan.primary.contains("0"))
    }

    @Test("One logical load requests at most one FX snapshot")
    func oneFXRequest() async throws {
        let provider = RecordingRates(.success(snapshot()))
        let completePlan = try plan(amount: 100)
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, snapshot in
                snapshot == nil ? nil : completePlan
            }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(await provider.requests() == 1)
    }

    @Test("Same-currency complete state skips FX")
    func sameCurrencySkipsFX() async throws {
        let provider = RecordingRates(.success(snapshot()))
        let monthly = try plan(amount: 100)
        let annual = OverviewInsight.annualScale(try money(1_200))
        let items = [try item(title: "RUB", amount: 100, day: 15)]
        let (vm, defaults, suite, _) = try viewModel(
            items: items,
            provider: provider,
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in annual }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(await provider.requests() == 0)
    }

    @Test("A truthful empty state skips FX")
    func emptySkipsFX() async throws {
        let provider = RecordingRates(.success(snapshot()))
        let monthly = try plan(amount: 0, count: 0, remainingCount: 0)
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(await provider.requests() == 0)
    }

    @Test("FX failure does not turn optional enrichment into a Home error")
    func fxFailureIsolated() async throws {
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in nil }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.isLoaded)
        #expect(!vm.hasError)
    }

    @Test("A forced replacement publishes while the cancelled initial calculation remains suspended", .timeLimit(.minutes(1)))
    func cancelledInitialLoadIsSupersededBeforePublication() async throws {
        let calculations = DeferredPlans()
        let firstPlan = try plan(amount: 100)
        let secondPlan = try plan(amount: 200)
        let (vm, defaults, suite, _) = try viewModel(
            provider: RecordingRates(.failure(.unavailable)),
            plan: { _, _, _, _ in await calculations.calculate() }
        )
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(!vm.isLoaded)
        let firstLoad = Task { await vm.load() }
        await calculations.waitForCalculations(1)
        #expect(!vm.isLoaded)
        #expect(await calculations.pendingIndices() == [0])
        firstLoad.cancel()

        // Matches HomeView's replacement .task for the changed refresh identity.
        let replacement = Task { await vm.load(forceReload: true) }
        await calculations.waitForCalculations(2)
        #expect(await calculations.pendingIndices() == [0, 1])
        #expect(!vm.isLoaded)
        #expect(await calculations.complete(1, with: secondPlan))
        await replacement.value
        #expect(vm.isLoaded)
        #expect(!vm.hasError)
        #expect(digits(vm.monthlyPlan.primary) == "200")
        #expect(await calculations.pendingIndices() == [0])
        let winningState = vm.screenState

        #expect(await calculations.complete(0, with: firstPlan))
        await firstLoad.value
        #expect(vm.isLoaded)
        #expect(!vm.hasError)
        #expect(digits(vm.monthlyPlan.primary) == "200")
        #expect(vm.screenState == winningState)
        #expect(await calculations.pendingIndices().isEmpty)
    }

    @Test("Stale FX completion cannot overwrite a newer load")
    func staleFXRevision() async throws {
        let provider = DeferredRates()
        let usd = try item(title: "USD", amount: 1, currencyCode: "USD", day: 15)
        let (vm, defaults, suite, _) = try viewModel(
            items: [usd],
            provider: provider,
            plan: { _, _, _, snapshot in
                guard let rate = snapshot?.rates["RUB"] else { return nil }
                let total = try Money(amount: rate, currencyCode: "RUB")
                return MonthlySubscriptionPlan(
                    plannedTotal: total,
                    chargeCount: 1,
                    remainingTotal: total,
                    remainingChargeCount: 1
                )
            }
        )
        defer { defaults.removePersistentDomain(forName: suite) }

        let oldLoad = Task { await vm.load() }
        await provider.waitForRequests(1)
        let newLoad = Task { await vm.load(forceReload: true) }
        await provider.waitForRequests(2)

        await provider.resume(at: 1, snapshot: snapshot(rubRate: 200))
        await newLoad.value
        #expect(digits(vm.monthlyPlan.primary) == "200")

        await provider.resume(at: 0, snapshot: snapshot(rubRate: 100))
        await oldLoad.value
        #expect(digits(vm.monthlyPlan.primary) == "200")
    }

    @Test("Forced reload replaces Hero and Insight as one current snapshot")
    func forcedReload() async throws {
        let first = try plan(amount: 100)
        let second = try plan(amount: 200)
        let sequence = PlanSequence([first, second])
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in await sequence.next() }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        await vm.load(forceReload: true)
        #expect(digits(vm.monthlyPlan.primary) == "200")
    }

    @Test("Reporting currency is passed unchanged to the Domain calculations")
    func reportingCurrencyInput() async throws {
        let recorder = CurrencyRecorder()
        let monthly = try plan(amount: 10, currency: "USD")
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            reportingCurrency: "USD",
            plan: { _, _, currency, _ in
                await recorder.append(currency)
                return monthly
            }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(await recorder.last() == "USD")
    }

    // MARK: Eligibility and presentation details

    @Test("Excluded foreign subscriptions do not request FX")
    func excludedForeignSkipsFX() async throws {
        let paused = try item(
            title: "Paused USD",
            amount: 10,
            currencyCode: "USD",
            day: 15,
            status: .paused
        )
        let provider = RecordingRates(.success(snapshot()))
        let monthly = try plan(amount: 0, count: 0, remainingCount: 0)
        let (vm, defaults, suite, _) = try viewModel(
            items: [paused],
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(await provider.requests() == 0)
    }

    @Test("Paused subscriptions never appear in Upcoming")
    func pausedExcluded() async throws {
        let paused = try item(title: "Paused", day: 15, status: .paused)
        let provider = RecordingRates(.failure(.unavailable))
        let monthly = try plan(amount: 0, count: 0, remainingCount: 0)
        let (vm, defaults, suite, _) = try viewModel(
            items: [paused],
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.upcoming.rows.isEmpty)
    }

    @Test("A stale active charge rolls into the upcoming window")
    func staleDateRollover() async throws {
        let stale = try item(title: "Stale", day: 15, month: 7)
        let provider = RecordingRates(.failure(.unavailable))
        let monthly = try plan(amount: 100)
        let (vm, defaults, suite, _) = try viewModel(
            items: [stale],
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.upcoming.rows.first?.providerName == "Stale")
        #expect(vm.upcoming.rows.first?.chargeDate.contains("15") == true)
    }

    @Test("Expired finite subscriptions never appear in Upcoming")
    func expiredFiniteExcluded() async throws {
        let expired = try item(
            title: "Expired",
            day: 15,
            autoRenew: false,
            endDate: try date(day: 12)
        )
        let provider = RecordingRates(.failure(.unavailable))
        let monthly = try plan(amount: 0, count: 0, remainingCount: 0)
        let (vm, defaults, suite, _) = try viewModel(
            items: [expired],
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.upcoming.rows.isEmpty)
    }

    @Test("A zero Domain plan is rendered as the approved empty statement")
    func zeroPlan() async throws {
        let monthly = try plan(amount: 0, count: 0, remainingCount: 0)
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.monthlyPlan.primaryStyle == .statement)
        #expect(vm.monthlyPlan.primary == String(localized: "overview.monthlyPlan.empty"))
        #expect(!vm.monthlyPlan.primary.contains("0"))
    }

    @Test("Decimal financial values preserve cents in presentation")
    func decimalPrecisionPresentation() async throws {
        let monthly = try plan(amount: Decimal(string: "19.99") ?? 0)
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(digits(vm.monthlyPlan.primary) == "1999")
    }

    @Test("One charge uses localized singular copy")
    func singularChargeCopy() async throws {
        let monthly = try plan(amount: 100, count: 1, remainingCount: 1)
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.monthlyPlan.leadingSupport == String(localized: "\(1) списаний"))
    }

    @Test("Multiple charges use localized plural copy")
    func pluralChargeCopy() async throws {
        let monthly = try plan(amount: 200, count: 2, remainingCount: 2)
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.monthlyPlan.leadingSupport == String(localized: "\(2) списаний"))
    }

    @Test("Remaining charge count is retained in VoiceOver semantics")
    func remainingCountAccessibility() async throws {
        let monthly = try plan(amount: 500, count: 5, remaining: 200, remainingCount: 2)
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.monthlyPlan.accessibilityLabel.contains("2"))
    }

    @Test("Upcoming dates use calendar and locale presentation")
    func upcomingDateFormatting() async throws {
        let charge = try item(title: "Charge", day: 18)
        let monthly = try plan(amount: 100)
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            items: [charge],
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(vm.upcoming.rows.first?.chargeDate.contains("18") == true)
    }

    @Test("Published Home state is coherent across Hero Insight and Upcoming")
    func coherentPublishedState() async throws {
        let charge = try item(title: "Spotify", amount: 199, day: 15)
        let monthly = try plan(amount: 199, count: 1, remainingCount: 1)
        let annual = OverviewInsight.annualScale(try money(2_388))
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            items: [charge],
            provider: provider,
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in annual }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(digits(vm.screenState.monthlyPlan.primary) == "199")
        #expect(vm.screenState.overviewInsight?.kind == .annualScale)
        let upcomingRows = vm.screenState.upcoming.rows
        #expect(upcomingRows.count == 3)
        #expect(upcomingRows.allSatisfy { $0.item.title == "Spotify" })
        #expect(upcomingRows.map(\.scheduledDate) == [
                try BillingCivilDay.canonicalDate(for: CivilDate(year: 2026, month: 8, day: 15)),
                try BillingCivilDay.canonicalDate(for: CivilDate(year: 2026, month: 9, day: 15)),
                try BillingCivilDay.canonicalDate(for: CivilDate(year: 2026, month: 10, day: 15)),
        ])
    }

    @Test("Attention integrates beside a non-zero monthly plan")
    func coherentAttention() async throws {
        let monthly = try plan(amount: 767)
        let attention = OverviewInsight.attention(.trialEnding(.init(
            itemID: UUID(),
            itemTitle: "Apple Music",
            trialEndDate: try date(day: 16),
            renewalTerms: nil
        )))
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in attention }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(digits(vm.monthlyPlan.primary) == "767")
        #expect(vm.overviewInsight?.kind == .trialAttention)
    }

    @Test("Dense Week integrates beside a non-zero monthly plan")
    func coherentDenseWeek() async throws {
        let monthly = try plan(amount: 797)
        let dense = OverviewInsight.denseWeek(.init(
            firstChargeDate: try date(day: 15),
            lastChargeDate: try date(day: 20),
            itemIDs: [UUID(), UUID(), UUID()],
            total: try money(797)
        ))
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, _) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in monthly },
            insight: { _, _, _, _ in dense }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        await vm.load()
        #expect(digits(vm.monthlyPlan.primary) == "797")
        #expect(vm.overviewInsight?.kind == .denseWeek)
    }

    @Test("A repository load failure uses the existing Home error state")
    func repositoryFailure() async throws {
        let monthly = try plan(amount: 100)
        let provider = RecordingRates(.failure(.unavailable))
        let (vm, defaults, suite, repository) = try viewModel(
            provider: provider,
            plan: { _, _, _, _ in monthly }
        )
        defer { defaults.removePersistentDomain(forName: suite) }
        repository.fetchError = RepositoryError.unavailable

        await vm.load()

        #expect(vm.hasError)
        #expect(!vm.isLoaded)
    }
}
