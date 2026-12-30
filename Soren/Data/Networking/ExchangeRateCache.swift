import Foundation

// MARK: - Exchange Rate Cache Protocol

/// Abstraction for persisting exchange rates between app launches.
protocol ExchangeRateCache: Sendable {
    func load() async -> ExchangeRates?
    func save(_ rates: ExchangeRates) async
}

// MARK: - UserDefaults Implementation

/// Persists exchange rates in UserDefaults as JSON behind actor isolation.
actor UserDefaultsExchangeRateCache: ExchangeRateCache {
    private let defaults: UserDefaults
    private let key = "soren.exchangeRates"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() async -> ExchangeRates? {
        loadEntry()?.rates
    }

    /// Keep legacy entries readable without using their synthesized fetch date
    /// as a quotation date. A verified quote can also arrive exactly on the second.
    func loadEntry() -> (rates: ExchangeRates, sourceDate: Date?)? {
        guard let data = defaults.data(forKey: key),
              let entry = try? JSONDecoder().decode(CodableExchangeRates.self, from: data)
        else { return nil }
        let verified = entry.verifiedDate ?? (entry.date != entry.fetchedAt)
        return (entry.toDomain(), verified ? entry.date : nil)
    }

    func save(_ rates: ExchangeRates) async {
        let codable = CodableExchangeRates(from: rates)
        if let data = try? JSONEncoder().encode(codable) {
            defaults.set(data, forKey: key)
        }
    }
}

// MARK: - Codable Wrapper

/// Private Codable wrapper for ExchangeRates (Domain type stays Codable-free).
private struct CodableExchangeRates: Codable {
    let base: String
    let date: Date
    let rates: [String: Decimal]
    let fetchedAt: Date
    let verifiedDate: Bool?

    init(from domain: ExchangeRates) {
        self.base = domain.base
        self.date = domain.date
        self.rates = domain.rates
        self.fetchedAt = domain.fetchedAt
        self.verifiedDate = true
    }

    func toDomain() -> ExchangeRates {
        ExchangeRates(base: base, date: date, rates: rates, fetchedAt: fetchedAt)
    }
}
