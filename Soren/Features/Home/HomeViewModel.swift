import Foundation

typealias CurrentMonthSnapshotCalculation = @Sendable (
    _ today: Date,
    _ calendar: Calendar,
    _ reportingCurrencyCode: String,
    _ exchangeRateSnapshot: ExchangeRateSnapshot?
) async throws -> CurrentMonthSubscriptionPlanSnapshot

typealias OverviewInsightCalculation = @Sendable (
    _ today: Date,
    _ calendar: Calendar,
    _ reportingCurrencyCode: String,
    _ exchangeRateSnapshot: ExchangeRateSnapshot?
) async throws -> OverviewInsight?

typealias OverviewInsightResultCalculation = @Sendable (
    _ today: Date,
    _ calendar: Calendar,
    _ reportingCurrencyCode: String,
    _ exchangeRateSnapshot: ExchangeRateSnapshot?
) async throws -> OverviewInsightResult

// MARK: - Home View Model

/// Produces one coherent production Overview snapshot from the current-month
/// plan, selected insight, and nearest canonical scheduled charges.
@MainActor @Observable
final class HomeViewModel: ExchangeRateObserver {
    private(set) var screenState: HomeScreenState
    private(set) var normalizationError: BillingCycle.ValidationError?

    var monthLabel: String { screenState.monthLabel }
    var planStatus: MetricStatus {
        if replacingPlan { return MetricStatus(nil, active: true, preview: true) }
        let aggregation = screenState.monthlyAggregation
        let preview = screenState.isFXPreview && screenState.planQuote == nil
        // Both totals must be complete. Keep the diagnostics of the limiting calculation.
        let result = aggregation.flatMap { plan in
            plan.planned.isComplete && !plan.remaining.isComplete ? plan.remaining : plan.planned
        }
        return MetricStatus(result, active: isRefreshingFX, preview: preview, requiresComplete: true,
                            incomplete: screenState.scheduleIncomplete, snapshot: screenState.planQuote)
    }

    var monthlyPlan: MonthlyPlanHeroPresentation {
        if replacingPlan { return Self.monthlyPlanPresentation(nil) }
        return screenState.monthlyPlan
    }

    private var replacingPlan = false
    var monthSchedule: MonthSchedulePresentation? { screenState.monthSchedule }
    var statusCounts: SubscriptionStatusCounts? { screenState.statusCounts }
    var overviewInsight: OverviewInsightPresentation? { screenState.overviewInsight }
    var upcoming: UpcomingChargesPresentation { screenState.upcoming }
    var isLoaded: Bool { screenState.isLoaded }
    var hasError: Bool { screenState.hasError }

    private let getUpcomingCharges: GetUpcomingCharges
    private let preferences: UserPreferencesRepository
    private let exchangeRateProvider: any ExchangeRateProvider
    private struct FXInput {
        let today: Date
        let currency: String
        let upcoming: [UpcomingScheduledCharge]
        let localPlan: CurrentMonthSubscriptionPlanSnapshot?
    }

    // Only the owner of the last published calculation can consume shared quotations.
    private var committedFXInput: FXInput?
    private var revaluation: Task<Void, Never>?
    private let calculateCurrentMonth: CurrentMonthSnapshotCalculation
    private let calculateOverviewInsight: OverviewInsightResultCalculation
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let timeZone: @Sendable () -> TimeZone

    private var loadRevision = 0
    private var isLoading = false
    private var revaluingRevision: UInt64?
    var isRecalculating: Bool { isLoading || revaluingRevision != nil }
    var isRefreshingFX: Bool { isRecalculating && (screenState.fxResult != nil || pendingFX) }
    private var pendingFX = false

    init<Provider: ExchangeRateProvider>(
        getUpcomingCharges: GetUpcomingCharges,
        preferences: UserPreferencesRepository,
        exchangeRateProvider: Provider,
        calculateCurrentMonth: @escaping CurrentMonthSnapshotCalculation,
        calculateOverviewInsight: @escaping OverviewInsightCalculation = { _, _, _, _ in nil },
        calculateInsightResult: OverviewInsightResultCalculation? = nil,
        now: @escaping @Sendable () -> Date = { .now },
        calendar: Calendar,
        timeZone: (@Sendable () -> TimeZone)? = nil
    ) {
        self.getUpcomingCharges = getUpcomingCharges
        self.preferences = preferences
        self.exchangeRateProvider = exchangeRateProvider
        self.calculateCurrentMonth = calculateCurrentMonth
        if let calculateInsightResult {
            self.calculateOverviewInsight = calculateInsightResult
        } else {
            self.calculateOverviewInsight = { date, calendar, code, snapshot in
                let value = try await calculateOverviewInsight(date, calendar, code, snapshot)
                return OverviewInsightResult(insight: value, aggregation: nil)
            }
        }
        self.now = now
        self.calendar = BillingCivilDay.calendar
        self.timeZone = timeZone ?? { calendar.timeZone }

        let initialDay = try? BillingCivilDay.civilDate(containing: now(), in: self.timeZone())
        let initialDate = initialDay.flatMap { try? BillingCivilDay.canonicalDate(for: $0) } ?? now()
        self.screenState = Self.loadingState(today: initialDate, calendar: self.calendar)
        exchangeRateProvider.revisions?.observe(self)
    }

    // MARK: - Load

    func load(forceReload: Bool = false) async {
        guard forceReload || ((!screenState.isLoaded || screenState.isFXPreview) && !isLoading) else { return }

        loadRevision += 1
        let revision = loadRevision
        isLoading = true
        pendingFX = false
        replacingPlan = false
        revaluingRevision = nil
        revaluation?.cancel()
        defer {
            if revision == loadRevision {
                isLoading = false
                pendingFX = false
                replacingPlan = false
                // A cancelled load can only catch up the previously published input.
                if let latest = exchangeRateProvider.revisions?.current {
                    exchangeRatesChanged(latest)
                }
            }
        }

        let reportingCurrencyCode = preferences.load().defaultCurrencyCode

        do {
            let day = try BillingCivilDay.civilDate(containing: now(), in: timeZone())
            let today = try BillingCivilDay.canonicalDate(for: day)
            let startOfToday = today
            let visibleUpcoming = try getUpcomingCharges.execute(
                from: startOfToday,
                calendar: calendar
            )

            // Only the shared provider can determine whether a previous quotation is still valid.
            let localResult = await calculateDomainState(
                today: today,
                reportingCurrencyCode: reportingCurrencyCode,
                snapshot: nil
            )

            guard !Task.isCancelled, revision == loadRevision else { return }
            let insightNeedsRates = localResult.insightRequiresExchangeRates
            guard localResult.monthRequiresExchangeRates || insightNeedsRates else {
                publish(result: localResult, upcomingOccurrences: visibleUpcoming, today: today)
                return
            }

            pendingFX = true
            let input = FXInput(today: today, currency: reportingCurrencyCode,
                                upcoming: visibleUpcoming, localPlan: localResult.currentMonth)
            let accepted = exchangeRateProvider.revisions?.current
            let sameInput = committedFXInput?.today == today
                && committedFXInput?.currency == reportingCurrencyCode
                && committedFXInput?.localPlan == localResult.currentMonth
            // Keep the committed input intact until replacement succeeds. A cancelled
            // reload can then catch up on shared revisions using the original input.
            replacingPlan = screenState.isLoaded && !sameInput && localResult.monthRequiresExchangeRates
            if let accepted, !screenState.isLoaded {
                // A late tab can render the accepted quote while TTL revalidation is pending.
                await revalue(input, revision: revision, snapshot: accepted.snapshot, fxID: accepted.id, preview: true)
                guard !Task.isCancelled, revision == loadRevision else { return }
            } else if !screenState.isLoaded {
                publish(result: localResult, upcomingOccurrences: visibleUpcoming, today: today, preview: true)
            }
            guard !Task.isCancelled, revision == loadRevision else { return }
            do {
                let snapshot = try await exchangeRateProvider.latestSnapshot()
                guard !Task.isCancelled, revision == loadRevision else { return }
                let latest = exchangeRateProvider.revisions?.current
                await revalue(input, revision: revision, snapshot: latest?.snapshot ?? snapshot, fxID: latest?.id)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, revision == loadRevision else { return }
                if let latest = exchangeRateProvider.revisions?.current {
                    await revalue(input, revision: revision, snapshot: latest.snapshot, fxID: latest.id)
                } else {
                    publish(result: localResult, upcomingOccurrences: visibleUpcoming, today: today, input: input)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, revision == loadRevision else { return }
            screenState = HomeScreenState(
                monthLabel: screenState.monthLabel,
                monthlyPlan: screenState.monthlyPlan,
                monthSchedule: screenState.monthSchedule,
                statusCounts: screenState.statusCounts,
                overviewInsight: screenState.overviewInsight,
                upcoming: screenState.upcoming,
                isLoaded: screenState.isLoaded,
                hasError: true,
                scheduleIncomplete: screenState.scheduleIncomplete,
                planQuote: screenState.planQuote,
                monthlyAggregation: screenState.monthlyAggregation,
                appliedFXRevision: screenState.appliedFXRevision,
                insightAggregation: screenState.insightAggregation,
                isFXPreview: screenState.isFXPreview
            )
        }
    }

    func exchangeRatesChanged(_ revision: ExchangeRateRevision) {
        guard !isLoading, let input = committedFXInput, screenState.appliedFXRevision != revision.id else { return }
        revaluation?.cancel()
        let source = loadRevision
        revaluingRevision = revision.id
        revaluation = Task { [weak self] in
            await self?.revalue(input, revision: source, snapshot: revision.snapshot, fxID: revision.id)
            if let self, source == self.loadRevision, self.revaluingRevision == revision.id {
                self.revaluingRevision = nil
            }
        }
    }

    /// Reuse the accepted quotation without re-entering the provider.
    private func revalue(
        _ input: FXInput, revision: Int, snapshot: ExchangeRateSnapshot, fxID: UInt64?,
        preview: Bool = false
    ) async {
        var quote = snapshot
        var id = fxID
        while !Task.isCancelled, revision == loadRevision {
            guard id == exchangeRateProvider.revisions?.current?.id else { return }
            let result = await calculateDomainState(
                today: input.today, reportingCurrencyCode: input.currency, snapshot: quote
            )
            guard !Task.isCancelled, revision == loadRevision else { return }
            // Only a newer publication can require another projection. Never publish
            // an obsolete quote or hand an unfinished load's input to the observer.
            if let latest = exchangeRateProvider.revisions?.current, latest.id != id {
                quote = latest.snapshot
                id = latest.id
                continue
            }
            publish(result: result, upcomingOccurrences: input.upcoming, today: input.today,
                    fxID: id, input: preview ? nil : input, preview: preview)
            return
        }
    }

    private func calculateDomainState(
        today: Date,
        reportingCurrencyCode: String,
        snapshot: ExchangeRateSnapshot?
    ) async -> DomainState {
        async let currentMonthResult = optionalResult {
            try await self.calculateCurrentMonth(
                today,
                self.calendar,
                reportingCurrencyCode,
                snapshot
            )
        }
        async let insightResult = insightCalculationResult {
            try await self.calculateOverviewInsight(
                today,
                self.calendar,
                reportingCurrencyCode,
                snapshot
            )
        }

        let insight = await insightResult
        return await DomainState(
            quote: snapshot,
            currentMonth: currentMonthResult,
            insight: insight.value?.insight,
            normalizationError: insight.error,
            insightAggregation: insight.value?.aggregation
        )
    }

    private func insightCalculationResult(
        _ operation: @escaping @Sendable () async throws -> OverviewInsightResult
    ) async -> (value: OverviewInsightResult?, error: BillingCycle.ValidationError?) {
        do { return (try await operation(), nil) }
        catch let error as BillingCycle.ValidationError { return (nil, error) }
        catch { return (nil, nil) }
    }

    private func optionalResult<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value?
    ) async -> Value? {
        do {
            return try await operation()
        } catch {
            return nil
        }
    }

    private func publish(
        result: DomainState,
        upcomingOccurrences: [UpcomingScheduledCharge],
        today: Date,
        fxID: UInt64? = nil,
        input: FXInput? = nil,
        preview: Bool = false
    ) {
        committedFXInput = input
        normalizationError = result.normalizationError
        screenState = HomeScreenState(
            monthLabel: Self.monthLabel(for: today, calendar: calendar),
            monthlyPlan: Self.monthlyPlanPresentation(
                result.currentMonth?.plan
            ),
            monthSchedule: result.currentMonth.flatMap {
                Self.monthSchedulePresentation($0, today: today, calendar: calendar)
            },
            statusCounts: result.currentMonth?.statusCounts,
            overviewInsight: result.normalizationError != nil
                ? OverviewInsightPresentation(kind: .annualScale,
                    primary: String(localized: "normalization.unavailable"),
                    supporting: String(localized: "при текущем наборе подписок"))
                : result.insight.map {
                OverviewInsightPresentation.make(from: $0, today: today, calendar: calendar)
            },
            upcoming: upcomingPresentation(
                occurrences: upcomingOccurrences
            ),
            isLoaded: true,
            hasError: false,
            scheduleIncomplete: result.currentMonth?.isScheduleMonetarilyComplete == false,
            planQuote: result.quote,
            monthlyAggregation: result.currentMonth?.aggregation,
            appliedFXRevision: fxID,
            insightAggregation: result.insightAggregation,
            isFXPreview: preview
        )
    }

    // MARK: - Monthly Plan Presentation

    private static func loadingState(today: Date, calendar: Calendar) -> HomeScreenState {
        HomeScreenState(
            monthLabel: monthLabel(for: today, calendar: calendar),
            monthlyPlan: monthlyPlanPresentation(nil),
            monthSchedule: nil,
            statusCounts: nil,
            overviewInsight: nil,
            upcoming: UpcomingChargesPresentation(rows: []),
            isLoaded: false,
            hasError: false
        )
    }

    private static func monthlyPlanPresentation(
        _ plan: MonthlySubscriptionPlan?
    ) -> MonthlyPlanHeroPresentation {
        let title = String(localized: "overview.monthlyPlan.scheduled")

        guard let plan else {
            let unavailable = String(localized: "План недоступен")
            let support = String(localized: "Полная сумма не рассчитана")
            return MonthlyPlanHeroPresentation(
                title: title,
                primary: unavailable,
                primaryStyle: .statement,
                leadingSupport: support,
                trailingSupportLabel: nil,
                trailingSupportValue: nil,
                accessibilityLabel: [title, unavailable, support].joined(separator: ". ")
            )
        }

        if plan.chargeCount == 0 {
            let empty = String(localized: "overview.monthlyPlan.empty")
            return MonthlyPlanHeroPresentation(
                title: title,
                primary: empty,
                primaryStyle: .statement,
                leadingSupport: "",
                trailingSupportLabel: nil,
                trailingSupportValue: nil,
                accessibilityLabel: [title, empty].joined(separator: ". ")
            )
        }

        let amount = OverviewMoneyFormatter.string(plan.plannedTotal)
        let count = String(localized: "\(plan.chargeCount) списаний")
        let isEntirePlanRemaining = plan.remainingTotal == plan.plannedTotal
            && plan.remainingChargeCount == plan.chargeCount

        guard !isEntirePlanRemaining else {
            return MonthlyPlanHeroPresentation(
                title: title,
                primary: amount,
                primaryStyle: .financialValue,
                leadingSupport: count,
                trailingSupportLabel: nil,
                trailingSupportValue: nil,
                accessibilityLabel: [title, amount, count].joined(separator: ". ")
            )
        }

        let remainingAmount = OverviewMoneyFormatter.string(plan.remainingTotal)
        let remainingCount = String(localized: "\(plan.remainingChargeCount) списаний")
        let remainingLabel = String(localized: "Осталось")

        return MonthlyPlanHeroPresentation(
            title: title,
            primary: amount,
            primaryStyle: .financialValue,
            leadingSupport: count,
            trailingSupportLabel: remainingLabel,
            trailingSupportValue: remainingAmount,
            accessibilityLabel: [
                title,
                amount,
                count,
                "\(remainingLabel): \(remainingAmount), \(remainingCount)",
            ].joined(separator: ". ")
        )
    }

    // MARK: - Upcoming Presentation

    private func upcomingPresentation(
        occurrences: [UpcomingScheduledCharge]
    ) -> UpcomingChargesPresentation {
        let rows = occurrences.map { occurrence in
            let item = occurrence.item
            let providerName = item.providerName.isEmpty ? item.title : item.providerName
            let amount = OverviewMoneyFormatter.string(occurrence.money)
            let date = Self.formattedDate(occurrence.date, calendar: calendar)

            return UpcomingChargePresentation(
                item: item,
                scheduledDate: occurrence.date,
                providerName: providerName,
                amount: amount,
                chargeDate: date,
                accessibilityLabel: [providerName, date, amount].joined(separator: ", ")
            )
        }

        return UpcomingChargesPresentation(rows: rows)
    }

    // MARK: - Formatting

    private static func monthLabel(for date: Date, calendar: Calendar) -> String {
        let month = monthName(for: date, calendar: calendar)
            .capitalized(with: PresentationLocale.current)
        let year = calendar.component(.year, from: date)
        return "\(month) \(year)"
    }

    private static func monthName(for date: Date, calendar: Calendar) -> String {
        let formatter = PresentationLocale.dateFormatter(
            template: "LLLL",
            calendar: calendar
        )
        formatter.timeZone = calendar.timeZone
        return formatter.string(from: date).lowercased(with: PresentationLocale.current)
    }

    private static func formattedDate(_ date: Date, calendar: Calendar) -> String {
        let formatter = PresentationLocale.dateFormatter(
            template: "dMMMM",
            calendar: calendar
        )
        formatter.timeZone = calendar.timeZone
        return formatter.string(from: date)
    }

    private static func monthSchedulePresentation(
        _ snapshot: CurrentMonthSubscriptionPlanSnapshot,
        today: Date,
        calendar: Calendar
    ) -> MonthSchedulePresentation? {
        guard let days = calendar.range(of: .day, in: .month, for: today) else { return nil }
        return MonthSchedulePresentation(
            year: calendar.component(.year, from: today),
            month: calendar.component(.month, from: today),
            daysInMonth: days.count,
            todayDay: calendar.component(.day, from: today),
            occurrences: snapshot.scheduledCharges.map {
                MonthSchedulePresentation.Occurrence(
                    itemID: $0.itemID,
                    day: calendar.component(.day, from: $0.date)
                )
            }
        )
    }
}

private extension HomeViewModel {
    struct DomainState: Sendable {
        let quote: ExchangeRateSnapshot?
        let currentMonth: CurrentMonthSubscriptionPlanSnapshot?
        let insight: OverviewInsight?
        let normalizationError: BillingCycle.ValidationError?
        let insightAggregation: RecurringSpendAggregationResult?

        var monthRequiresExchangeRates: Bool {
            guard let currentMonth, currentMonth.isScheduleMonetarilyComplete else { return false }
            guard let aggregation = currentMonth.aggregation else { return currentMonth.plan == nil }
            return !aggregation.planned.missingCurrencyCodes.isEmpty || !aggregation.remaining.missingCurrencyCodes.isEmpty
        }

        var insightRequiresExchangeRates: Bool {
            guard normalizationError == nil else { return false }
            if let insightAggregation { return !insightAggregation.missingCurrencyCodes.isEmpty }
            switch insight {
            case let .denseWeek(week): return week.total == nil
            case let .attention(.sameDayRenewals(day)): return day.total == nil
            case nil: return currentMonth?.annualScaleRequiresExchangeRates == true
            default: return false
            }
        }
    }
}
