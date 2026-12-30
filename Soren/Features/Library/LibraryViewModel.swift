import Foundation
import os

// MARK: - Library View Model

/// Drives the Library screen with search, filtering, and sorting.
/// All filtering and sorting happens in-memory on the fetched dataset
/// via computed properties — @Observable triggers re-render automatically.
@MainActor @Observable
final class LibraryViewModel: ExchangeRateObserver {

    // MARK: - User Input State (trigger recompute on change)

    var searchText: String = "" {
        didSet { if oldValue != searchText { scheduleSearch() } }
    }
    var activeFilter: StatusFilter = .all {
        didSet { if oldValue != activeFilter { cancelPendingSearch(); recompute() } }
    }
    var sortOrder: SortOrder = .nextCharge {
        didSet { if oldValue != sortOrder { cancelPendingSearch(); recompute() } }
    }

    // MARK: - Data State

    private(set) var allItems: [RecurringItem] = []
    private(set) var defaultCurrency: String = UserPreferences.default.defaultCurrencyCode
    private(set) var error: Error?
    private(set) var failedAction: FailedAction?
    private(set) var isLoaded = false
    private(set) var appliedFXRevision: UInt64?
    private var resolvedFXInput: Int?

    private(set) var isRecalculating = false
    var isRefreshingFX: Bool { isRecalculating }
    var fxResult: FXResultState? {
        FXResultState([filteredMonthlyAggregation].compactMap { $0 }, revision: appliedFXRevision,
                      preview: resolvedFXInput != aggregationRevision)
    }
    /// Source changes drive requests. Shared FX publications never increment this counter.
    private(set) var aggregationRevision = 0

    // MARK: - Filtered Output (stored — computed once per state change, not per render)

    private(set) var filteredItems: [RecurringItem] = []
    private var calculatedSearch = ""
    var subtotalStatus: MetricStatus {
        guard searchText == calculatedSearch else { return MetricStatus(nil) }
        return MetricStatus(filteredMonthlyAggregation, active: isRecalculating,
                            preview: resolvedFXInput != aggregationRevision,
                            failed: normalizationError != nil, snapshot: exchangeRateSnapshot)
    }

    var summaryCount: Int { activeFilter == .archived ? 0 : filteredItems.count }
    private(set) var filterCounts: [StatusFilter: Int] = [:]
    private(set) var filteredMonthlyAggregation: RecurringSpendAggregationResult?
    private(set) var normalizationError: Error?
    private(set) var normalizationErrors: [UUID: Error] = [:]
    private(set) var activeCategories: [ItemCategory] = []
    private(set) var sections: [LibrarySection] = []
    /// One canonical snapshot drives both date ordering and the visible row label.
    private(set) var nextCharges: [UUID: NextCharge] = [:]
    private(set) var nextChargeErrors: [UUID: Error] = [:]
    private(set) var nextChargeLabels: [UUID: String] = [:]

    var hasError: Bool { error != nil }

    // MARK: - Dependencies

    private let getLibraryItems: GetLibraryItems
    private let deleteRecurringItem: DeleteRecurringItem
    private let preferences: UserPreferencesRepository
    private let exchangeRateProvider: any ExchangeRateProvider
    private let aggregateRecurringSpend: AggregateRecurringSpendUseCase
    private let convertMoney: ConvertMoneyUseCase
    private let searchDebounceDelay: Duration
    private let now: () -> Date
    private let timeZone: () -> TimeZone
    private(set) var today: CivilDate?

    /// One snapshot is shared by every total in the current Library calculation.
    /// A failed fetch deliberately leaves this nil: the Domain use case then emits
    /// partial/unavailable instead of constructing a mixed-currency number.
    private var exchangeRateSnapshot: ExchangeRateSnapshot?
    private var lastRefreshRevision: Int?
    @ObservationIgnored private var aggregationTask: Task<Void, Never>?
    @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    // Cancellation can arrive off MainActor before the provider returns.
    @ObservationIgnored private var activeWaiters = OSAllocatedUnfairLock(initialState: Set<UUID>())
    private var filteredMonthlyProjections: [RecurringSpendProjection] = []
    private var amountSortNeedsRates = false

    private static let aggregationRange = Date.distantPast..<Date.distantFuture

    // MARK: - Search Debounce

    private var searchTask: Task<Void, Never>?

    /// Cancels the previous pending search task and schedules a fresh recompute
    /// after `searchDebounceDelay`. Rapid keystrokes collapse into a single pass.
    private func scheduleSearch() {
        searchTask?.cancel()
        let delay = searchDebounceDelay
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.recompute()
        }
    }

    /// Cancels any pending debounced search task. Called when filter or sort
    /// changes so those immediate recomputes include the current searchText.
    private func cancelPendingSearch() {
        searchTask?.cancel()
        searchTask = nil
    }

    // MARK: - Init

    init(
        getLibraryItems: GetLibraryItems,
        deleteRecurringItem: DeleteRecurringItem,
        preferences: UserPreferencesRepository = UserPreferencesRepository(),
        exchangeRateProvider: any ExchangeRateProvider = StaticExchangeRateProvider(),
        aggregateRecurringSpend: AggregateRecurringSpendUseCase = AggregateRecurringSpendUseCase(),
        convertMoney: ConvertMoneyUseCase = ConvertMoneyUseCase(),
        searchDebounceDelay: Duration = .milliseconds(150),
        now: @escaping () -> Date = { .now },
        timeZone: @escaping () -> TimeZone = { .current }
    ) {
        self.getLibraryItems = getLibraryItems
        self.deleteRecurringItem = deleteRecurringItem
        self.preferences = preferences
        self.exchangeRateProvider = exchangeRateProvider
        self.aggregateRecurringSpend = aggregateRecurringSpend
        self.convertMoney = convertMoney
        self.searchDebounceDelay = searchDebounceDelay
        self.now = now
        self.timeZone = timeZone
        exchangeRateProvider.revisions?.observe(self)
    }

    init(
        repositories: RepositoryContainer,
        preferences: UserPreferencesRepository = UserPreferencesRepository(),
        notificationCoordinator: (any NotificationStateReconciling)? = nil,
        exchangeRateProvider: any ExchangeRateProvider = StaticExchangeRateProvider(),
        aggregateRecurringSpend: AggregateRecurringSpendUseCase = AggregateRecurringSpendUseCase(),
        convertMoney: ConvertMoneyUseCase = ConvertMoneyUseCase(),
        searchDebounceDelay: Duration = .milliseconds(150),
        now: @escaping () -> Date = { .now },
        timeZone: @escaping () -> TimeZone = { .current }
    ) {
        self.getLibraryItems = GetLibraryItems(repository: repositories.recurringItems)
        self.deleteRecurringItem = DeleteRecurringItem(
            repository: repositories.recurringItems,
            notificationCoordinator: notificationCoordinator
        )
        self.preferences = preferences
        self.exchangeRateProvider = exchangeRateProvider
        self.aggregateRecurringSpend = aggregateRecurringSpend
        self.convertMoney = convertMoney
        self.searchDebounceDelay = searchDebounceDelay
        self.now = now
        self.timeZone = timeZone
        exchangeRateProvider.revisions?.observe(self)
    }

    // MARK: - Actions

    func refresh() async {
        guard !Task.isCancelled else { return }
        reload(joinCurrent: true)
        await refreshCurrencyAggregation(revision: aggregationRevision)
    }

    func load() {
        reload(joinCurrent: false)
    }

    private func reload(joinCurrent: Bool) {
        error = nil
        failedAction = nil
        do {
            let currency = preferences.load().defaultCurrencyCode
            let items = try getLibraryItems.execute()
            if joinCurrent, isRecalculating, currency == defaultCurrency, items == allItems,
               searchText == calculatedSearch,
               try BillingCivilDay.civilDate(containing: now(), in: timeZone()) == today {
                return
            }
            cancelPendingSearch()
            beginRevision()
            defaultCurrency = currency
            allItems = items
            let accepted = exchangeRateProvider.revisions?.current
            if let accepted {
                exchangeRateSnapshot = accepted.snapshot
                appliedFXRevision = accepted.id
            } else if exchangeRateProvider.revisions != nil {
                exchangeRateSnapshot = nil
                appliedFXRevision = nil
            }
            resolvedFXInput = exchangeRateSnapshot == nil ? nil : aggregationRevision
            isLoaded = true
            filteredMonthlyProjections = []
            recompute(scheduleSnapshotIfNeeded: false)
        } catch {
            beginRevision()
            self.error = error
            failedAction = .load
        }
    }

    func exchangeRatesChanged(_ revision: ExchangeRateRevision) {
        guard isLoaded, failedAction != .load, appliedFXRevision != revision.id else { return }
        exchangeRateSnapshot = revision.snapshot
        appliedFXRevision = revision.id
        resolvedFXInput = aggregationRevision
        recompute(scheduleSnapshotIfNeeded: false)
    }

    private func beginRevision() {
        if let task = aggregationTask {
            task.cancel()
            finishAggregation(revision: aggregationRevision)
        }
        aggregationRevision += 1
        activeWaiters = OSAllocatedUnfairLock(initialState: Set<UUID>())
        resolvedFXInput = exchangeRateSnapshot == nil ? nil : aggregationRevision
    }

    /// The gesture and the view task own independent waits on one calculation.
    func refreshCurrencyAggregation(revision: Int) async {
        guard revision == aggregationRevision, !Task.isCancelled, failedAction != .load,
              lastRefreshRevision != revision, currentCalculationRequiresExchangeRates() else { return }

        let active = activeWaiters
        let id = UUID()
        let joining = aggregationTask != nil
        let registered = active.withLock { ids in
            // Last cancellation can precede its MainActor cleanup.
            guard !joining || !ids.isEmpty else { return false }
            return ids.insert(id).inserted
        }
        guard registered else {
            aggregationTask?.cancel()
            finishAggregation(revision: revision)
            return
        }
        if aggregationTask == nil {
            isRecalculating = true
            aggregationTask = Task { [weak self, exchangeRateProvider] in
                defer { self?.finishAggregation(revision: revision) }
                guard !Task.isCancelled, active.withLock({ !$0.isEmpty }) else { return }
                do {
                    let snapshot = try await exchangeRateProvider.latestSnapshot()
                    guard let self, !Task.isCancelled, self.aggregationRevision == revision,
                          active.withLock({ !$0.isEmpty }) else { return }
                    self.resolvedFXInput = revision
                    if let current = exchangeRateProvider.revisions?.current {
                        self.exchangeRatesChanged(current)
                    } else {
                        self.exchangeRateSnapshot = snapshot
                        self.recompute(scheduleSnapshotIfNeeded: false)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, !Task.isCancelled, self.aggregationRevision == revision,
                          active.withLock({ !$0.isEmpty }) else { return }
                    self.resolvedFXInput = revision
                }
            }
        }

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters[id] = continuation
            }
        } onCancel: {
            active.withLock { _ = $0.remove(id) }
            Task { @MainActor [weak self] in
                guard let self, self.aggregationRevision == revision else { return }
                if active.withLock({ $0.isEmpty }) {
                    self.aggregationTask?.cancel()
                    self.finishAggregation(revision: revision)
                } else {
                    self.waiters.removeValue(forKey: id)?.resume()
                }
            }
        }
    }

    private func finishAggregation(revision: Int) {
        guard revision == aggregationRevision, aggregationTask != nil else { return }
        lastRefreshRevision = revision
        isRecalculating = false
        aggregationTask = nil
        activeWaiters.withLock { $0.removeAll() }
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    /// Deletes `item`, then updates the in-memory collection after persistence succeeds.
    /// A failed delete leaves the unchanged collection visible and records the failed action
    /// so Presentation can distinguish it from a load failure.
    @discardableResult
    func deleteItem(_ item: RecurringItem) async -> Bool {
        error = nil
        failedAction = nil
        do {
            try await deleteRecurringItem.execute(id: item.id)
            allItems.removeAll { $0.id == item.id }
            recompute()
            return true
        } catch {
            self.error = error
            failedAction = .delete(itemID: item.id)
            return false
        }
    }

    func dismissError() {
        error = nil
        failedAction = nil
    }

    // MARK: - Recompute (single pass — O(n log n) once per state change, not per render)

    private func recompute(scheduleSnapshotIfNeeded: Bool = true) {
        do {
            let today = try BillingCivilDay.civilDate(containing: now(), in: timeZone())
            self.today = today
            try recompute(on: today, scheduleSnapshotIfNeeded: scheduleSnapshotIfNeeded)
        } catch {
            self.error = error
            failedAction = .load
        }
    }

    private func recompute(on today: CivilDate, scheduleSnapshotIfNeeded: Bool) throws {
        let previouslyRequiredRates = currentCalculationRequiresExchangeRates()
        let previousProjections = filteredMonthlyProjections
        let previousSortNeedsRates = amountSortNeedsRates
        normalizationErrors = [:]
        normalizationError = nil

        rebuildNextCharges(on: today)

        // 1. Filter counts: one pass per status filter over allItems.
        var counts: [StatusFilter: Int] = [:]
        for filter in StatusFilter.allCases {
            counts[filter] = filter.apply(to: allItems).count
        }
        filterCounts = counts

        // 2. Filtered + searched + sorted items.
        var result = activeFilter.apply(to: allItems)
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            result = result.filter { item in
                item.title.lowercased().contains(query)
                || item.providerName.lowercased().contains(query)
                || item.category.displayName.lowercased().contains(query)
                || item.note.lowercased().contains(query)
            }
        }
        amountSortNeedsRates = false
        result = try sortItems(result, today: today)
        filteredItems = result
        calculatedSearch = searchText

        // 3. Only current obligations in the visible population contribute to cost.
        do {
            filteredMonthlyProjections = try result
                .filter { try $0.isCurrentObligation(on: today) }
                .map { item in
                    RecurringSpendProjection(
                        date: item.nextChargeDate,
                        amount: try item.monthlyEquivalent,
                        currencyCode: item.currencyCode
                    )
                }
            rebuildMonthlyAggregation(snapshot: exchangeRateSnapshot)
        } catch {
            normalizationError = error
            filteredMonthlyProjections = []
            filteredMonthlyAggregation = nil
        }

        let cats = Set(result.map(\.category))
        activeCategories = ItemCategory.allCases.filter { cats.contains($0) }

        // 4. Sections — computed once per state change, not per render.
        //
        // The default list groups current items by lifecycle, followed by completed
        // finite subscriptions and archived items.
        // All other filter/search combinations produce a single unnamed section so the
        // flat-list layout is preserved.
        if activeFilter == .all, searchText.isEmpty {
            let current  = try result.filter { try !$0.isExpired(on: today) }
            let past     = try result.filter { try $0.isExpired(on: today) }
            let archived = try sortItems(StatusFilter.archived.apply(to: allItems), today: today)

            var built: [LibrarySection] = []
            let currentFilters: [StatusFilter] = [.active, .trial, .paused, .cancelled]
            for filter in currentFilters {
                let items = filter.apply(to: current)
                if !items.isEmpty {
                    built.append(LibrarySection(id: filter.rawValue, title: filter.title, items: items))
                }
            }
            if !past.isEmpty {
                built.append(LibrarySection(id: "past", title: String(localized: "Завершённые"), items: past))
            }
            if !archived.isEmpty {
                built.append(LibrarySection(id: "archived", title: String(localized: "Архив"), items: archived))
            }
            sections = built
        } else {
            sections = [LibrarySection(id: "main", title: nil, items: result)]
        }

        // The separate archive can be the only section that needs FX for amount sorting.
        guard scheduleSnapshotIfNeeded else { return }
        let needsRates = currentCalculationRequiresExchangeRates()
        let inputChanged = previousProjections != filteredMonthlyProjections
            || previousSortNeedsRates != amountSortNeedsRates
        let startsConversion = !previouslyRequiredRates && needsRates
            && (exchangeRateSnapshot == nil || exchangeRateProvider.revisions != nil)
        if startsConversion || (isRecalculating && (!needsRates || inputChanged)) {
            beginRevision()
        }
    }

    private func rebuildNextCharges(on today: CivilDate) {
        var charges: [UUID: NextCharge] = [:]
        var labels: [UUID: String] = [:]
        var errors: [UUID: Error] = [:]
        let projector = RecurringScheduleProjector()
        for item in allItems {
            do {
                if let day = try projector.nextScheduledCharge(for: item, onOrAfter: today) {
                    labels[item.id] = try BillingDatePresentation.string(
                        from: BillingCivilDay.canonicalDate(for: day)
                    )
                    charges[item.id] = .found(day)
                } else {
                    charges[item.id] = .absent
                    labels[item.id] = String(localized: "library.nextCharge.notScheduled")
                }
            } catch {
                charges[item.id] = .unavailable
                labels[item.id] = String(localized: "library.nextCharge.unavailable")
                errors[item.id] = error
            }
        }
        nextCharges = charges
        nextChargeLabels = labels
        nextChargeErrors = errors
    }

    func nextChargeLabel(for item: RecurringItem) -> String {
        nextChargeLabels[item.id] ?? String(localized: "library.nextCharge.unavailable")
    }

    private func rebuildMonthlyAggregation(snapshot: ExchangeRateSnapshot?) {
        filteredMonthlyAggregation = aggregateRecurringSpend.execute(
            projections: filteredMonthlyProjections,
            reportingCurrencyCode: defaultCurrency,
            snapshot: snapshot,
            range: Self.aggregationRange
        )
    }

    private func currentCalculationRequiresExchangeRates() -> Bool {
        amountSortNeedsRates || aggregateRecurringSpend.requiresExchangeRates(
            projections: filteredMonthlyProjections,
            reportingCurrencyCode: defaultCurrency,
            range: Self.aggregationRange
        )
    }

    // MARK: - Amount Sorting

    /// Produces monthly values in the current reporting currency before sorting.
    /// Unknown conversions deliberately remain unavailable instead of falling back
    /// to a raw amount from another currency.
    private func sortItems(_ items: [RecurringItem], today: CivilDate) throws -> [RecurringItem] {
        guard sortOrder.isAmountBased else {
            return sortOrder.apply(to: items, nextCharges: nextCharges)
        }

        var sortKeys: [UUID: MonthlyAmountSortKey] = [:]
        for item in items {
            sortKeys[item.id] = monthlyAmountSortKey(for: item)
        }

        return items.sorted { lhs, rhs in
            let lhsKey = sortKeys[lhs.id] ?? .unavailable
            let rhsKey = sortKeys[rhs.id] ?? .unavailable
            return compareAmountSortKeys(lhsKey, rhsKey, lhs: lhs, rhs: rhs)
        }
    }

    private func monthlyAmountSortKey(for item: RecurringItem) -> MonthlyAmountSortKey {
        let amount: Decimal
        do {
            amount = try item.monthlyEquivalent
        } catch {
            normalizationErrors[item.id] = error
            return .unavailable
        }
        guard let reportingCurrencyCode = try? Money.normalizeCurrencyCode(defaultCurrency),
              let monthlyMoney = try? Money(
                  amount: amount,
                  currencyCode: item.currencyCode
              )
        else {
            return .unavailable
        }

        if monthlyMoney.currencyCode == reportingCurrencyCode {
            return .comparable(monthlyMoney.amount)
        }

        // An excluded row can still need a comparable sort key, never a subtotal contribution.
        amountSortNeedsRates = true
        guard let exchangeRateSnapshot,
              let conversion = try? convertMoney.execute(
                  original: monthlyMoney,
                  targetCurrencyCode: reportingCurrencyCode,
                  snapshot: exchangeRateSnapshot
              )
        else {
            return .unavailable
        }

        return .comparable(conversion.converted.amount)
    }

    private func compareAmountSortKeys(
        _ lhsKey: MonthlyAmountSortKey,
        _ rhsKey: MonthlyAmountSortKey,
        lhs: RecurringItem,
        rhs: RecurringItem
    ) -> Bool {
        switch (lhsKey, rhsKey) {
        case let (.comparable(lhsValue), .comparable(rhsValue)):
            if lhsValue != rhsValue {
                return sortOrder == .amountAsc ? lhsValue < rhsValue : lhsValue > rhsValue
            }
            return hasDeterministicTieBreak(lhs, before: rhs)
        case (.comparable, .unavailable):
            return true
        case (.unavailable, .comparable):
            return false
        case (.unavailable, .unavailable):
            return hasDeterministicTieBreak(lhs, before: rhs)
        }
    }

    private func hasDeterministicTieBreak(_ lhs: RecurringItem, before rhs: RecurringItem) -> Bool {
        let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if titleOrder != .orderedSame {
            return titleOrder == .orderedAscending
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

private enum MonthlyAmountSortKey {
    case comparable(Decimal)
    case unavailable
}

// MARK: - Library Section

extension LibraryViewModel {
    enum NextCharge: Equatable {
        case found(CivilDate)
        case unavailable
        case absent

        fileprivate var sortGroup: Int {
            switch self {
            case .found: 0
            case .unavailable: 1
            case .absent: 2
            }
        }
    }

    enum FailedAction: Equatable {
        case load
        case delete(itemID: UUID)
    }

    struct LibrarySection: Identifiable {
        let id: String
        let title: String?   // nil → no visible header
        let items: [RecurringItem]
    }
}

// MARK: - Status Filter

extension LibraryViewModel {
    enum StatusFilter: String, CaseIterable, Identifiable {
        case all
        case active
        case trial
        case paused
        case cancelled
        case archived

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all:       String(localized: "Все")
            case .active:    String(localized: "Активные")
            case .trial:     String(localized: "Пробные")
            case .paused:    String(localized: "Пауза")
            case .cancelled: String(localized: "Отменённые")
            case .archived:  String(localized: "Архив")
            }
        }

        var icon: String? {
            switch self {
            case .all:       nil
            case .active:    "checkmark.circle"
            case .trial:     "clock"
            case .paused:    "pause.circle"
            case .cancelled: "xmark.circle"
            case .archived:  "archivebox"
            }
        }

        func apply(to items: [RecurringItem]) -> [RecurringItem] {
            items.filter { item in
                if item.isInArchive { return self == .archived }
                switch self {
                case .all:       return true
                case .active:    return [.active, .dueSoon, .dueToday, .overdue, .failed].contains(item.status)
                case .trial:     return item.status == .trial
                case .paused:    return item.status == .paused
                case .cancelled: return item.status == .cancelled
                case .archived:  return false
                }
            }
        }
    }
}

// MARK: - Sort Order

extension LibraryViewModel {
    enum SortOrder: String, CaseIterable, Identifiable {
        case nextCharge
        case name
        case amountAsc
        case amountDesc
        case recentlyAdded

        var id: String { rawValue }

        var isAmountBased: Bool {
            switch self {
            case .amountAsc, .amountDesc:
                true
            case .nextCharge, .name, .recentlyAdded:
                false
            }
        }

        var title: String {
            switch self {
            case .nextCharge:   String(localized: "По дате списания")
            case .name:         String(localized: "По названию")
            case .amountAsc:    String(localized: "По цене ↑")
            case .amountDesc:   String(localized: "По цене ↓")
            case .recentlyAdded: String(localized: "Недавно добавленные")
            }
        }

        var shortTitle: String {
            switch self {
            case .nextCharge:    String(localized: "По дате")
            case .name:          String(localized: "По названию")
            case .amountAsc:     String(localized: "Цена ↑")
            case .amountDesc:    String(localized: "Цена ↓")
            case .recentlyAdded: String(localized: "Недавние")
            }
        }

        var icon: String {
            switch self {
            case .nextCharge:   "calendar.badge.clock"
            case .name:         "textformat.abc"
            case .amountAsc:    "arrow.up"
            case .amountDesc:   "arrow.down"
            case .recentlyAdded: "clock.arrow.circlepath"
            }
        }

        func apply(to items: [RecurringItem], nextCharges: [UUID: NextCharge]) -> [RecurringItem] {
            switch self {
            case .nextCharge:
                return items.sorted { lhs, rhs in
                    let left = nextCharges[lhs.id] ?? .unavailable
                    let right = nextCharges[rhs.id] ?? .unavailable
                    if left.sortGroup != right.sortGroup {
                        return left.sortGroup < right.sortGroup
                    }
                    if case let .found(leftDate) = left,
                       case let .found(rightDate) = right, leftDate != rightDate {
                        return leftDate < rightDate
                    }
                    let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
                    if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
            case .name:
                return items.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            case .amountAsc, .amountDesc:
                // Amount sorting requires reporting-currency projections built by
                // LibraryViewModel; raw monthly values are not cross-currency keys.
                return items
            case .recentlyAdded:
                return items.sorted { $0.createdAt > $1.createdAt }
            }
        }
    }
}
