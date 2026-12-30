import Foundation

// MARK: - Exchange Rates

/// Snapshot of exchange rates relative to a base currency.
/// Rates are fetched from an external API and cached locally.
struct ExchangeRates: Equatable, Sendable {
    /// Base currency code (e.g. "USD").
    let base: String
    /// Date when rates were published by the source.
    let date: Date
    /// Currency code → rate relative to base. Does not include base itself.
    let rates: [String: Decimal]
    /// When these rates were fetched (for staleness checks).
    let fetchedAt: Date

    /// Convert an amount between two currencies using cross-rate math.
    /// Compatibility adapter for screens not yet migrated to `ConvertMoneyUseCase`.
    func convert(_ amount: Decimal, from source: String, to target: String) -> Decimal? {
        guard let original = try? Money(amount: amount, currencyCode: source) else {
            return nil
        }
        let snapshot = ExchangeRateSnapshot(exchangeRates: self, freshness: .fresh)
        return try? ConvertMoneyUseCase()
            .execute(original: original, targetCurrencyCode: target, snapshot: snapshot)
            .converted.amount
    }

    static let empty = ExchangeRates(base: "USD", date: .distantPast, rates: [:], fetchedAt: .distantPast)
}

// MARK: - Exchange Rate Provider

/// Abstraction for fetching exchange rates.
/// Domain layer depends on this protocol; Data layer provides the implementation.
protocol ExchangeRateProvider: Sendable {
    /// One replay channel per live provider. Fixed quotations need no observation.
    var revisions: ExchangeRateRevisions? { get }

    /// Fetch rates together with their cache freshness.
    func latestSnapshot() async throws -> ExchangeRateSnapshot
}

extension ExchangeRateProvider {
    var revisions: ExchangeRateRevisions? { nil }

    /// Compatibility adapter for existing callers during the staged migration.
    func latestRates() async throws -> ExchangeRates {
        try await latestSnapshot().exchangeRates
    }
}

struct ExchangeRateRevision: Equatable, Sendable {
    let id: UInt64
    let snapshot: ExchangeRateSnapshot
}

@MainActor
protocol ExchangeRateObserver: AnyObject, Sendable {
    func exchangeRatesChanged(_ revision: ExchangeRateRevision)
}

/// Replay of the provider's last accepted publication. No fetch, TTL or fallback policy lives here.
final class ExchangeRateRevisions: Sendable {
    @MainActor private(set) var current: ExchangeRateRevision?
    private struct Subscriber: Sendable {
        weak var observer: (any ExchangeRateObserver)?
    }

    @MainActor private var observers: [Subscriber] = []
    @MainActor private var lastDelivery: UInt64 = 0

    @MainActor
    func observe(_ observer: any ExchangeRateObserver) {
        observers.removeAll { $0.observer == nil || $0.observer === observer }
        observers.append(Subscriber(observer: observer))
    }

    @MainActor
    func accept(_ snapshot: ExchangeRateSnapshot, delivery: UInt64) {
        // Actor deliveries can cross on the hop to the main actor.
        guard delivery > lastDelivery else { return }
        lastDelivery = delivery
        if let previous = current?.snapshot, previous.exchangeRates == snapshot.exchangeRates,
           previous.verifiedProviderDate == snapshot.verifiedProviderDate {
            // Increasing elapsed seconds alone must not trigger another calculation.
            switch (previous.freshness, snapshot.freshness) {
            case (.fresh, .fresh), (.stale, .stale): return
            default: break
            }
        }
        let revision = ExchangeRateRevision(id: delivery, snapshot: snapshot)
        current = revision
        for subscriber in observers {
            subscriber.observer?.exchangeRatesChanged(revision)
        }
    }
}
