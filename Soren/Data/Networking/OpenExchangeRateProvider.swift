import Foundation
import os

// MARK: - Open Exchange Rate Provider

/// Fetches live rates from open.er-api.com (free, no API key, 168 currencies).
/// Uses a 3-tier caching strategy: in-memory → disk → network → stale fallback.
actor OpenExchangeRateProvider: ExchangeRateProvider {

    private typealias CacheEntry = (rates: ExchangeRates, sourceDate: Date?)

    private let staleness: TimeInterval
    private let now: @Sendable () -> Date
    private let loadCachedRates: @Sendable () async -> CacheEntry?
    private let saveCachedRates: @Sendable (ExchangeRates) async -> Void
    private let request: @Sendable (URL) async throws -> ExchangeRateHTTPResponse

    let revisions: ExchangeRateRevisions? = ExchangeRateRevisions()
    private var delivery: UInt64 = 0

    private var memory: CacheEntry?

    // The actor owns the operation and continuations. Cancellation handlers run
    // synchronously outside the actor, so withdrawal must be visible before the
    // actor next decides whether to join or publish a suspended request.
    private struct Refresh {
        let id: UUID
        let work: Task<Void, Never>
        let active: OSAllocatedUnfairLock<Set<UUID>>
    }

    private typealias Outcome = Result<ExchangeRateSnapshot, any Error>
    private var refresh: Refresh?
    private var waiters: [UUID: CheckedContinuation<Outcome, Never>] = [:]
    // Keep the latest write as the barrier. A resumed predecessor must never clear its successor.
    private var pendingSave: Task<Void, Never>?

    private static let apiURLString = "https://open.er-api.com/v6/latest/USD"

    init(
        session: URLSession = .shared,
        staleness: TimeInterval = 6 * 3600
    ) {
        let cache = UserDefaultsExchangeRateCache()
        self.staleness = staleness
        self.now = Date.init
        self.loadCachedRates = { await Self.readCache(cache) }
        self.saveCachedRates = { rates in await cache.save(rates) }
        self.request = { url in
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else {
                throw ExchangeRateError.serverError
            }
            return ExchangeRateHTTPResponse(data: data, statusCode: http.statusCode)
        }
    }

    init<Cache: ExchangeRateCache>(
        cache: Cache,
        staleness: TimeInterval = 6 * 3600,
        now: @escaping @Sendable () -> Date,
        request: @escaping @Sendable (URL) async throws -> ExchangeRateHTTPResponse
    ) {
        self.staleness = staleness
        self.now = now
        self.loadCachedRates = { await Self.readCache(cache) }
        self.saveCachedRates = { rates in await cache.save(rates) }
        self.request = request
    }

    func latestSnapshot() async throws -> ExchangeRateSnapshot {
        try Task.checkCancellation()
        let currentDate = now()
        if let memory, isFresh(memory.rates, at: currentDate) {
            let value = snapshot(for: memory, at: currentDate)
            await announce(value)
            try Task.checkCancellation()
            return value
        }

        let id = UUID()
        let operation = joinOrStartRefresh(waiter: id)
        let result: Outcome = await withTaskCancellationHandler {
            await withCheckedContinuation(isolation: self) { continuation in
                waiters[id] = continuation
            }
        } onCancel: {
            let last = operation.active.withLock { ids in
                ids.remove(id)
                return ids.isEmpty
            }
            if last { operation.work.cancel() }
            Task { await self.cancelWaiter(id) }
        }
        try Task.checkCancellation()
        return try result.get()
    }

    private func joinOrStartRefresh(waiter: UUID) -> Refresh {
        if let refresh, refresh.active.withLock({ ids in
            guard !ids.isEmpty else { return false }
            return ids.insert(waiter).inserted
        }) {
            return refresh
        }

        let id = UUID()
        let operation = Refresh(
            id: id,
            work: Task { await self.resolve(id: id) },
            active: OSAllocatedUnfairLock(initialState: Set([waiter]))
        )
        refresh = operation
        return operation
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(returning: .failure(CancellationError()))
    }

    private func resolve(id: UUID) async {
        let result: Outcome
        do {
            result = .success(try await resolveSnapshot(id: id))
        } catch {
            result = .failure(error)
        }
        guard let current = refresh, current.id == id else { return }
        refresh = nil
        let ids = current.active.withLock { ids in
            defer { ids.removeAll() }
            return ids
        }
        // Publish once for the accepted operation, after B1 has claimed its live waiters.
        if !ids.isEmpty, case let .success(value) = result {
            await announce(value)
        }
        for waiter in ids {
            waiters.removeValue(forKey: waiter)?.resume(returning: result)
        }
    }

    private func announce(_ snapshot: ExchangeRateSnapshot) async {
        delivery += 1
        await revisions?.accept(snapshot, delivery: delivery)
    }

    private func checkOwnership(_ id: UUID) throws {
        guard let refresh, refresh.id == id, !Task.isCancelled,
              refresh.active.withLock({ !$0.isEmpty }) else { throw CancellationError() }
    }

    private func resolveSnapshot(id: UUID) async throws -> ExchangeRateSnapshot {
        // Once accepted, a write must finish before another revision reads or writes disk.
        await pendingSave?.value
        try checkOwnership(id)
        let disk = await loadCachedRates()
        try checkOwnership(id)
        let entry = preferredCache(memory: memory, disk: disk)
        let currentDate = now()
        if let entry, isFresh(entry.rates, at: currentDate) {
            memory = entry
            return snapshot(for: entry, at: currentDate)
        }

        do {
            let rates = try await fetchFromAPI()
            try checkOwnership(id)
            if let entry, let sourceDate = entry.sourceDate, rates.date < sourceDate {
                return snapshot(for: entry, at: now())
            }

            // Commit before suspending. A cancelled transport cannot publish
            // after its last owner leaves, even if it ignores cancellation.
            memory = (rates, rates.date)
            let write = Task { [saveCachedRates] in await saveCachedRates(rates) }
            pendingSave = write
            await write.value
            return snapshot(for: (rates, rates.date), at: now())
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try checkOwnership(id)
            if let entry { return snapshot(for: entry, at: now()) }
            throw ExchangeRateError.unavailable
        }
    }

    private static func readCache(_ cache: any ExchangeRateCache) async -> CacheEntry? {
        if let persistent = cache as? UserDefaultsExchangeRateCache {
            return await persistent.loadEntry()
        }
        // Unversioned caches may contain a date synthesized from the fetch time.
        guard let rates = await cache.load() else { return nil }
        return (rates, rates.date == rates.fetchedAt ? nil : rates.date)
    }

    private func preferredCache(memory: CacheEntry?, disk: CacheEntry?) -> CacheEntry? {
        guard let memory, let disk else { return memory ?? disk }
        guard let diskDate = disk.sourceDate else { return memory }
        guard let memoryDate = memory.sourceDate else { return disk }
        if diskDate == memoryDate {
            return disk.rates.fetchedAt > memory.rates.fetchedAt ? disk : memory
        }
        return diskDate > memoryDate ? disk : memory
    }

    // MARK: - Private

    private func isFresh(_ rates: ExchangeRates, at currentDate: Date) -> Bool {
        currentDate.timeIntervalSince(rates.fetchedAt) < staleness
    }

    private func snapshot(for entry: CacheEntry, at currentDate: Date) -> ExchangeRateSnapshot {
        let rates = entry.rates
        let age = max(0, currentDate.timeIntervalSince(rates.fetchedAt))
        let freshness: ExchangeRateFreshness = age < staleness ? .fresh : .stale(age: age)
        return ExchangeRateSnapshot(exchangeRates: rates, freshness: freshness, verifiedProviderDate: entry.sourceDate)
    }

    private func fetchFromAPI() async throws -> ExchangeRates {
        guard let apiURL = URL(string: Self.apiURLString) else {
            throw ExchangeRateError.invalidEndpoint
        }
        let response = try await request(apiURL)
        guard response.statusCode == 200 else {
            throw ExchangeRateError.serverError
        }

        let decoded = try JSONDecoder().decode(OpenERResponse.self, from: response.data)
        guard decoded.result == "success", let sourceDate = decoded.parsedDate else {
            throw ExchangeRateError.serverError
        }

        let fetchedAt = now()

        return ExchangeRates(
            base: decoded.baseCode,
            date: sourceDate,
            rates: decoded.rates,
            fetchedAt: fetchedAt
        )
    }
}

struct ExchangeRateHTTPResponse: Sendable {
    let data: Data
    let statusCode: Int
}

// MARK: - API Response

private struct OpenERResponse: Decodable {
    let result: String
    let baseCode: String
    let timeLastUpdateUtc: String?
    let rates: [String: Decimal]

    var parsedDate: Date? {
        guard let timeLastUpdateUtc else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.date(from: timeLastUpdateUtc)
    }

    enum CodingKeys: String, CodingKey {
        case result
        case baseCode = "base_code"
        case timeLastUpdateUtc = "time_last_update_utc"
        case rates
    }
}

// MARK: - Errors

/// Typed failures from the exchange-rate networking layer.
/// Localized user-facing messages, if ever needed, must be produced
/// by a formatter in the presentation layer — not here.
enum ExchangeRateError: Error, Equatable, Sendable {
    case invalidEndpoint
    case serverError
    case unavailable
}

// MARK: - Static Provider for Previews

/// Returns hardcoded rates for SwiftUI previews and tests.
struct StaticExchangeRateProvider: ExchangeRateProvider {
    var rates: ExchangeRates
    var freshness: ExchangeRateFreshness

    init(rates: ExchangeRates = .preview, freshness: ExchangeRateFreshness = .fresh) {
        self.rates = rates
        self.freshness = freshness
    }

    func latestSnapshot() async throws -> ExchangeRateSnapshot {
        ExchangeRateSnapshot(exchangeRates: rates, freshness: freshness)
    }
}

extension ExchangeRates {
    static let preview = ExchangeRates(
        base: "USD",
        date: .now,
        rates: [
            "RUB": 87.5, "EUR": 0.92, "GBP": 0.79, "TRY": 38.2,
            "KZT": 483, "BYN": 2.97, "GEL": 2.7, "AMD": 377,
            "AED": 3.67, "JPY": 150.3, "CNY": 7.24,
        ],
        fetchedAt: .now
    )
}
