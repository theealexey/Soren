import Foundation
import os

// MARK: - Monthly Projection

/// Projected total spend for a single calendar month, in reporting currency.
struct MonthlyProjection: Identifiable, Equatable {
    let month: Date
    let total: Decimal
    var id: Date { month }

    /// Short localized month label for the chart axis.
    var shortLabel: String {
        Self.labelFormatter.string(from: month)
    }

    /// `Decimal -> Double` bridge used only by Swift Charts.
    var doubleTotal: Double {
        NSDecimalNumber(decimal: total).doubleValue
    }

    private static let labelFormatter: DateFormatter = {
        let formatter = PresentationLocale.dateFormatter(template: "MMM", calendar: BillingCivilDay.calendar)
        formatter.timeZone = .gmt
        return formatter
    }()
}

/// Retains incomplete FX and schedule results without manufacturing chart zeros.
struct AnalyticsForecastMonthResult {
    let schedule: AnalyticsForecastMonth
    let aggregation: RecurringSpendAggregationResult

    var completeTotal: Decimal? {
        guard schedule.monetaryCompleteness == .complete, aggregation.isComplete else { return nil }
        return aggregation.total?.amount
    }
}

// MARK: - Comparative Spend Models

/// Complete monthly spend for one category, normalized to reporting currency.
struct CategorySpend: Identifiable, Equatable {
    let category: ItemCategory
    let monthlyTotal: Decimal
    let itemCount: Int
    /// Share of the complete monthly total: 0.0 ... 1.0.
    let proportion: Double

    var id: String { category.rawValue }
    var conversionRate: SpendAggregationRateMetadata? = nil
    /// All monthly contributions from the same calculation as the category total.
    var members: [TopSpendRowModel] = []
}

/// Complete monthly spend for one provider, normalized to reporting currency.
struct ProviderSpend: Identifiable, Equatable {
    let id: String
    let name: String
    let monthlyTotal: Decimal
    let itemCount: Int
}

/// Comparable change between two projected months in one reporting currency.
struct AnalyticsTrendComparison: Equatable {
    let earlierMonth: Date
    let laterMonth: Date
    let earlierTotal: Decimal
    let laterTotal: Decimal
    let delta: Decimal
    let currencyCode: String
}

// MARK: - Top Spend Row Model

/// Reporting-currency contribution shared by category detail and Top Subscriptions.
/// `navigationItem` retains the original authoritative amount and currency.
struct TopSpendRowModel: Identifiable, Equatable {
    let id: UUID
    let title: String
    let subtitle: String?
    let monthlyAmount: Decimal
    let currency: String
    let providerTemplate: ProviderTemplate?
    let category: ItemCategory
    let navigationItem: RecurringItem
    var conversionRate: SpendAggregationRateMetadata? = nil
}

// MARK: - Analytics View Model

/// Preserves the current-obligation normalized summary and an independent complete schedule
/// population, sharing one exchange-rate snapshot per calculation revision.
@MainActor @Observable
final class AnalyticsViewModel: ExchangeRateObserver {

    struct SourceIdentity: Equatable {
        let itemsVersion: Int
        let temporalRevision: Int
    }

    // MARK: - State

    private(set) var screenState: AnalyticsScreenState = .empty
    private(set) var isLoaded = false
    private(set) var error: Error?
    /// Identifies the current calculation and invalidates obsolete rate results.
    private(set) var aggregationRevision = 0

    // MARK: - Dependencies

    private let getCurrentObligations: GetAnalyticsCurrentObligations
    private let getForecast: GetAnalyticsForecast
    private let preferences: UserPreferencesRepository
    private let aggregateRecurringSpend: AggregateRecurringSpendUseCase
    private let exchangeRateProvider: any ExchangeRateProvider

    // MARK: - Revision State

    private var items: [RecurringItem] = []
    private var forecast: [AnalyticsForecastMonth] = []
    private var calculationToday: CivilDate?
    var appliedFXRevision: UInt64? { screenState.appliedFXRevision }
    private(set) var isRecalculating = false
    var isRefreshingFX: Bool { isRecalculating && screenState.fxResult != nil }
    private var reportingCurrencyCode = UserPreferences.default.defaultCurrencyCode
    @ObservationIgnored private var refreshSourceIdentity: SourceIdentity?
    @ObservationIgnored private var aggregationTask: Task<Void, Never>?
    @ObservationIgnored private var aggregationWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    // Cancellation handlers can run off the main actor, before their cleanup runs.
    @ObservationIgnored private var activeAggregationWaiters = OSAllocatedUnfairLock(initialState: Set<UUID>())
    @ObservationIgnored private var aggregationFinished = false
    private var normalizedProjections: [RecurringSpendProjection] = []

    // MARK: - Stable Calculation Context

    /// Monthly-normalized values are not tied to a real charge date. A fixed range
    /// lets every grouping use the canonical dated aggregation API consistently.
    private static let normalizedProjectionDate = Date(timeIntervalSinceReferenceDate: 0)
    private static let normalizedProjectionRange: Range<Date> = {
        let start = normalizedProjectionDate
        return start..<start.addingTimeInterval(1)
    }()

    // MARK: - Init

    init(
        getCurrentObligations: GetAnalyticsCurrentObligations,
        getForecast: GetAnalyticsForecast,
        preferences: UserPreferencesRepository = UserPreferencesRepository(),
        aggregateRecurringSpend: AggregateRecurringSpendUseCase = AggregateRecurringSpendUseCase(),
        exchangeRateProvider: any ExchangeRateProvider = StaticExchangeRateProvider(),
        now: @escaping () -> Date = { .now },
        timeZone: @escaping () -> TimeZone = { .current }
    ) {
        self.getCurrentObligations = getCurrentObligations
        self.getForecast = getForecast
        self.preferences = preferences
        self.aggregateRecurringSpend = aggregateRecurringSpend
        self.exchangeRateProvider = exchangeRateProvider
        self.now = now
        self.timeZone = timeZone
        exchangeRateProvider.revisions?.observe(self)
    }

    // MARK: - Load

    func load(forceReload: Bool = false) {
        guard !isLoaded || forceReload else { return }

        aggregationTask?.cancel()
        finishCurrencyAggregation(revision: aggregationRevision)
        aggregationRevision += 1
        refreshSourceIdentity = nil
        activeAggregationWaiters = OSAllocatedUnfairLock(initialState: Set<UUID>())
        aggregationFinished = false
        error = nil

        do {
            let previousCurrency = reportingCurrencyCode
            reportingCurrencyCode = preferences.load().defaultCurrencyCode
            let localToday = try BillingCivilDay.civilDate(containing: now(), in: timeZone())
            let currentObligations = try getCurrentObligations.execute(today: localToday)
            let forecast = try getForecast.execute(today: localToday)
            let retainQuote = previousCurrency == reportingCurrencyCode && calculationToday == localToday
                && currentObligations == items && forecast == self.forecast
                && !screenState.isFXPreview && screenState.fxResult?.metadata != nil
            items = currentObligations
            self.forecast = forecast
            calculationToday = localToday
            let accepted = exchangeRateProvider.revisions?.current
            if accepted == nil, retainQuote, currentCalculationRequiresExchangeRates() {
                isLoaded = true
                return
            }
            rebuildScreenState(snapshot: accepted?.snapshot, today: localToday)
            screenState.appliedFXRevision = currentCalculationRequiresExchangeRates() ? accepted?.id : nil
            screenState.isFXPreview = accepted == nil && currentCalculationRequiresExchangeRates()
            isLoaded = true
        } catch {
            self.error = error
        }
    }

    /// Compatibility entry point retained for the existing category integration test.
    /// It now follows the same revision-safe load path as production Analytics.
    func loadLocalData(forceReload: Bool = false) {
        load(forceReload: forceReload)
    }

    /// Share a pending refresh of the same source, or reload for a new refresh.
    func refresh(sourceIdentity: SourceIdentity) async {
        guard !Task.isCancelled else { return }
        if refreshSourceIdentity != sourceIdentity || aggregationTask == nil
            || activeAggregationWaiters.withLock({ $0.isEmpty }) {
            load(forceReload: true)
            refreshSourceIdentity = sourceIdentity
        }
        await refreshCurrencyAggregation(revision: aggregationRevision)
    }

    func exchangeRatesChanged(_ revision: ExchangeRateRevision) {
        guard isLoaded, error == nil, let calculationToday, appliedFXRevision != revision.id,
              currentCalculationRequiresExchangeRates() else { return }
        rebuildScreenState(snapshot: revision.snapshot, today: calculationToday)
        screenState.appliedFXRevision = revision.id
    }

    /// One rate operation per revision, with all callers waiting for its terminal result.
    func refreshCurrencyAggregation(revision: Int) async {
        guard revision == aggregationRevision,
              !Task.isCancelled,
              !aggregationFinished,
              error == nil,
              currentCalculationRequiresExchangeRates()
        else { return }

        let activeWaiters = activeAggregationWaiters
        let waiterID = UUID()
        activeWaiters.withLock { _ = $0.insert(waiterID) }
        if aggregationTask == nil {
            isRecalculating = true
            aggregationTask = Task { [weak self, exchangeRateProvider] in
                defer { self?.finishCurrencyAggregation(revision: revision) }
                guard !Task.isCancelled, activeWaiters.withLock({ !$0.isEmpty }) else { return }
                do {
                    let snapshot = try await exchangeRateProvider.latestSnapshot()
                    guard let self, !Task.isCancelled, revision == self.aggregationRevision,
                          activeWaiters.withLock({ !$0.isEmpty }),
                          let calculationToday = self.calculationToday else { return }
                    if let current = exchangeRateProvider.revisions?.current {
                        self.exchangeRatesChanged(current)
                    } else {
                        self.rebuildScreenState(snapshot: snapshot, today: calculationToday)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, !Task.isCancelled, revision == self.aggregationRevision,
                          activeWaiters.withLock({ !$0.isEmpty }) else { return }
                    self.screenState.isFXPreview = false
                }
            }
        }

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard !Task.isCancelled, revision == aggregationRevision, !aggregationFinished else {
                    continuation.resume()
                    return
                }
                aggregationWaiters[waiterID] = continuation
            }
        } onCancel: {
            // Mark this waiter inactive immediately, even before main-actor cleanup.
            activeWaiters.withLock { _ = $0.remove(waiterID) }
            Task { @MainActor [weak self] in
                guard let self, revision == self.aggregationRevision else { return }
                self.aggregationWaiters.removeValue(forKey: waiterID)?.resume()
                if activeWaiters.withLock({ $0.isEmpty }) {
                    self.aggregationTask?.cancel()
                    self.finishCurrencyAggregation(revision: revision)
                }
            }
        }
    }

    private func finishCurrencyAggregation(revision: Int) {
        guard revision == aggregationRevision else { return }
        isRecalculating = false
        aggregationFinished = true
        aggregationTask = nil
        activeAggregationWaiters.withLock { $0.removeAll() }
        let waiters = aggregationWaiters.values
        aggregationWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    // MARK: - State Construction

    private func rebuildScreenState(snapshot: ExchangeRateSnapshot?, today: CivilDate) {
        defer { screenState.calculationQuote = snapshot }
        let annualItems = buildAnnualItems(today: today)
        let forecastMonths = forecast.map { month in
            AnalyticsForecastMonthResult(schedule: month, aggregation: aggregateRecurringSpend.execute(
                projections: month.charges, reportingCurrencyCode: reportingCurrencyCode,
                snapshot: snapshot, range: month.range
            ))
        }
        let projections = buildProjections(forecastMonths)
        let unusedItems = items.filter { $0.usageStatus == .unused }
        do {
            normalizedProjections = try items.map(monthlyProjection(for:))
            let monthlyAggregation = try aggregateMonthly(items, snapshot: snapshot)
            let annualAggregation = aggregateRecurringSpend.execute(
                projections: try items.map { item in
                    RecurringSpendProjection(date: Self.normalizedProjectionDate,
                        amount: try item.annualEquivalent, currencyCode: item.currencyCode)
                }, reportingCurrencyCode: reportingCurrencyCode, snapshot: snapshot,
                range: Self.normalizedProjectionRange)
            let monthlyTotal = monthlyAggregation.total?.amount
            let summary = DashboardSummary(
                monthlyTotal: monthlyTotal,
                yearlyProjection: annualAggregation.total?.amount,
                activeItemCount: items.count,
                activeTrialCount: items.filter { $0.status == .trial }.count,
                containsMixedCurrencies: Set(items.map(\.currencyCode)).count > 1,
                ratesAvailable: monthlyAggregation.rateMetadata != nil
            )

            guard monthlyAggregation.isComplete else {
                screenState = AnalyticsScreenState(
                    summary: summary,
                    monthlyAggregation: monthlyAggregation,
                    categoryBreakdown: [],
                    providerBreakdown: [],
                    monthlyProjections: projections,
                    forecastMonths: forecastMonths,
                    trendComparison: buildTrendComparison(projections),
                    topItems: [],
                    annualItems: annualItems,
                    unusedItems: unusedItems,
                    defaultCurrency: reportingCurrencyCode,
                    unusedMonthlyCost: nil,
                    annualAggregation: annualAggregation
                )
                return
            }

            let unused = try aggregateMonthly(unusedItems, snapshot: snapshot)
            let rows = try buildMonthlyRows(items, snapshot: snapshot)
            let categoryBreakdown = try buildCategoryBreakdown(
                rows, grandTotal: monthlyTotal ?? .zero, snapshot: snapshot
            )
            let ranked = rows.sorted { $0.monthlyAmount > $1.monthlyAmount }
            let providerBreakdown = try buildProviderBreakdown(items, snapshot: snapshot)

            screenState = AnalyticsScreenState(
                summary: summary,
                monthlyAggregation: monthlyAggregation,
                categoryBreakdown: categoryBreakdown,
                providerBreakdown: providerBreakdown,
                monthlyProjections: projections,
                forecastMonths: forecastMonths,
                trendComparison: buildTrendComparison(projections),
                topItems: Array(ranked.prefix(5)),
                annualItems: annualItems,
                unusedItems: unusedItems,
                defaultCurrency: reportingCurrencyCode,
                unusedMonthlyCost: unused.total?.amount,
                annualAggregation: annualAggregation,
                unusedAggregation: unused,
                categoryRate: categoryBreakdown.compactMap(\.conversionRate).first
            )
            screenState.topRate = screenState.topItems.compactMap(\.conversionRate).first
        } catch {
            normalizedProjections = []
            screenState = AnalyticsScreenState(
                summary: DashboardSummary(monthlyTotal: nil, yearlyProjection: nil,
                    activeItemCount: items.count, activeTrialCount: items.filter { $0.status == .trial }.count,
                    containsMixedCurrencies: Set(items.map(\.currencyCode)).count > 1, ratesAvailable: false),
                monthlyAggregation: nil, categoryBreakdown: [], providerBreakdown: [],
                monthlyProjections: projections, forecastMonths: forecastMonths,
                trendComparison: buildTrendComparison(projections), topItems: [], annualItems: annualItems,
                unusedItems: unusedItems, defaultCurrency: reportingCurrencyCode, unusedMonthlyCost: nil,
                normalizationError: error)
        }
    }

    private func buildAnnualItems(today: CivilDate) -> [AnalyticsAnnualRow] {
        let projector = RecurringScheduleProjector()
        return items.filter { $0.billingCycle == .annual }.map { item in
            do {
                guard let date = try projector.nextScheduledCharge(for: item, onOrAfter: today) else {
                    return AnalyticsAnnualRow(item: item, chargeState: .absent,
                        subtitle: String(localized: "analytics.annual.notScheduled"), projectionError: nil)
                }
                let days = try BillingCivilDay.days(from: today, to: date)
                let dateText = Self.annualDateFormatter.string(from: try BillingCivilDay.canonicalDate(for: date))
                let subtitle: String
                if days == 0 {
                    subtitle = String(localized: "Сегодня")
                } else if days <= 30 {
                    subtitle = String(localized: "Через \(days) дн. — \(dateText)")
                } else {
                    subtitle = dateText
                }
                return AnalyticsAnnualRow(item: item, chargeState: .found(date),
                    subtitle: subtitle, projectionError: nil)
            } catch {
                return AnalyticsAnnualRow(item: item, chargeState: .unavailable,
                    subtitle: String(localized: "analytics.annual.unavailable"), projectionError: error)
            }
        }.sorted { lhs, rhs in
            switch (lhs.chargeState, rhs.chargeState) {
            case let (.found(left), .found(right)) where left != right: return left < right
            case (.found, .unavailable), (.found, .absent), (.unavailable, .absent): return true
            case (.unavailable, .found), (.absent, .found), (.absent, .unavailable): return false
            default: return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }

    private static let annualDateFormatter: DateFormatter = {
        let formatter = PresentationLocale.dateFormatter(template: "d MMMM", calendar: BillingCivilDay.calendar)
        formatter.timeZone = .gmt
        return formatter
    }()

    private func aggregateMonthly(
        _ items: [RecurringItem],
        snapshot: ExchangeRateSnapshot?
    ) throws -> RecurringSpendAggregationResult {
        aggregateRecurringSpend.execute(
            projections: try items.map(monthlyProjection(for:)),
            reportingCurrencyCode: reportingCurrencyCode,
            snapshot: snapshot,
            range: Self.normalizedProjectionRange
        )
    }

    private func monthlyProjection(for item: RecurringItem) throws -> RecurringSpendProjection {
        RecurringSpendProjection(
            date: Self.normalizedProjectionDate,
            amount: try item.monthlyEquivalent,
            currencyCode: item.currencyCode
        )
    }

    private func currentCalculationRequiresExchangeRates() -> Bool {
        aggregateRecurringSpend.requiresExchangeRates(
            projections: normalizedProjections,
            reportingCurrencyCode: reportingCurrencyCode,
            range: Self.normalizedProjectionRange
        ) || forecast.contains { month in
            aggregateRecurringSpend.requiresExchangeRates(
                projections: month.charges, reportingCurrencyCode: reportingCurrencyCode, range: month.range
            )
        }
    }

    // MARK: - Complete-only Comparisons

    private func buildCategoryBreakdown(
        _ rows: [TopSpendRowModel],
        grandTotal: Decimal,
        snapshot: ExchangeRateSnapshot?
    ) throws -> [CategorySpend] {
        guard grandTotal > .zero, rows.count == items.count else { return [] }
        let grouped = Dictionary(grouping: rows, by: \.category)
        return try grouped.compactMap { category, members in
            // Aggregate original obligations in input order, before either presentation sort.
            let result = try aggregateMonthly(members.map(\.navigationItem), snapshot: snapshot)
            guard result.isComplete, let total = result.total else { return nil }
            return CategorySpend(
                category: category,
                monthlyTotal: total.amount,
                itemCount: members.count,
                proportion: NSDecimalNumber(decimal: total.amount / grandTotal).doubleValue,
                conversionRate: result.rateMetadata,
                members: members.sorted { lhs, rhs in
                    if lhs.monthlyAmount != rhs.monthlyAmount { return lhs.monthlyAmount > rhs.monthlyAmount }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
            )
        }
        .sorted { $0.monthlyTotal > $1.monthlyTotal }
    }

    private struct ProviderGroup {
        let id: String
        let name: String
        var items: [RecurringItem]
    }

    private func buildProviderBreakdown(
        _ items: [RecurringItem],
        snapshot: ExchangeRateSnapshot?
    ) throws -> [ProviderSpend] {
        var groups: [String: ProviderGroup] = [:]
        for item in items {
            let id = item.providerID ?? "manual:\(item.providerName)"
            if var group = groups[id] {
                group.items.append(item)
                groups[id] = group
            } else {
                groups[id] = ProviderGroup(id: id, name: item.providerName, items: [item])
            }
        }

        return try groups.values.compactMap { group in
            let result = try aggregateMonthly(group.items, snapshot: snapshot)
            guard result.isComplete, let total = result.total else { return nil }
            return ProviderSpend(
                id: group.id,
                name: group.name,
                monthlyTotal: total.amount,
                itemCount: group.items.count
            )
        }
        .sorted { $0.monthlyTotal > $1.monthlyTotal }
    }

    private func buildMonthlyRows(
        _ items: [RecurringItem],
        snapshot: ExchangeRateSnapshot?
    ) throws -> [TopSpendRowModel] {
        try items.compactMap { item in
            let result = try aggregateMonthly([item], snapshot: snapshot)
            guard result.isComplete, let total = result.total else { return nil }
            return TopSpendRowModel(
                id: item.id,
                title: item.title,
                subtitle: item.providerName == item.title ? nil : item.providerName,
                monthlyAmount: total.amount,
                currency: total.currencyCode,
                providerTemplate: item.providerTemplate,
                category: item.category,
                navigationItem: item,
                conversionRate: result.rateMetadata
            )
        }
    }

    private func buildTrendComparison(
        _ projections: [MonthlyProjection]
    ) -> AnalyticsTrendComparison? {
        guard projections.count >= 2 else { return nil }
        let earlier = projections[0]
        let later = projections[1]
        return AnalyticsTrendComparison(
            earlierMonth: earlier.month,
            laterMonth: later.month,
            earlierTotal: earlier.total,
            laterTotal: later.total,
            delta: later.total - earlier.total,
            currencyCode: reportingCurrencyCode
        )
    }

    // MARK: - Forecast

    private let now: () -> Date
    private let timeZone: () -> TimeZone

    var today: CivilDate? { try? BillingCivilDay.civilDate(containing: now(), in: timeZone()) }

    private func buildProjections(
        _ months: [AnalyticsForecastMonthResult]
    ) -> [MonthlyProjection] {
        var result: [MonthlyProjection] = []
        for month in months {
            guard let total = month.completeTotal else { return [] }
            result.append(MonthlyProjection(month: month.schedule.range.lowerBound, total: total))
        }
        return result
    }
}
