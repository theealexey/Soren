import Foundation
import Observation
import os
import Testing
@testable import Soren

@Suite("Library currency aggregation")
@MainActor
struct LibraryTotalTests {
    @Test("Normalization failure keeps rows and original amounts, clears stale total and recovers")
    func normalizationFailureAndRecovery() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let source = item(title: "Original", amount: 124, currencyCode: "RUB")
        let repository = InMemoryRecurringItemRepository(items: [source])
        let vm = LibraryViewModel(getLibraryItems: GetLibraryItems(repository: repository),
            deleteRecurringItem: DeleteRecurringItem(repository: repository), preferences: fixture.repository)
        vm.load()
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 124)
        var damaged = source
        damaged.billingCycle = .custom(days: 0)
        try repository.update(damaged)
        vm.load()
        #expect(vm.normalizationError as? BillingCycle.ValidationError == .invalidCustomDays(0))
        #expect(vm.filteredMonthlyAggregation == nil)
        #expect(vm.filteredItems == [damaged])
        #expect(vm.sections.flatMap(\.items) == [damaged])
        #expect(vm.error == nil)
        vm.sortOrder = .amountAsc
        #expect(vm.normalizationErrors[source.id] as? BillingCycle.ValidationError == .invalidCustomDays(0))
        try repository.update(source)
        vm.load()
        #expect(vm.normalizationError == nil)
        #expect(vm.normalizationErrors.isEmpty)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 124)
    }
    @MainActor
    private final class InMemoryRecurringItemRepository: RecurringItemRepository {
        private var items: [RecurringItem]
        private var remainingDeleteFailures: Int

        init(items: [RecurringItem], deleteFailures: Int = 0) {
            self.items = items
            self.remainingDeleteFailures = deleteFailures
        }

        func fetchAll() throws -> [RecurringItem] { items }
        func fetchActive() throws -> [RecurringItem] { items.filter { $0.status.countsInTotals } }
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
        func delete(id: UUID) throws {
            if remainingDeleteFailures > 0 {
                remainingDeleteFailures -= 1
                throw DeleteFailure.rejected
            }
            items.removeAll { $0.id == id }
        }
        func saveAll(_ items: [RecurringItem]) throws { self.items.append(contentsOf: items) }
        func deleteAll() throws { items.removeAll() }
    }

    private enum DeleteFailure: Error {
        case rejected
    }

    private enum RateProviderError: Error, Sendable {
        case unavailable
    }

    private enum RateResponse: Sendable {
        case success(ExchangeRateSnapshot)
        case failure(RateProviderError)
    }

    private actor RecordingExchangeRateProvider: ExchangeRateProvider {
        let revisions: ExchangeRateRevisions?
        private var responses: [RateResponse]
        private var requestCount = 0

        init(responses: [RateResponse], revisions: ExchangeRateRevisions? = nil) {
            self.responses = responses
            self.revisions = revisions
        }

        func latestSnapshot() async throws -> ExchangeRateSnapshot {
            requestCount += 1
            guard !responses.isEmpty else { throw RateProviderError.unavailable }

            switch responses.removeFirst() {
            case let .success(snapshot):
                await revisions?.accept(snapshot, delivery: UInt64(requestCount))
                return snapshot
            case let .failure(error):
                throw error
            }
        }

        func requests() -> Int { requestCount }
    }

    private actor DeferredExchangeRateProvider: ExchangeRateProvider {
        private var continuations: [CheckedContinuation<ExchangeRateSnapshot, Error>] = []
        private var requestCount = 0
        private var requestWaiters: [CheckedContinuation<Void, Never>] = []
        private let cancelled = OSAllocatedUnfairLock(initialState: 0)

        func requests() -> Int { requestCount }
        nonisolated var cancellations: Int { cancelled.withLock { $0 } }

        func failFirst() {
            continuations.removeFirst().resume(throwing: RateProviderError.unavailable)
        }

        func latestSnapshot() async throws -> ExchangeRateSnapshot {
            requestCount += 1
            let waiters = requestWaiters
            requestWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }

            // Deliberately allow late delivery even if the operation has been cancelled.
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    continuations.append(continuation)
                }
            } onCancel: {
                self.cancelled.withLock { $0 += 1 }
            }
        }

        func waitForRequests(_ expectedCount: Int) async {
            guard requestCount < expectedCount else { return }
            await withCheckedContinuation { continuation in
                requestWaiters.append(continuation)
            }
        }

        func resumeRequest(at index: Int, with snapshot: ExchangeRateSnapshot) {
            guard continuations.indices.contains(index) else { return }
            continuations.remove(at: index).resume(returning: snapshot)
        }
    }

    @Test("Pull rereads domestic data without a quotation request")
    func domesticManualRefresh() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let source = InMemoryRecurringItemRepository(items: [
            item(title: "Local", amount: 120, currencyCode: "RUB")
        ])
        let provider = RecordingExchangeRateProvider(responses: [])
        let vm = LibraryViewModel(getLibraryItems: GetLibraryItems(repository: source),
                                  deleteRecurringItem: DeleteRecurringItem(repository: source),
                                  preferences: fixture.repository, exchangeRateProvider: provider)
        vm.load()
        try source.save(item(title: "New", amount: 80, currencyCode: "RUB"))
        await vm.refresh()
        #expect(vm.summaryCount == 2)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 200)
        #expect(vm.subtotalStatus.lines.isEmpty)
        #expect(!vm.isRecalculating)
        #expect(await provider.requests() == 0)
    }

    @Test("Pull and automatic calculation wait for one publication", arguments: [false, true])
    func overlappingWaiters(cancelOwner: Bool) async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = DeferredExchangeRateProvider()
        let vm = viewModel(items: [item(title: "USD", amount: 2, currencyCode: "USD")],
                           preferences: fixture.repository, provider: provider)
        var finished: [String] = []
        let manual = Task {
            await vm.refresh()
            finished.append("manual")
        }
        await provider.waitForRequests(1)
        let revision = vm.aggregationRevision
        // Resume the test on MainActor once the second caller has entered the
        // synchronous registration path. It must suspend before control returns.
        var automatic: Task<Void, Never>?
        await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
            automatic = Task { @MainActor in
                entered.resume(returning: ())
                await vm.refreshCurrencyAggregation(revision: revision)
                finished.append("automatic")
            }
        }
        #expect(finished.isEmpty)
        #expect(vm.subtotalStatus.isPending)
        if cancelOwner {
            manual.cancel()
            await manual.value
            #expect(finished == ["manual"])
            #expect(vm.isRefreshingFX)
        }
        await provider.resumeRequest(at: 0, with: snapshot(rubRate: 95))
        await automatic?.value
        await manual.value
        #expect(finished.sorted() == ["automatic", "manual"])
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 190)
        #expect(!vm.isRefreshingFX)
        #expect(await provider.requests() == 1)
        #expect(provider.cancellations == 0)
    }

    @Test("The last cancelled waiter releases ownership even if the transport ignores cancellation")
    func cancelledPullCanRecover() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = DeferredExchangeRateProvider()
        let vm = viewModel(items: [item(title: "Foreign", amount: 2, currencyCode: "USD")],
                           preferences: fixture.repository, provider: provider)
        let first = Task { await vm.refresh() }
        await provider.waitForRequests(1)
        let oldRevision = vm.aggregationRevision
        first.cancel()
        await first.value
        #expect(provider.cancellations == 1)
        #expect(!vm.isRecalculating)
        #expect(!vm.subtotalStatus.showsAmount)
        #expect(vm.subtotalStatus.lines.isEmpty)

        let next = Task { await vm.refresh() }
        await provider.waitForRequests(2)
        #expect(vm.aggregationRevision > oldRevision)
        await provider.resumeRequest(at: 0, with: snapshot(rubRate: 42))
        #expect(vm.isRefreshingFX)
        await provider.resumeRequest(at: 0, with: snapshot(rubRate: 100))
        await next.value
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 200)
        #expect(!vm.isRecalculating)
        #expect(await provider.requests() == 2)
    }

    @Test("Failed pull is terminal for the revision, a later gesture can recover")
    func failedPullCanRecover() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = DeferredExchangeRateProvider()
        let vm = viewModel(items: [item(title: "Local", amount: 150, currencyCode: "RUB"),
                                   item(title: "Foreign", amount: 1, currencyCode: "USD")],
                           preferences: fixture.repository, provider: provider)
        let pull = Task { await vm.refresh() }
        await provider.waitForRequests(1)
        let revision = vm.aggregationRevision
        await provider.failFirst()
        await pull.value
        #expect(!vm.isRecalculating)
        #expect(vm.subtotalStatus.isPartial)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 150)
        await vm.refreshCurrencyAggregation(revision: revision)
        #expect(await provider.requests() == 1)

        let recovered = Task { await vm.refresh() }
        await provider.waitForRequests(2)
        await provider.resumeRequest(at: 0, with: snapshot(rubRate: 100))
        await recovered.value
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 250)
        #expect(vm.subtotalStatus.lines.isEmpty)
        #expect(await provider.requests() == 2)
    }

    @Test("A manual reload retains the accepted input and the original rate until replacement")
    func retainConfirmedSubtotal() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = DeferredExchangeRateProvider()
        let vm = viewModel(items: [item(title: "Foreign", amount: 2, currencyCode: "USD")],
                           preferences: fixture.repository, provider: provider)
        let initial = Task { await vm.refresh() }
        await provider.waitForRequests(1)
        let stale = snapshot(rubRate: 90, freshness: .stale(age: 25_200))
        await provider.resumeRequest(at: 0, with: stale)
        await initial.value
        let accepted = try #require(vm.filteredMonthlyAggregation)
        #expect(accepted.total?.amount == 180)
        #expect(accepted.rateMetadata == SpendAggregationRateMetadata(snapshot: stale))
        let diagnostics = vm.subtotalStatus.lines
        #expect(diagnostics.count == 1)

        let reload = Task { await vm.refresh() }
        await provider.waitForRequests(2)
        #expect(vm.filteredMonthlyAggregation == accepted)
        #expect(vm.subtotalStatus.isPending && vm.subtotalStatus.showsAmount)
        #expect(vm.subtotalStatus.lines.last == diagnostics.first)
        await provider.resumeRequest(at: 0, with: snapshot(rubRate: 95))
        await reload.value
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 190)
        #expect(vm.subtotalStatus.lines.isEmpty)
        #expect(await provider.requests() == 2)
    }

    @Test("Search, filter and amount sort replace the pending population before a late quote")
    func filteredPullSupersession() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = DeferredExchangeRateProvider()
        let vm = viewModel(items: [
            item(title: "Match Local", amount: 300, currencyCode: "RUB"),
            item(title: "Match Foreign", amount: 2, currencyCode: "USD"),
            item(title: "Other", amount: 500, currencyCode: "RUB"),
            item(title: "Match Paused", amount: 20, currencyCode: "RUB", status: .paused)
        ], preferences: fixture.repository, provider: provider)
        let manual = Task { await vm.refresh() }
        await provider.waitForRequests(1)
        let old = vm.aggregationRevision
        await waitForFilteredItemsChange(in: vm) {
            vm.searchText = "Match"
            #expect(!vm.subtotalStatus.showsAmount)
        }
        await manual.value
        #expect(vm.aggregationRevision > old)
        #expect(!vm.isRecalculating)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 300)
        #expect(!vm.subtotalStatus.showsAmount)

        vm.activeFilter = .active
        vm.sortOrder = .amountAsc
        let revision = vm.aggregationRevision
        let current = Task { await vm.refreshCurrencyAggregation(revision: revision) }
        await provider.waitForRequests(2)
        #expect(vm.filteredItems.count == 2)
        #expect(!vm.subtotalStatus.showsAmount)
        await provider.resumeRequest(at: 0, with: snapshot(rubRate: 250))
        #expect(vm.isRefreshingFX)
        await provider.resumeRequest(at: 0, with: snapshot(rubRate: 90))
        await current.value
        #expect(vm.filteredItems.map(\.title) == ["Match Foreign", "Match Local"])
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 480)
        #expect(vm.summaryCount == 2)
        #expect(!vm.isRefreshingFX)
        #expect(await provider.requests() == 2)
    }

    @Test("Replacing a pending conversion with a RUB subset releases the gesture")
    func domesticFilterEndsPull() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = DeferredExchangeRateProvider()
        let vm = viewModel(items: [
            item(title: "Current", amount: 100, currencyCode: "RUB"),
            item(title: "Foreign", amount: 1, currencyCode: "USD", status: .paused)
        ], preferences: fixture.repository, provider: provider)
        vm.sortOrder = .amountAsc
        let pull = Task { await vm.refresh() }
        await provider.waitForRequests(1)
        vm.activeFilter = .active
        await pull.value
        #expect(provider.cancellations == 1)
        #expect(!vm.isRecalculating)
        #expect(vm.subtotalStatus.lines.isEmpty)
        await provider.resumeRequest(at: 0, with: snapshot())
        await refresh(vm)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 100)
        #expect(vm.filteredItems.map(\.title) == ["Current"])
        #expect(await provider.requests() == 1)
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
        let suiteName = "LibraryTotalTests.\(UUID().uuidString)"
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
        rubRate: Decimal = 80,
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
        id: UUID = UUID(),
        title: String,
        amount: Decimal,
        currencyCode: String,
        cycle: BillingCycle = .monthly,
        status: ItemStatus = .active,
        startDate: Date = .now,
        nextChargeDate: Date = .now,
        autoRenew: Bool = true,
        endDate: Date? = nil,
        createdAt: Date = .now,
        archivedAt: Date? = nil
    ) -> RecurringItem {
        RecurringItem(
            id: id,
            title: title,
            amount: amount,
            currencyCode: currencyCode,
            billingCycle: cycle,
            startDate: BillingCivilDay.calendar.startOfDay(for: startDate),
            nextChargeDate: BillingCivilDay.calendar.startOfDay(for: nextChargeDate),
            autoRenew: autoRenew,
            endDate: endDate.map { BillingCivilDay.calendar.startOfDay(for: $0) },
            status: status,
            createdAt: createdAt,
            archivedAt: archivedAt
        )
    }

    private func viewModel<Provider: ExchangeRateProvider>(
        items: [RecurringItem],
        preferences: UserPreferencesRepository,
        provider: Provider,
        searchDebounceDelay: Duration = .zero
    ) -> LibraryViewModel {
        let repository = InMemoryRecurringItemRepository(items: items)
        return LibraryViewModel(
            getLibraryItems: GetLibraryItems(repository: repository),
            deleteRecurringItem: DeleteRecurringItem(repository: repository),
            preferences: preferences,
            exchangeRateProvider: provider,
            aggregateRecurringSpend: AggregateRecurringSpendUseCase(),
            searchDebounceDelay: searchDebounceDelay
        )
    }

    private func refresh(_ viewModel: LibraryViewModel) async {
        await viewModel.refreshCurrencyAggregation(revision: viewModel.aggregationRevision)
    }

    private func waitForFilteredItemsChange(
        in viewModel: LibraryViewModel,
        action: () -> Void
    ) async {
        await withCheckedContinuation { continuation in
            withObservationTracking {
                _ = viewModel.filteredItems
            } onChange: {
                continuation.resume()
            }
            action()
        }
    }

    @Test("Mixed currencies are converted before the current filtered subtotal")
    func mixedCurrenciesConvertBeforeAggregation() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let usd = try decimal("12.99")
        let rubRate = try decimal("76.76")
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(rubRate: rubRate))
        ])
        let vm = viewModel(
            items: [
                item(title: "IVI", amount: 299, currencyCode: "RUB"),
                item(title: "Apple TV+", amount: usd, currencyCode: "USD")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        guard case let .partial(initialTotal, missingCodes, _) = vm.filteredMonthlyAggregation else {
            Issue.record("Expected truthful partial subtotal before the snapshot arrives")
            return
        }
        #expect(!vm.subtotalStatus.showsAmount)
        #expect(initialTotal.amount == 299)
        #expect(missingCodes == ["USD"])

        await refresh(vm)

        #expect(vm.filteredMonthlyAggregation?.total?.amount == Decimal(299) + usd * rubRate)
        #expect(vm.filteredMonthlyAggregation?.total?.currencyCode == "RUB")
        #expect(vm.filteredMonthlyAggregation?.isComplete == true)
        #expect(vm.filteredItems.map(\.title) == ["Apple TV+", "IVI"])
        #expect(vm.filteredItems.map(\.currencyCode) == ["USD", "RUB"])
    }

    @Test("Unavailable rates never create a raw mixed-currency total")
    func unavailableRatesNeverCreateRawMixedTotal() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.failure(.unavailable)])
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

        guard case let .partial(total, missingCodes, _) = vm.filteredMonthlyAggregation else {
            Issue.record("Expected partial subtotal when only the foreign rate is unavailable")
            return
        }
        #expect(total.amount == 500)
        #expect(total.amount != 510)
        #expect(missingCodes == ["USD"])
    }

    @Test("Foreign-only subtotal is unavailable rather than a fake zero")
    func foreignOnlySubtotalIsUnavailable() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [.failure(.unavailable)])
        let vm = viewModel(
            items: [item(title: "Spotify", amount: 12, currencyCode: "USD")],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        guard case let .unavailable(reportingCode, missingCodes, reason, _) = vm.filteredMonthlyAggregation else {
            Issue.record("Expected unavailable state without a convertible amount")
            return
        }
        #expect(reportingCode == "RUB")
        #expect(missingCodes == ["USD"])
        #expect(reason == .noConvertibleAmounts)
        #expect(vm.filteredMonthlyAggregation?.total == nil)
    }

    @Test("Same-currency subtotal does not request exchange rates")
    func sameCurrencySubtotalDoesNotRequestRates() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [])
        let vm = viewModel(
            items: [
                item(title: "IVI", amount: 299, currencyCode: "RUB"),
                item(title: "KION", amount: 199, currencyCode: "RUB")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        #expect(vm.filteredMonthlyAggregation?.total?.amount == 498)
        #expect(await provider.requests() == 0)
    }

    @Test("Annual subscriptions retain monthly normalization before conversion")
    func annualSubscriptionUsesMonthlyNormalization() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [])
        let vm = viewModel(
            items: [item(title: "Annual", amount: 1_200, currencyCode: "RUB", cycle: .annual)],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()

        #expect(vm.filteredMonthlyAggregation?.total?.amount == 100)
    }

    @Test("Visible trials, paused and cancelled rows count without contributing to monthly cost")
    func visibleRowsAndCurrentSubtotal() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [])
        let vm = viewModel(
            items: [
                item(title: "Active", amount: 300, currencyCode: "RUB"),
                item(title: "Trial", amount: 200, currencyCode: "RUB", status: .trial),
                item(title: "Cancelled", amount: 900, currencyCode: "RUB", status: .cancelled),
                item(title: "Paused", amount: 800, currencyCode: "RUB", status: .paused),
                item(title: "Archived", amount: 700, currencyCode: "RUB", status: .archived)
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()

        #expect(vm.summaryCount == 4)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 300)
        for filter in [LibraryViewModel.StatusFilter.trial, .paused, .cancelled] {
            vm.activeFilter = filter
            #expect(vm.summaryCount == 1)
            #expect(vm.filteredMonthlyAggregation?.isComplete == true)
            #expect(vm.filteredMonthlyAggregation?.total?.amount == 0)
        }
    }

    @Test("Search and status narrow the subtotal without hiding future or expired rows")
    func searchedObligations() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let today = try CivilDate(year: 2026, month: 3, day: 15)
        let now = try scheduleDate(2026, 3, 15)
        let yesterday = try scheduleDate(2026, 3, 14)
        let tomorrow = try scheduleDate(2026, 3, 16)
        let rows = [
            item(title: "Match current", amount: 125, currencyCode: "RUB", startDate: now, nextChargeDate: now),
            item(title: "Match trial", amount: 200, currencyCode: "USD", status: .trial, startDate: now, nextChargeDate: now),
            item(title: "Match future", amount: 300, currencyCode: "USD", startDate: tomorrow, nextChargeDate: tomorrow),
            item(title: "Match expired", amount: 400, currencyCode: "USD", startDate: yesterday, nextChargeDate: yesterday,
                 autoRenew: true, endDate: yesterday),
            item(title: "Other", amount: 75, currencyCode: "RUB", startDate: now, nextChargeDate: now)
        ]
        let vm = try canonicalViewModel(items: rows, preferences: fixture.repository, today: today)
        vm.load()
        #expect(vm.summaryCount == 5)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 200)
        await waitForFilteredItemsChange(in: vm) { vm.searchText = "Match" }
        #expect(vm.summaryCount == 4)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 125)
        #expect(vm.filteredMonthlyAggregation?.isComplete == true)
        vm.activeFilter = .active
        #expect(vm.summaryCount == 3)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 125)
        vm.activeFilter = .trial
        #expect(vm.summaryCount == 1)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 0)
    }

    @Test("Only price sorting requires rates for visible foreign rows outside current obligations")
    func excludedForeignRowsOnlyNeedRatesForSorting() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let now = try scheduleDate(2026, 3, 15)
        let provider = RecordingExchangeRateProvider(responses: [.success(snapshot(rubRate: 100))])
        let repository = InMemoryRecurringItemRepository(items: [
            item(title: "Paid", amount: 150, currencyCode: "RUB", startDate: now, nextChargeDate: now),
            item(title: "Trial", amount: 2, currencyCode: "USD", status: .trial, startDate: now, nextChargeDate: now),
            item(title: "Paused", amount: 1, currencyCode: "USD", status: .paused, startDate: now, nextChargeDate: now)
        ])
        let vm = LibraryViewModel(
            getLibraryItems: GetLibraryItems(repository: repository),
            deleteRecurringItem: DeleteRecurringItem(repository: repository),
            preferences: fixture.repository, exchangeRateProvider: provider,
            now: { now }, timeZone: { .gmt }
        )
        vm.load()
        await refresh(vm)
        #expect(await provider.requests() == 0)
        #expect(vm.summaryCount == 3)
        #expect(vm.filteredMonthlyAggregation?.isComplete == true)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 150)
        #expect(vm.fxResult == nil)
        let revision = vm.aggregationRevision
        vm.sortOrder = .amountAsc
        #expect(vm.aggregationRevision > revision)
        await refresh(vm)
        #expect(await provider.requests() == 1)
        #expect(vm.filteredItems.map(\.title) == ["Paused", "Paid", "Trial"])
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 150)
        #expect(vm.filteredMonthlyAggregation?.rateMetadata == nil)
        #expect(vm.fxResult == nil)
    }

    @Test("Sorting the separate archive requests rates once without converting the domestic subtotal")
    func archiveAmountSortSchedulesRatesOnce() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let now = try scheduleDate(2026, 3, 15)
        let revisions = ExchangeRateRevisions()
        let provider = RecordingExchangeRateProvider(
            responses: [.success(snapshot(rubRate: 100))], revisions: revisions
        )
        let current = item(title: "Current", amount: 150, currencyCode: "RUB", startDate: now, nextChargeDate: now)
        let local = item(title: "Local", amount: 120, currencyCode: "RUB", status: .archived,
                         startDate: now, nextChargeDate: now, archivedAt: now)
        let foreign = item(title: "Foreign", amount: 1, currencyCode: "USD",
                           startDate: now, nextChargeDate: now, archivedAt: now)
        let repository = InMemoryRecurringItemRepository(items: [current, local, foreign])
        let vm = LibraryViewModel(
            getLibraryItems: GetLibraryItems(repository: repository),
            deleteRecurringItem: DeleteRecurringItem(repository: repository),
            preferences: fixture.repository, exchangeRateProvider: provider,
            now: { now }, timeZone: { .gmt }
        )
        vm.load()
        let initialRevision = vm.aggregationRevision
        await refresh(vm)
        #expect(await provider.requests() == 0)
        #expect(vm.summaryCount == 1)
        let subtotal = RecurringSpendAggregationResult.complete(
            total: try Money(amount: 150, currencyCode: "RUB"), rateMetadata: nil
        )
        #expect(vm.filteredMonthlyAggregation == subtotal)

        vm.sortOrder = .amountAsc
        #expect(vm.subtotalStatus.lines.isEmpty)
        let sortRevision = vm.aggregationRevision
        try #require(sortRevision == initialRevision + 1)
        #expect(vm.subtotalStatus.showsAmount)
        #expect(vm.sections.last?.id == "archived")
        #expect(vm.sections.last?.items == [local, foreign])
        await vm.refreshCurrencyAggregation(revision: sortRevision)
        #expect(await provider.requests() == 1)
        #expect(vm.sections.last?.items == [foreign, local])
        #expect(vm.subtotalStatus.lines.isEmpty)
        #expect(vm.aggregationRevision == sortRevision)
        #expect(vm.summaryCount == 1)
        #expect(vm.filteredMonthlyAggregation == subtotal)
        #expect(vm.fxResult == nil)

        // A shared publication reorders the archive without scheduling another request.
        revisions.accept(snapshot(rubRate: 140), delivery: 2)
        #expect(vm.sections.last?.items == [local, foreign])
        #expect(vm.aggregationRevision == sortRevision)
        await refresh(vm)
        #expect(await provider.requests() == 1)
        #expect(vm.summaryCount == 1)
        #expect(vm.filteredMonthlyAggregation == subtotal)
        #expect(vm.fxResult == nil)
    }

    @Test("Expired finite items do not contribute to the current Library subtotal")
    func expiredFiniteItemIsExcludedFromCurrentSubtotal() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let calendar = Calendar(identifier: .gregorian)
        let endDate = try #require(calendar.date(byAdding: .day, value: -1, to: .now))
        let startDate = try #require(calendar.date(byAdding: .month, value: -1, to: endDate))
        let vm = viewModel(
            items: [
                item(title: "Current", amount: 100, currencyCode: "RUB"),
                item(
                    title: "Expired finite",
                    amount: 900,
                    currencyCode: "RUB",
                    startDate: startDate,
                    nextChargeDate: endDate,
                    autoRenew: false,
                    endDate: endDate
                )
            ],
            preferences: fixture.repository,
            provider: RecordingExchangeRateProvider(responses: [])
        )

        vm.load()

        #expect(vm.filteredMonthlyAggregation?.total?.amount == 100)
    }

    @Test("Default sections preserve all lifecycle variants, expiry boundaries, archive precedence and totals")
    func defaultSectionsUseCurrentSemantics() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let today = try CivilDate(year: 2026, month: 3, day: 15)
        let start = try scheduleDate(2026, 2, 15)
        let yesterday = try scheduleDate(2026, 3, 14)
        let now = try scheduleDate(2026, 3, 15)
        let tomorrow = try scheduleDate(2026, 3, 16)
        let active = [
            item(title: "Active", amount: 100, currencyCode: "RUB", startDate: start, nextChargeDate: now),
            item(title: "Due soon", amount: 100, currencyCode: "RUB", status: .dueSoon, startDate: start, nextChargeDate: tomorrow),
            item(title: "Due today", amount: 100, currencyCode: "RUB", status: .dueToday, startDate: start, nextChargeDate: now),
            item(title: "Overdue", amount: 100, currencyCode: "RUB", status: .overdue, startDate: start, nextChargeDate: now),
            item(title: "Failed", amount: 100, currencyCode: "RUB", status: .failed, startDate: start, nextChargeDate: now),
            item(title: "Ends today", amount: 100, currencyCode: "RUB", startDate: start, nextChargeDate: now, autoRenew: false, endDate: now),
            item(title: "Ends tomorrow", amount: 100, currencyCode: "RUB", startDate: start, nextChargeDate: tomorrow, autoRenew: false, endDate: tomorrow)
        ]
        let legacy = item(title: "Legacy archivedAt", amount: 100, currencyCode: "RUB", startDate: start, nextChargeDate: now, archivedAt: yesterday)
        let trial = item(title: "Trial", amount: 100, currencyCode: "RUB", status: .trial, startDate: start, nextChargeDate: now)
        let paused = item(title: "Paused", amount: 100, currencyCode: "RUB", status: .paused, startDate: start, nextChargeDate: now)
        let cancelled = item(title: "Cancelled", amount: 100, currencyCode: "RUB", status: .cancelled, startDate: start, nextChargeDate: now)
        let completed = item(title: "Completed", amount: 100, currencyCode: "RUB", startDate: start, nextChargeDate: yesterday, autoRenew: false, endDate: yesterday)
        let completedCancelled = item(title: "Completed cancelled", amount: 100, currencyCode: "RUB", status: .cancelled, startDate: start, nextChargeDate: yesterday, autoRenew: false, endDate: yesterday)
        let archived = item(title: "Archived", amount: 100, currencyCode: "RUB", status: .archived, startDate: start, nextChargeDate: yesterday, autoRenew: false, endDate: yesterday, archivedAt: yesterday)
        let items = active + [legacy, trial, paused, cancelled, completed, completedCancelled, archived]
        let vm = try canonicalViewModel(items: Array(items.reversed()), preferences: fixture.repository, today: today)
        vm.load()
        #expect(vm.error == nil)
        #expect(vm.sections.map(\.id) == ["active", "trial", "paused", "cancelled", "past", "archived"])
        #expect(vm.sections.map(\.title) == [String(localized: "Активные"), String(localized: "Пробные"), String(localized: "Пауза"), String(localized: "Отменённые"), String(localized: "Завершённые"), String(localized: "Архив")])
        #expect(vm.sections.flatMap(\.items).count == items.count)
        #expect(Set(vm.sections.flatMap(\.items).map(\.id)) == Set(items.map(\.id)))
        #expect(vm.summaryCount == 12)
        #expect(vm.filteredItems.count == 12)
        #expect(vm.sections.first?.items.map(\.title) == ["Active", "Due today", "Ends today", "Failed", "Overdue", "Due soon", "Ends tomorrow"])
        let repository = InMemoryRecurringItemRepository(items: items)
        let obligations = try GetAnalyticsCurrentObligations(repository: repository).execute(today: today)
        let expectedTitles: Set<String> = ["Active", "Due soon", "Due today", "Overdue", "Failed", "Ends today", "Ends tomorrow"]
        #expect(Set(obligations.map(\.title)) == expectedTitles)
        #expect(obligations.count == 7)
        // All rows have the same price. Check each contributor so a swap cannot pass at 700.
        for row in items {
            let single = try canonicalViewModel(items: [row], preferences: fixture.repository, today: today)
            single.load()
            let contribution: Decimal = expectedTitles.contains(row.title) ? 100 : 0
            #expect(single.filteredMonthlyAggregation?.total?.amount == contribution, "\(row.title)")
        }
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 700)
        let analytics = AnalyticsViewModel(
            getCurrentObligations: GetAnalyticsCurrentObligations(repository: repository),
            getForecast: GetAnalyticsForecast(repository: repository),
            preferences: fixture.repository, now: { now }, timeZone: { .gmt }
        )
        analytics.load()
        #expect(analytics.screenState.includedItemCount == 7)
        #expect(analytics.screenState.monthlyAggregation?.total?.amount == 700)
        #expect(vm.filteredMonthlyAggregation == analytics.screenState.monthlyAggregation)

        vm.sortOrder = .name
        let names = vm.sections.map { $0.items.map(\.title) }
        #expect(names == [["Active", "Due soon", "Due today", "Ends today", "Ends tomorrow", "Failed", "Overdue"], ["Trial"], ["Paused"], ["Cancelled"], ["Completed", "Completed cancelled"], ["Archived", "Legacy archivedAt"]])
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 700)

        vm.activeFilter = .active
        #expect(vm.sections.count == 1)
        #expect(vm.sections.first?.title == nil)
        #expect(Set(vm.sections.flatMap(\.items).map(\.id)) == Set((active + [completed]).map(\.id)))
        #expect(vm.summaryCount == 8)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 700)
        vm.activeFilter = .cancelled
        #expect(vm.sections.first?.title == nil)
        #expect(Set(vm.sections.flatMap(\.items).map(\.id)) == Set([cancelled.id, completedCancelled.id]))
        vm.activeFilter = .archived
        #expect(vm.sections.first?.title == nil)
        #expect(vm.sections.flatMap(\.items) == [archived, legacy])
        #expect(vm.summaryCount == 0)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 0)
    }

    @Test("Default sections omit empty groups even when the archive is the only group")
    func defaultSectionsOmitEmptyGroups() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let today = try CivilDate(year: 2026, month: 3, day: 15)
        let now = try scheduleDate(2026, 3, 15)
        let archived = item(title: "Archived", amount: 100, currencyCode: "RUB", status: .archived, startDate: now, nextChargeDate: now, archivedAt: now)
        let paused = item(title: "Paused", amount: 100, currencyCode: "RUB", status: .paused, startDate: now, nextChargeDate: now)
        let archiveOnly = try canonicalViewModel(items: [archived], preferences: fixture.repository, today: today)
        archiveOnly.load()
        #expect(archiveOnly.filteredItems.isEmpty)
        #expect(archiveOnly.sections.map(\.id) == ["archived"])
        #expect(archiveOnly.sections.flatMap(\.items) == [archived])
        let pausedOnly = try canonicalViewModel(items: [paused], preferences: fixture.repository, today: today)
        pausedOnly.load()
        #expect(pausedOnly.sections.map(\.id) == ["paused"])
        #expect(pausedOnly.sections.flatMap(\.items) == [paused])
        let empty = try canonicalViewModel(items: [], preferences: fixture.repository, today: today)
        empty.load()
        #expect(empty.sections.isEmpty)
    }

    @Test("Delete failure remains observable and a retry can succeed")
    func deleteFailurePersistsUntilRetry() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let target = item(title: "Spotify", amount: 199, currencyCode: "RUB")
        let repository = InMemoryRecurringItemRepository(items: [target], deleteFailures: 1)
        let vm = LibraryViewModel(
            getLibraryItems: GetLibraryItems(repository: repository),
            deleteRecurringItem: DeleteRecurringItem(repository: repository),
            preferences: fixture.repository,
            exchangeRateProvider: RecordingExchangeRateProvider(responses: []),
            searchDebounceDelay: .zero
        )
        vm.load()

        #expect(await vm.deleteItem(target) == false)

        #expect(vm.error != nil)
        #expect(vm.failedAction == .delete(itemID: target.id))
        #expect(vm.allItems.map(\.id) == [target.id])

        vm.dismissError()

        #expect(vm.error == nil)
        #expect(vm.failedAction == nil)
        #expect(vm.allItems.map(\.id) == [target.id])

        #expect(await vm.deleteItem(target) == true)

        #expect(vm.error == nil)
        #expect(vm.failedAction == nil)
        #expect(vm.allItems.isEmpty)
    }

    @Test("Search subtotal follows existing filtered-result semantics without another request")
    func searchSubtotalUsesCurrentResultAndReusesSnapshot() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let rubRate = try decimal("80")
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(rubRate: rubRate))
        ])
        let vm = viewModel(
            items: [
                item(title: "Spotify", amount: 10, currencyCode: "USD"),
                item(title: "IVI", amount: 299, currencyCode: "RUB")
            ],
            preferences: fixture.repository,
            provider: provider,
            searchDebounceDelay: .milliseconds(10)
        )

        vm.load()
        await refresh(vm)
        let loadedRevision = vm.aggregationRevision
        await waitForFilteredItemsChange(in: vm) {
            vm.searchText = "IVI"
            vm.searchText = "Spot"
            vm.searchText = "Spotify"
        }

        #expect(vm.searchText == "Spotify")
        #expect(vm.filteredItems.map(\.title) == ["Spotify"])
        #expect(vm.filteredMonthlyAggregation?.total?.amount == Decimal(10) * rubRate)
        #expect(vm.aggregationRevision == loadedRevision)
        await refresh(vm)
        #expect(await provider.requests() == 1)
    }

    @Test("One successful snapshot is shared by the current Library revision")
    func successfulSnapshotIsLoadedOncePerRevision() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot())
        ])
        let vm = viewModel(
            items: [item(title: "Spotify", amount: 10, currencyCode: "USD")],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        #expect(vm.fxResult?.isPreview == true)
        await refresh(vm)
        #expect(vm.fxResult?.isPreview == false)
        #expect(vm.fxResult?.completeness == .complete)
        #expect(!vm.isRefreshingFX)
        await refresh(vm)

        #expect(await provider.requests() == 1)
    }

    @Test("Stale cached snapshots remain visible with stale metadata")
    func staleSnapshotIsRepresentedAsStale() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let age: TimeInterval = 7 * 3_600
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(freshness: .stale(age: age)))
        ])
        let vm = viewModel(
            items: [
                item(title: "RUB", amount: 100, currencyCode: "RUB"),
                item(title: "USD", amount: 2, currencyCode: "USD")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.sortOrder = .amountAsc

        vm.load()
        await refresh(vm)

        #expect(vm.filteredMonthlyAggregation?.rateMetadata?.freshness == .stale(age: age))
        #expect(vm.filteredItems.map(\.title) == ["RUB", "USD"])
    }

    @Test("A stale snapshot without a successful foreign subtotal has no Library stale metadata")
    func staleSnapshotWithoutSuccessfulForeignConversionHasNoMetadata() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let age: TimeInterval = 7 * 3_600
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(freshness: .stale(age: age)))
        ])
        let vm = viewModel(
            items: [
                item(title: "RUB", amount: 100, currencyCode: "RUB"),
                item(title: "GBP", amount: 2, currencyCode: "GBP")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        guard case let .partial(total, missingCodes, metadata) = vm.filteredMonthlyAggregation else {
            Issue.record("Expected a partial Library subtotal")
            return
        }
        #expect(total.amount == 100)
        #expect(missingCodes == ["GBP"])
        #expect(metadata == nil)
    }

    @Test("A stale snapshot without a convertible foreign Library amount remains unavailable")
    func staleSnapshotWithoutConvertibleForeignAmountIsUnavailable() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(freshness: .stale(age: 7 * 3_600)))
        ])
        let vm = viewModel(
            items: [item(title: "GBP", amount: 2, currencyCode: "GBP")],
            preferences: fixture.repository,
            provider: provider
        )

        vm.load()
        await refresh(vm)

        guard case let .unavailable(_, missingCodes, _, metadata) = vm.filteredMonthlyAggregation else {
            Issue.record("Expected an unavailable Library aggregation")
            return
        }
        #expect(missingCodes == ["GBP"])
        #expect(metadata == nil)
        #expect(vm.filteredMonthlyAggregation?.total == nil)
    }

    @Test("Amount sorting compares monthly reporting values instead of raw cross-currency decimals")
    func amountSortingUsesConvertedMonthlyValues() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let rub = item(title: "100 RUB", amount: 100, currencyCode: "RUB")
        let usd = item(title: "2 USD", amount: 2, currencyCode: "USD")
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(rubRate: 100))
        ])
        let vm = viewModel(
            items: [rub, usd],
            preferences: fixture.repository,
            provider: provider
        )

        vm.sortOrder = .amountAsc
        vm.load()
        await refresh(vm)

        #expect(vm.filteredItems.map(\.title) == ["100 RUB", "2 USD"])
        let totalBeforeDescending = vm.filteredMonthlyAggregation?.total

        vm.sortOrder = .amountDesc

        #expect(vm.filteredItems.map(\.title) == ["2 USD", "100 RUB"])
        #expect(vm.filteredMonthlyAggregation?.total == totalBeforeDescending)
        #expect(rub.amount == 100)
        #expect(rub.currencyCode == "RUB")
        #expect(usd.amount == 2)
        #expect(usd.currencyCode == "USD")
        #expect(await provider.requests() == 1)
    }

    @Test("Same-currency amount sorting does not request exchange rates")
    func sameCurrencyAmountSortingDoesNotRequestRates() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [])
        let vm = viewModel(
            items: [
                item(title: "More", amount: 200, currencyCode: "RUB"),
                item(title: "Less", amount: 100, currencyCode: "RUB")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.sortOrder = .amountAsc
        vm.load()
        await refresh(vm)

        #expect(vm.filteredItems.map(\.title) == ["Less", "More"])
        #expect(await provider.requests() == 0)
    }

    @Test("Existing date, name, and recently-added sort modes remain unchanged")
    func nonAmountSortModesRemainUnchanged() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let referenceDate = Date.now
        let vm = viewModel(
            items: [
                item(
                    title: "Alpha",
                    amount: 100,
                    currencyCode: "RUB",
                    nextChargeDate: referenceDate.addingTimeInterval(3 * 86_400),
                    createdAt: referenceDate.addingTimeInterval(86_400)
                ),
                item(
                    title: "Bravo",
                    amount: 200,
                    currencyCode: "RUB",
                    nextChargeDate: referenceDate.addingTimeInterval(2 * 86_400),
                    createdAt: referenceDate.addingTimeInterval(2 * 86_400)
                ),
                item(
                    title: "Zulu",
                    amount: 300,
                    currencyCode: "RUB",
                    nextChargeDate: referenceDate.addingTimeInterval(86_400),
                    createdAt: referenceDate.addingTimeInterval(3 * 86_400)
                )
            ],
            preferences: fixture.repository,
            provider: RecordingExchangeRateProvider(responses: [])
        )

        vm.load()
        #expect(vm.filteredItems.map(\.title) == ["Zulu", "Bravo", "Alpha"])

        vm.sortOrder = .name
        #expect(vm.filteredItems.map(\.title) == ["Alpha", "Bravo", "Zulu"])

        vm.sortOrder = .recentlyAdded
        #expect(vm.filteredItems.map(\.title) == ["Zulu", "Bravo", "Alpha"])
    }

    @Test("Date sorting follows canonical occurrences instead of persisted anchors")
    func dateSortingUsesCanonicalNextChargeDate() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let today = try CivilDate(year: 2026, month: 3, day: 1)
        let annual = item(title: "Annual", amount: 1_200, currencyCode: "RUB", cycle: .annual,
            startDate: try scheduleDate(2026, 1, 1), nextChargeDate: try scheduleDate(2026, 1, 1))
        let weekly = item(title: "Weekly", amount: 100, currencyCode: "RUB", cycle: .weekly,
            startDate: try scheduleDate(2026, 1, 10), nextChargeDate: try scheduleDate(2026, 1, 10))
        let vm = try canonicalViewModel(items: [annual, weekly], preferences: fixture.repository, today: today)
        vm.load()
        #expect(annual.nextChargeDate < weekly.nextChargeDate)
        #expect(vm.nextCharges[weekly.id] == .found(try CivilDate(year: 2026, month: 3, day: 7)))
        #expect(vm.nextCharges[annual.id] == .found(try CivilDate(year: 2027, month: 1, day: 1)))
        #expect(vm.filteredItems.map(\.title) == ["Weekly", "Annual"])
    }

    private func scheduleDate(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try BillingCivilDay.canonicalDate(for: CivilDate(year: year, month: month, day: day))
    }

    private func canonicalViewModel(
        items: [RecurringItem], preferences: UserPreferencesRepository, today: CivilDate,
        zone: TimeZone = .gmt
    ) throws -> LibraryViewModel {
        let repository = InMemoryRecurringItemRepository(items: items)
        let now = try BillingDatePresentation.pickerCarrier(for: today, in: zone)
        return LibraryViewModel(
            getLibraryItems: GetLibraryItems(repository: repository),
            deleteRecurringItem: DeleteRecurringItem(repository: repository), preferences: preferences,
            now: { now }, timeZone: { zone }
        )
    }

    @Test("Library row snapshot obeys canonical boundaries and preserves the anchor", arguments: [
        "jan31", "jan30", "leapClamp", "leapRecovery", "finite", "endToday", "exhausted", "futureStart",
        "paused", "cancelled", "archived", "archivedAt", "trialValid", "trialAmbiguous",
        "today", "futureAnchor", "distantAnchor", "overdue", "failed"
    ])
    func canonicalRowScenarios(_ scenario: String) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        var today = try CivilDate(year: 2026, month: 3, day: 1)
        var source = item(title: scenario, amount: 124, currencyCode: "RUB",
            startDate: try scheduleDate(2026, 1, 1), nextChargeDate: try scheduleDate(2026, 1, 31))
        var expected: LibraryViewModel.NextCharge = .found(try CivilDate(year: 2026, month: 3, day: 31))
        switch scenario {
        case "jan30":
            source.nextChargeDate = try scheduleDate(2026, 1, 30)
            expected = .found(try CivilDate(year: 2026, month: 3, day: 30))
        case "leapClamp", "leapRecovery":
            source.billingCycle = .annual
            source.startDate = try scheduleDate(2024, 2, 29)
            source.nextChargeDate = source.startDate
            today = try CivilDate(year: scenario == "leapClamp" ? 2025 : 2028, month: 2, day: 1)
            expected = .found(try CivilDate(year: today.year, month: 2, day: scenario == "leapClamp" ? 28 : 29))
        case "finite", "endToday", "exhausted":
            source.startDate = try scheduleDate(2026, 10, 15)
            source.nextChargeDate = source.startDate
            source.autoRenew = false
            source.endDate = try scheduleDate(2026, 11, 15)
            today = try CivilDate(year: 2026, month: scenario == "finite" ? 10 : 11, day: scenario == "endToday" ? 15 : 21)
            expected = scenario != "exhausted" ? .found(try CivilDate(year: 2026, month: 11, day: 15)) : .absent
        case "futureStart":
            source.startDate = try scheduleDate(2026, 4, 1)
            expected = .found(try CivilDate(year: 2026, month: 4, day: 30))
        case "paused", "cancelled", "archived":
            source.status = scenario == "paused" ? .paused : (scenario == "cancelled" ? .cancelled : .archived)
            expected = .absent
        case "archivedAt":
            source.archivedAt = try scheduleDate(2026, 2, 1)
            expected = .absent
        case "trialValid", "trialAmbiguous":
            source.status = .trial
            source.trialEndDate = try scheduleDate(2026, 3, 15)
            if scenario == "trialValid" {
                source.nextChargeDate = try scheduleDate(2026, 3, 15)
                expected = .found(try CivilDate(year: 2026, month: 3, day: 15))
            } else {
                expected = .unavailable
            }
        case "today", "futureAnchor", "distantAnchor":
            let year = scenario == "distantAnchor" ? 2030 : 2026
            let day = scenario == "today" ? 1 : 15
            source.nextChargeDate = try scheduleDate(year, 3, day)
            source.startDate = source.nextChargeDate
            expected = .found(try CivilDate(year: year, month: 3, day: day))
        case "overdue": source.status = .overdue
        case "failed": source.status = .failed
        default: break
        }
        let original = source
        let vm = try canonicalViewModel(items: [source], preferences: fixture.repository, today: today)
        vm.load()
        #expect(vm.error == nil)
        #expect(vm.nextCharges[source.id] == expected)
        #expect(vm.allItems == [original])
        #expect(vm.sections.flatMap(\.items).contains(original))
        switch expected {
        case let .found(day):
            #expect(try RecurringScheduleProjector().nextScheduledCharge(for: source, onOrAfter: today) == day)
            #expect(vm.nextChargeLabel(for: source) == (try BillingDatePresentation.string(from: BillingCivilDay.canonicalDate(for: day))))
            #expect(vm.nextChargeErrors.isEmpty)
        case .absent:
            #expect(try RecurringScheduleProjector().nextScheduledCharge(for: source, onOrAfter: today) == nil)
            #expect(vm.nextChargeLabel(for: source) == String(localized: "library.nextCharge.notScheduled"))
            #expect(vm.nextChargeErrors.isEmpty)
        case .unavailable:
            #expect(vm.nextChargeErrors[source.id] as? RecurringScheduleProjectionError == .monetaryScheduleUnavailable)
            #expect(vm.nextChargeLabel(for: source) == String(localized: "library.nextCharge.unavailable"))
        }
    }

    @Test("Date groups, equal-date title/UUID ties and row labels remain stable across recomputes")
    func canonicalSortingAndRecovery() throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let lowID = UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1))
        let highID = UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,2))
        let low = item(id: lowID, title: "Same", amount: 124, currencyCode: "RUB",
            startDate: try scheduleDate(2026, 1, 1), nextChargeDate: try scheduleDate(2026, 1, 31))
        let high = item(id: highID, title: "Same", amount: 124, currencyCode: "RUB",
            startDate: low.startDate, nextChargeDate: low.nextChargeDate)
        let earlier = item(title: "Zulu", amount: 124, currencyCode: "RUB",
            startDate: low.startDate, nextChargeDate: try scheduleDate(2026, 3, 2))
        let alpha = item(title: "Alpha", amount: 124, currencyCode: "RUB",
            startDate: low.startDate, nextChargeDate: low.nextChargeDate)
        var unavailable = item(title: "Error", amount: 124, currencyCode: "RUB", status: .trial,
            startDate: low.startDate, nextChargeDate: low.nextChargeDate)
        unavailable.trialEndDate = try scheduleDate(2026, 3, 15)
        let absent = item(title: "Absent", amount: 124, currencyCode: "RUB", status: .paused,
            startDate: low.startDate, nextChargeDate: low.nextChargeDate)
        let repository = InMemoryRecurringItemRepository(items: [absent, high, unavailable, low, alpha, earlier])
        let instant = try scheduleDate(2026, 3, 1)
        let vm = LibraryViewModel(getLibraryItems: GetLibraryItems(repository: repository),
            deleteRecurringItem: DeleteRecurringItem(repository: repository), preferences: fixture.repository,
            now: { instant }, timeZone: { .gmt })
        vm.load()
        let expected = [earlier.id, alpha.id, low.id, high.id, unavailable.id, absent.id]
        #expect(vm.filteredItems.map(\.id) == expected)
        #expect(vm.nextChargeLabel(for: unavailable) != vm.nextChargeLabel(for: absent))
        vm.sortOrder = .name
        vm.sortOrder = .nextCharge
        #expect(vm.filteredItems.map(\.id) == expected)
        #expect(vm.nextCharges[low.id] == vm.nextCharges[high.id])
        unavailable.nextChargeDate = try scheduleDate(2026, 3, 15)
        try repository.update(unavailable)
        vm.load()
        #expect(vm.nextChargeErrors.isEmpty)
        #expect(vm.nextCharges[unavailable.id] == .found(try CivilDate(year: 2026, month: 3, day: 15)))
    }

    @Test("Unavailable and absent groups use deterministic title/UUID ties", arguments: [true, false])
    func canonicalNonDateTies(_ ambiguous: Bool) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let today = try CivilDate(year: 2026, month: 3, day: 1)
        let anchor = try scheduleDate(2026, 1, 31)
        let status: ItemStatus = ambiguous ? .trial : .paused
        let low = item(id: UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1)),
            title: "Same", amount: 124, currencyCode: "RUB", status: status,
            startDate: anchor, nextChargeDate: anchor)
        let high = item(id: UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,2)),
            title: "Same", amount: 124, currencyCode: "RUB", status: status,
            startDate: anchor, nextChargeDate: anchor)
        let alpha = item(title: "Alpha", amount: 124, currencyCode: "RUB", status: status,
            startDate: anchor, nextChargeDate: anchor)
        let vm = try canonicalViewModel(items: [high, low, alpha], preferences: fixture.repository, today: today)
        vm.load()
        #expect(vm.filteredItems.map(\.id) == [alpha.id, low.id, high.id])
        #expect(vm.nextCharges[low.id] == (ambiguous ? .unavailable : .absent))
    }

    @Test("Local today in positive and negative timezones produces the same canonical date", arguments: [-43_200, 50_400])
    func canonicalTimezoneStability(_ seconds: Int) throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let zone = try #require(TimeZone(secondsFromGMT: seconds))
        let today = try CivilDate(year: 2026, month: 3, day: 1)
        let source = item(title: "Month end", amount: 124, currencyCode: "RUB",
            startDate: try scheduleDate(2026, 1, 1), nextChargeDate: try scheduleDate(2026, 1, 31))
        let vm = try canonicalViewModel(items: [source], preferences: fixture.repository, today: today, zone: zone)
        vm.load()
        #expect(vm.today == today)
        #expect(vm.nextCharges[source.id] == .found(try CivilDate(year: 2026, month: 3, day: 31)))
    }

    @Test("Amount sorting normalizes every supported billing cycle before conversion")
    func amountSortingNormalizesBillingCyclesBeforeConversion() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let normalizedCases: [(String, Decimal, BillingCycle)] = [
            ("Annual", 120, .annual),
            ("Quarterly", 30, .quarterly),
            ("Semiannual", 60, .semiannual),
            ("Weekly", 2, .weekly),
            ("Custom", 3, .custom(days: 10))
        ]

        for (title, amount, cycle) in normalizedCases {
            let provider = RecordingExchangeRateProvider(responses: [
                .success(snapshot(rubRate: 100))
            ])
            let vm = viewModel(
                items: [
                    item(title: title, amount: amount, currencyCode: "USD", cycle: cycle),
                    item(title: "Monthly", amount: 15, currencyCode: "USD")
                ],
                preferences: fixture.repository,
                provider: provider
            )

            vm.sortOrder = .amountAsc
            vm.load()
            await refresh(vm)

            #expect(vm.filteredItems.map(\.title) == [title, "Monthly"])
            #expect(await provider.requests() == 1)
        }
    }

    @Test("Missing rates place unavailable amount keys after comparable values deterministically")
    func unavailableAmountSortKeysNeverFallBackToRawValues() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(rubRate: 100))
        ])
        let vm = viewModel(
            items: [
                item(title: "Known", amount: 100, currencyCode: "RUB"),
                item(title: "Unavailable B", amount: 2, currencyCode: "EUR"),
                item(title: "Unavailable A", amount: 1, currencyCode: "JPY")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.sortOrder = .amountAsc
        vm.load()
        await refresh(vm)

        let expected = ["Known", "Unavailable A", "Unavailable B"]
        #expect(vm.filteredItems.map(\.title) == expected)
        #expect(vm.filteredMonthlyAggregation?.missingCurrencyCodes == ["EUR", "JPY"])

        vm.sortOrder = .amountDesc

        #expect(vm.filteredItems.map(\.title) == expected)
    }

    @Test("Search and status filters keep amount sorting within the visible rows")
    func amountSortingPreservesSearchAndStatusFilterContracts() async throws {
        let fixture = try preferences()
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(rubRate: 100))
        ])
        let vm = viewModel(
            items: [
                item(title: "Match RUB", amount: 100, currencyCode: "RUB"),
                item(title: "Match USD", amount: 2, currencyCode: "USD"),
                item(title: "Other", amount: 500, currencyCode: "RUB"),
                item(title: "Paused Match", amount: 3, currencyCode: "USD", status: .paused)
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.sortOrder = .amountDesc
        vm.load()
        await refresh(vm)

        await waitForFilteredItemsChange(in: vm) {
            vm.searchText = "Match"
        }

        #expect(vm.filteredItems.map(\.title) == ["Paused Match", "Match USD", "Match RUB"])
        #expect(vm.subtotalStatus.showsAmount)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 300)

        vm.activeFilter = .paused

        #expect(vm.filteredItems.map(\.title) == ["Paused Match"])
        #expect(vm.subtotalStatus.lines.isEmpty)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 0)
        #expect(await provider.requests() == 1)
    }

    @Test("Reporting-currency reload recalculates amount keys without resetting sort mode")
    func reportingCurrencyReloadRecalculatesAmountSortKeys() async throws {
        let fixture = try preferences(currencyCode: "RUB")
        defer { fixture.cleanUp() }
        let provider = RecordingExchangeRateProvider(responses: [
            .success(snapshot(rubRate: 100)),
            .success(snapshot(rubRate: 100))
        ])
        let rub = item(title: "RUB", amount: 100, currencyCode: "RUB")
        let usd = item(title: "USD", amount: 2, currencyCode: "USD")
        let vm = viewModel(
            items: [rub, usd],
            preferences: fixture.repository,
            provider: provider
        )

        vm.sortOrder = .amountAsc
        vm.load()
        await refresh(vm)
        #expect(vm.defaultCurrency == "RUB")
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 300)

        fixture.save(currencyCode: "USD")
        vm.load()
        await refresh(vm)

        #expect(vm.defaultCurrency == "USD")
        #expect(vm.sortOrder == .amountAsc)
        #expect(vm.filteredItems.map(\.title) == ["RUB", "USD"])
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 3)
        #expect(rub.currencyCode == "RUB")
        #expect(usd.currencyCode == "USD")
        #expect(await provider.requests() == 2)
    }

    @Test("Obsolete exchange-rate results cannot restore a previous reporting-currency amount order")
    func obsoleteRateResultCannotRestorePreviousAmountSortOrder() async throws {
        let fixture = try preferences(currencyCode: "RUB")
        defer { fixture.cleanUp() }
        let provider = DeferredExchangeRateProvider()
        let vm = viewModel(
            items: [
                item(title: "RUB", amount: 100, currencyCode: "RUB"),
                item(title: "USD", amount: 2, currencyCode: "USD")
            ],
            preferences: fixture.repository,
            provider: provider
        )

        vm.sortOrder = .amountAsc
        vm.load()
        let previousRevision = vm.aggregationRevision
        let previousRefresh = Task {
            await vm.refreshCurrencyAggregation(revision: previousRevision)
        }
        await provider.waitForRequests(1)

        fixture.save(currencyCode: "USD")
        vm.load()
        let currentRevision = vm.aggregationRevision
        let currentRefresh = Task {
            await vm.refreshCurrencyAggregation(revision: currentRevision)
        }
        await provider.waitForRequests(2)

        await provider.resumeRequest(at: 1, with: snapshot(rubRate: 100))
        await currentRefresh.value
        #expect(vm.defaultCurrency == "USD")
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 3)

        await provider.resumeRequest(at: 0, with: snapshot(rubRate: 10))
        await previousRefresh.value

        #expect(vm.defaultCurrency == "USD")
        #expect(vm.aggregationRevision == currentRevision)
        #expect(vm.filteredMonthlyAggregation?.total?.amount == 3)
        #expect(vm.filteredItems.map(\.title) == ["RUB", "USD"])
    }
}
