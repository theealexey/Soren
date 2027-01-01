import Foundation

/// Analytics-only formatting and label placement policy. The chart receives its measured plot.
enum AnalyticsPresentation {
    static func forecastAmount(_ amount: Decimal, currency: String,
                               locale: Locale = PresentationLocale.current) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        let places = SupportedCurrency.all.first { $0.code == currency }?.decimalPlaces
            ?? formatter.maximumFractionDigits
        var source = amount
        var rounded = Decimal.zero
        NSDecimalRound(&rounded, &source, places, .plain)
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = amount != 0 && rounded == 0 ? 38 : places
        formatter.roundingMode = .halfUp
        return formatter.string(from: amount as NSDecimalNumber) ?? "\(amount) \(currency)"
    }

    static func compactForecastAmount(_ amount: Decimal, locale: Locale = PresentationLocale.current) -> String? {
        let style = Decimal.FormatStyle(locale: locale).notation(.compactName).precision(.significantDigits(1...2))
        let label = style.format(amount)
        guard amount == 0 || label != style.format(0) else { return nil }
        return label
    }

    enum ForecastLabelMode: Equatable {
        case full, compact, list
    }

    struct ForecastLabelMetrics {
        let barTop: CGPoint
        let monthWidth: CGFloat
        let fullWidth: CGFloat
        let compactWidth: CGFloat?
    }

    static func forecastLabelMode(in plot: CGRect, labels: [ForecastLabelMetrics],
                                  valueHeight: CGFloat, clearance: CGFloat) -> ForecastLabelMode {
        guard labels.count == 6, plot.width > 0, plot.height > 0 else { return .list }
        let ordered = labels.sorted { $0.barTop.x < $1.barTop.x }

        func fits(_ width: (ForecastLabelMetrics) -> CGFloat?) -> Bool {
            var previousRight: CGFloat?
            for label in ordered {
                guard let width = width(label) else { return false }
                let left = label.barTop.x - width / 2
                let right = label.barTop.x + width / 2
                guard left >= plot.minX, right <= plot.maxX,
                      previousRight.map({ $0 + clearance <= left }) ?? true else { return false }
                previousRight = right
            }
            return true
        }

        guard fits({ $0.monthWidth }), ordered.allSatisfy({
            $0.barTop.y - clearance - valueHeight >= plot.minY && $0.barTop.y <= plot.maxY
        }) else { return .list }
        if fits({ $0.fullWidth }) { return .full }
        return fits({ $0.compactWidth }) ? .compact : .list
    }
}

enum AnalyticsAnnualChargeState: Equatable {
    case found(CivilDate)
    case absent
    case unavailable
}

struct AnalyticsAnnualRow: Identifiable {
    let item: RecurringItem
    let chargeState: AnalyticsAnnualChargeState
    let subtitle: String
    let projectionError: Error?

    var id: UUID { item.id }
}

// MARK: - Analytics Screen State

/// Complete value-type snapshot of all Analytics tab outputs.
/// Built atomically by AnalyticsViewModel. Normalized sections use current
/// non-trial obligations; forecast uses all canonical schedule candidates.
///
/// Mirrors the HomeScreenState pattern: ViewModel exposes one state root;
/// AnalyticsView reads exclusively from screenState.
struct AnalyticsScreenState {
    let summary: DashboardSummary
    /// Canonical reporting-currency result for the monthly normalized spend.
    /// This distinguishes a genuine zero from partial or unavailable FX data.
    let monthlyAggregation: RecurringSpendAggregationResult?
    let categoryBreakdown: [CategorySpend]
    /// Complete-only provider grouping retained for ranking/comparison consumers.
    let providerBreakdown: [ProviderSpend]
    let monthlyProjections: [MonthlyProjection]
    let forecastMonths: [AnalyticsForecastMonthResult]
    /// Complete-only comparable trend derived from reporting-currency projections.
    let trendComparison: AnalyticsTrendComparison?
    let topItems: [TopSpendRowModel]
    let annualItems: [AnalyticsAnnualRow]
    let unusedItems: [RecurringItem]
    let defaultCurrency: String
    /// Pre-computed total monthly cost of unused items.
    /// Stored rather than computed to avoid requiring exchange-rate access on the struct.
    let unusedMonthlyCost: Decimal?
    var annualAggregation: RecurringSpendAggregationResult? = nil
    /// Separate from missing FX; no normalized subtotal is valid after this failure.
    var normalizationError: Error? = nil
    var appliedFXRevision: UInt64? = nil
    var isFXPreview = false
    var calculationQuote: ExchangeRateSnapshot?
    var unusedAggregation: RecurringSpendAggregationResult?
    var categoryRate: SpendAggregationRateMetadata?
    var topRate: SpendAggregationRateMetadata?

    /// Resolve the selection in this snapshot even when an FX revision changes the ranking.
    func categoryDetail(for category: ItemCategory) -> CategorySpend? {
        categoryBreakdown.first { $0.category == category }
    }

    func status(for result: RecurringSpendAggregationResult?, active: Bool) -> MetricStatus {
        MetricStatus(result, active: active, preview: isFXPreview, failed: normalizationError != nil,
                     snapshot: calculationQuote)
    }

    func forecastStatus(active: Bool) -> MetricStatus {
        MetricStatus.forecast(forecastMonths.map(\.aggregation), incomplete: hasIncompleteSchedule,
                              active: active, preview: isFXPreview, snapshot: calculationQuote)
    }

    var forecastMissingCurrencyCodes: [String] {
        forecastFXResult?.missingCurrencyCodes ?? []
    }

    // Empty schedule months are valid chart zeros but do not make a missing quotation partial.
    private var forecastAmounts: [RecurringSpendAggregationResult] {
        forecastMonths.filter { !$0.schedule.charges.isEmpty }.map(\.aggregation)
    }

    private var hasIncompleteSchedule: Bool {
        forecastMonths.contains { $0.schedule.monetaryCompleteness != .complete }
    }

    var forecastFXResult: FXResultState? {
        FXResultState(forecastAmounts, revision: appliedFXRevision, preview: isFXPreview,
                      incompleteSchedule: hasIncompleteSchedule)
    }

    var fxResult: FXResultState? {
        let totals = includedItemCount == 0 ? [] : [monthlyAggregation, annualAggregation].compactMap { $0 }
        return FXResultState(totals + forecastAmounts, revision: appliedFXRevision, preview: isFXPreview,
                             incompleteSchedule: normalizationError != nil || hasIncompleteSchedule)
    }

    var includedItemCount: Int { summary.activeItemCount }

    func includedCountLabel(locale: Locale = PresentationLocale.current, bundle: Bundle = .main) -> String {
        let count = includedItemCount.formatted(.number.locale(locale))
        return String(localized: "analytics.includedCount \(count)", bundle: bundle, locale: locale)
    }

    /// Empty is a source-data fact, never an alias for failed FX aggregation.
    var isEmpty: Bool {
        summary.activeItemCount == 0 && forecastMonths.allSatisfy {
            $0.schedule.eventCount == 0 && $0.schedule.monetaryCompleteness == .complete
        }
    }

    static let empty = AnalyticsScreenState(
        summary: .empty,
        monthlyAggregation: nil,
        categoryBreakdown: [],
        providerBreakdown: [],
        monthlyProjections: [],
        forecastMonths: [],
        trendComparison: nil,
        topItems: [] as [TopSpendRowModel],
        annualItems: [],
        unusedItems: [],
        defaultCurrency: UserPreferences.default.defaultCurrencyCode,
        unusedMonthlyCost: nil
    )
}
