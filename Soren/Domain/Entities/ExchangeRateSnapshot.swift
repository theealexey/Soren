import Foundation

// MARK: - Exchange Rate Snapshot

enum ExchangeRateFreshness: Equatable, Sendable {
    case fresh
    case stale(age: TimeInterval)
}

/// Rates together with the cache freshness visible to production callers.
struct ExchangeRateSnapshot: Equatable, Sendable {
    let exchangeRates: ExchangeRates
    let freshness: ExchangeRateFreshness

    /// A legacy cache can have a synthesized date used by the conversion adapter.
    /// Only this optional date is suitable for attribution to the quotation source.
    let verifiedProviderDate: Date?

    init(exchangeRates: ExchangeRates, freshness: ExchangeRateFreshness) {
        self.init(exchangeRates: exchangeRates, freshness: freshness, verifiedProviderDate: exchangeRates.date)
    }

    init(exchangeRates: ExchangeRates, freshness: ExchangeRateFreshness, verifiedProviderDate: Date?) {
        self.exchangeRates = exchangeRates
        self.freshness = freshness
        self.verifiedProviderDate = verifiedProviderDate
    }

    var baseCurrencyCode: String { exchangeRates.base }
    var rates: [String: Decimal] { exchangeRates.rates }
    var providerDate: Date { exchangeRates.date }
    var fetchedAt: Date { exchangeRates.fetchedAt }
}
