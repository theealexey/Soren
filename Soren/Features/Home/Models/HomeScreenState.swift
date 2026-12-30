import Foundation

// MARK: - Monthly Plan Hero

struct MonthlyPlanHeroPresentation: Equatable, Sendable {
    enum PrimaryStyle: Equatable, Sendable {
        case financialValue
        case statement
    }

    let title: String
    let primary: String
    let primaryStyle: PrimaryStyle
    let leadingSupport: String
    let trailingSupportLabel: String?
    let trailingSupportValue: String?
    let accessibilityLabel: String
}

// MARK: - Upcoming Charges

struct UpcomingChargePresentation: Identifiable, Equatable, Sendable {
    let item: RecurringItem
    let scheduledDate: Date
    let providerName: String
    let amount: String
    let chargeDate: String
    let accessibilityLabel: String

    var id: ScheduledChargeOccurrence {
        ScheduledChargeOccurrence(itemID: item.id, date: scheduledDate)
    }
}

struct UpcomingChargesPresentation: Equatable, Sendable {
    let rows: [UpcomingChargePresentation]
}

struct MonthSchedulePresentation: Equatable, Sendable {
    struct Occurrence: Equatable, Sendable {
        let itemID: UUID
        let day: Int
    }

    let year: Int
    let month: Int
    let daysInMonth: Int
    let todayDay: Int
    let occurrences: [Occurrence]
}

// MARK: - Home Screen State

/// Complete presentation snapshot for the production Soft Club Overview.
struct HomeScreenState: Equatable, Sendable {
    let monthLabel: String
    let monthlyPlan: MonthlyPlanHeroPresentation
    let monthSchedule: MonthSchedulePresentation?
    let statusCounts: SubscriptionStatusCounts?
    let overviewInsight: OverviewInsightPresentation?
    let upcoming: UpcomingChargesPresentation
    let isLoaded: Bool
    let hasError: Bool
    /// A partial or unavailable aggregation never supplies the displayed plan amount.
    var scheduleIncomplete = false
    var planQuote: ExchangeRateSnapshot? = nil
    var monthlyAggregation: MonthlyPlanAggregation? = nil
    var appliedFXRevision: UInt64? = nil
    var insightAggregation: RecurringSpendAggregationResult? = nil
    var isFXPreview = false

    var insightRateMetadata: SpendAggregationRateMetadata? { insightAggregation?.rateMetadata }

    var fxResult: FXResultState? {
        let totals = [monthlyAggregation?.planned, monthlyAggregation?.remaining, insightAggregation]
        return FXResultState(totals.compactMap { $0 }, revision: appliedFXRevision, preview: isFXPreview)
    }
}

// MARK: - Metric-local financial presentation

/// Only conversions contributing to this value can qualify its displayed amount.
/// Revision ownership and input replacement stay with the publishing view model.
struct MetricStatus: Equatable {
    let lines: [String]
    let showsAmount: Bool
    let isPartial: Bool
    let isPending: Bool

    init(_ result: RecurringSpendAggregationResult?, active: Bool = false,
         preview: Bool = false, requiresComplete: Bool = false,
         incomplete: Bool = false, failed: Bool = false,
         snapshot: ExchangeRateSnapshot? = nil, locale: Locale = PresentationLocale.current,
         bundle: Bundle = .main) {
        self.init(results: [result].compactMap { $0 }, active: active, preview: preview,
                  requiresComplete: requiresComplete, incomplete: incomplete, failed: failed, forecast: false,
                  snapshot: snapshot, locale: locale, bundle: bundle)
    }

    init(metadata: SpendAggregationRateMetadata?, active: Bool) {
        self.init(results: [], active: active, preview: false, incomplete: false, failed: false,
                  forecast: false, snapshot: nil, locale: PresentationLocale.current,
                  bundle: .main, groupRate: metadata)
    }

    static func forecast(_ results: [RecurringSpendAggregationResult], incomplete: Bool,
                         active: Bool = false, preview: Bool = false,
                         snapshot: ExchangeRateSnapshot? = nil) -> Self {
        Self(results: results, active: active, preview: preview, incomplete: incomplete,
             failed: false, forecast: true, snapshot: snapshot, locale: PresentationLocale.current, bundle: .main)
    }

    private init(results: [RecurringSpendAggregationResult], active: Bool, preview: Bool,
                 requiresComplete: Bool = false,
                 incomplete: Bool, failed: Bool, forecast: Bool, snapshot: ExchangeRateSnapshot?,
                 locale: Locale, bundle: Bundle, groupRate: SpendAggregationRateMetadata? = nil) {
        let codes = Set(results.flatMap(\.missingCurrencyCodes)).sorted()
        let used = results.compactMap(\.rateMetadata) + [groupRate].compactMap { $0 }
        let dependsOnRates = !used.isEmpty || !codes.isEmpty || (preview && results.isEmpty && !forecast)
        let provisional = preview && dependsOnRates
        let refreshing = active && dependsOnRates
        let partial = results.contains { if case .partial = $0 { return true }; return false }
        let invalidTarget = results.contains {
            if case .unavailable(_, _, .invalidReportingCurrencyCode, _) = $0 { return true }
            return false
        }
        let blocked = failed || invalidTarget || incomplete
        // Cancellation can leave a provisional local projection. Never promote it to a terminal failure.
        isPending = !blocked && refreshing
        showsAmount = !blocked && !provisional && !results.isEmpty &&
            (forecast ? results.count == 6 && results.allSatisfy(\.isComplete)
                      : results.first?.total != nil && (!requiresComplete || !partial))
        isPartial = showsAmount && partial
        var messages: [String] = []
        if failed {
            messages.append(String(localized: "Не удалось рассчитать", bundle: bundle, locale: locale))
        } else if invalidTarget {
            messages.append(String(localized: "Не удалось определить валюту отчёта", bundle: bundle, locale: locale))
        } else {
            if incomplete {
                messages.append(forecast
                    ? String(localized: "Прогноз недоступен: неполное расписание", bundle: bundle, locale: locale)
                    : String(localized: "Сумма недоступна: расписание неполное", bundle: bundle, locale: locale))
            }
            if isPartial {
                messages.append(String(localized: "Частичная сумма", bundle: bundle, locale: locale))
            }
            if refreshing {
                messages.append(String(localized: "Пересчитываем суммы…", bundle: bundle, locale: locale))
            }
            if !provisional {
                let list = codes.joined(separator: ", ")
                if !codes.isEmpty {
                    // Aggregation also reports invalid rates as missing codes. Only
                    // absent entries in the actual quotation prove a missing rate.
                    if let snapshot, codes.allSatisfy({ code in
                        code != snapshot.baseCurrencyCode && snapshot.rates[code] == nil
                    }) {
                        messages.append(forecast
                            ? String(localized: "Нет курсов для \(list) в прогнозе", bundle: bundle, locale: locale)
                            : String(localized: "Нет курсов для \(list)", bundle: bundle, locale: locale))
                    } else {
                        messages.append(String(localized: "Не удалось пересчитать: \(list)", bundle: bundle, locale: locale))
                    }
                } else if results.contains(where: { $0.total == nil }) {
                    messages.append(String(localized: "Курсы валют недоступны", bundle: bundle, locale: locale))
                }
            }
            if !provisional && (showsAmount || forecast || groupRate != nil) {
                for metadata in used {
                    guard case .stale = metadata.freshness else { continue }
                    let message: String
                    if let day = metadata.providerDate {
                        let date = Self.quoteDate(day, locale: locale)
                        message = String(localized: "По курсу от \(date)", bundle: bundle, locale: locale)
                    } else {
                        message = String(localized: "Дата курса неизвестна", bundle: bundle, locale: locale)
                    }
                    if !messages.contains(message) { messages.append(message) }
                }
            }
        }
        lines = messages
    }

    static func quoteDate(_ date: Date, locale: Locale, now: Date = .now) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = .gmt
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "dMMM" : "dMMMy")
        return formatter.string(from: date)
    }
}
