import Foundation
import Testing
import os
@testable import Soren

@Suite("OpenExchangeRateProvider", .serialized)
struct OpenExchangeRateProviderTests {
    private enum RequestFailure: Error {
        case offline
        case unexpectedRequest
    }

    private actor MemoryRateCache: ExchangeRateCache {
        private var stored: ExchangeRates?
        private(set) var writes: [ExchangeRates] = []
        private var saveStarted: AsyncStream<Void>.Continuation?
        private var saveGate: CheckedContinuation<Void, Never>?

        func pauseNextSave(_ signal: AsyncStream<Void>.Continuation) {
            saveStarted = signal
        }

        func resumeSave() {
            saveGate?.resume()
            saveGate = nil
        }

        init(stored: ExchangeRates? = nil) {
            self.stored = stored
        }

        func load() async -> ExchangeRates? {
            stored
        }

        func save(_ rates: ExchangeRates) async {
            if let saveStarted {
                self.saveStarted = nil
                await withCheckedContinuation { gate in
                    saveGate = gate
                    saveStarted.yield(())
                }
            }
            writes.append(rates)
            stored = rates
        }
    }

    private actor RequestStub {
        enum Outcome: Sendable {
            case response(ExchangeRateHTTPResponse)
            case failure
            case cancelled
        }

        private var outcomes: [Outcome]
        private var calls = 0

        init(outcomes: [Outcome]) {
            self.outcomes = outcomes
        }

        func perform(url: URL) throws -> ExchangeRateHTTPResponse {
            calls += 1
            guard let outcome = outcomes.first else {
                throw RequestFailure.unexpectedRequest
            }
            outcomes.removeFirst()
            switch outcome {
            case .response(let response):
                return response
            case .cancelled:
                throw CancellationError()
            case .failure:
                throw RequestFailure.offline
            }
        }

        func callCount() -> Int {
            calls
        }
    }

    /// Deliberately ignores task cancellation. The test owns the order of HTTP responses.
    private actor ControlledTransport {
        private var pending: [Int: CheckedContinuation<ExchangeRateHTTPResponse, Never>] = [:]
        private var arrivals: [Int: CheckedContinuation<Void, Never>] = [:]
        private(set) var count = 0
        private(set) var cancelledRequests: Set<Int> = []

        func send() async -> ExchangeRateHTTPResponse {
            count += 1
            let index = count
            let response: ExchangeRateHTTPResponse = await withCheckedContinuation { continuation in
                pending[index] = continuation
                arrivals.removeValue(forKey: index)?.resume()
            }
            if Task.isCancelled { cancelledRequests.insert(index) }
            return response
        }

        func waitForRequest(_ index: Int) async {
            guard count < index else { return }
            await withCheckedContinuation { arrivals[index] = $0 }
        }

        func respond(_ index: Int, with response: ExchangeRateHTTPResponse) {
            pending.removeValue(forKey: index)?.resume(returning: response)
        }
    }

    private struct Clock: Sendable {
        private struct State {
            var date = Date(timeIntervalSince1970: 2_000_000_000)
            var observer: AsyncStream<Void>.Continuation?
        }

        private let instant = OSAllocatedUnfairLock(initialState: State())

        func read() -> Date {
            let (date, signal) = instant.withLock { state in
                defer { state.observer = nil }
                return (state.date, state.observer)
            }
            signal?.yield(())
            return date
        }

        func observeNextRead(_ observer: AsyncStream<Void>.Continuation) {
            instant.withLock { $0.observer = observer }
        }

        func advance(_ seconds: TimeInterval) {
            instant.withLock { $0.date.addTimeInterval(seconds) }
        }
    }

    // Signal on the provider's executor. The subsequent actor barrier cannot
    // run until latestSnapshot has registered its continuation and suspended.
    private static func join(
        _ provider: isolated OpenExchangeRateProvider, entered: AsyncStream<Void>.Continuation
    ) async throws -> ExchangeRateSnapshot {
        entered.yield(())
        return try await provider.latestSnapshot()
    }

    private func joinedWaiter(
        _ provider: OpenExchangeRateProvider
    ) async -> Task<ExchangeRateSnapshot, any Error> {
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let waiter = Task { try await Self.join(provider, entered: signal) }
        var events = entered.makeAsyncIterator()
        _ = await events.next()
        await Self.barrier(provider)
        return waiter
    }

    private static func barrier(_ provider: isolated OpenExchangeRateProvider) {}

    private func rates(fetchedAt: Date) -> ExchangeRates {
        ExchangeRates(
            base: "USD",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            rates: ["RUB": 90],
            fetchedAt: fetchedAt
        )
    }

    private func successResponse(
        date: String = "Tue, 14 Jul 2026 00:00:00 +0000", rub: Int = 90
    ) throws -> ExchangeRateHTTPResponse {
        let json = """
        {
          "result": "success",
          "base_code": "USD",
          "time_last_update_utc": "\(date)",
          "rates": { "RUB": \(rub), "EUR": 0.9 }
        }
        """
        let data = try #require(json.data(using: .utf8))
        return ExchangeRateHTTPResponse(data: data, statusCode: 200)
    }

    @Test("A shared publication changes once per quotation or freshness transition")
    @MainActor
    func publicationIdentity() async throws {
        let clock = Clock()
        let request = RequestStub(outcomes: [.response(try successResponse()), .failure, .failure])
        let provider = OpenExchangeRateProvider(cache: MemoryRateCache(), now: { clock.read() }) { url in
            try await request.perform(url: url)
        }
        let channel = await provider.revisions
        let source = try #require(channel)
        #expect(source.current == nil)
        _ = try await provider.latestSnapshot()
        let first = try #require(source.current)
        _ = try await provider.latestSnapshot()
        #expect(source.current == first)
        clock.advance(21_600)
        _ = try await provider.latestSnapshot()
        let stale = try #require(source.current)
        #expect(stale.id > first.id)
        #expect(stale.snapshot.exchangeRates == first.snapshot.exchangeRates)
        #expect(stale.snapshot.freshness == .stale(age: 21_600))
        clock.advance(1)
        _ = try await provider.latestSnapshot()
        #expect(source.current == stale)
        #expect(await request.callCount() == 3)
    }

    @Test("Fresh disk cache returns a fresh snapshot without network")
    func freshDiskCache() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let cached = rates(fetchedAt: now.addingTimeInterval(-3_600))
        let cache = MemoryRateCache(stored: cached)
        let request = RequestStub(outcomes: [])
        let provider = OpenExchangeRateProvider(
            cache: cache,
            now: { now },
            request: { url in try await request.perform(url: url) }
        )

        let snapshot = try await provider.latestSnapshot()

        #expect(snapshot.exchangeRates == cached)
        #expect(snapshot.freshness == .fresh)
        #expect(await request.callCount() == 0)
    }

    @Test("Successful network result is fresh and reused from memory")
    func networkThenMemory() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let cache = MemoryRateCache()
        let request = RequestStub(outcomes: [.response(try successResponse())])
        let provider = OpenExchangeRateProvider(
            cache: cache,
            now: { now },
            request: { url in try await request.perform(url: url) }
        )

        let first = try await provider.latestSnapshot()
        let second = try await provider.latestSnapshot()

        #expect(first.freshness == .fresh)
        #expect(first.fetchedAt == now)
        #expect(second == first)
        #expect(await request.callCount() == 1)
        #expect(await cache.load() == first.exchangeRates)
    }

    @Test("Network failure returns stale last-known snapshot with age")
    func staleFallback() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let age: TimeInterval = 7 * 3_600
        let cached = rates(fetchedAt: now.addingTimeInterval(-age))
        let cache = MemoryRateCache(stored: cached)
        let request = RequestStub(outcomes: [.failure])
        let provider = OpenExchangeRateProvider(
            cache: cache,
            now: { now },
            request: { url in try await request.perform(url: url) }
        )

        let snapshot = try await provider.latestSnapshot()

        #expect(snapshot.exchangeRates == cached)
        #expect(snapshot.freshness == .stale(age: age))
        #expect(snapshot.fetchedAt == cached.fetchedAt)
        #expect(await cache.load() == cached)
    }

    @Test("Network failure without cache returns typed unavailable error")
    func unavailableWithoutCache() async {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let cache = MemoryRateCache()
        let request = RequestStub(outcomes: [.failure])
        let provider = OpenExchangeRateProvider(
            cache: cache,
            now: { now },
            request: { url in try await request.perform(url: url) }
        )

        await #expect(throws: ExchangeRateError.unavailable) {
            try await provider.latestSnapshot()
        }
    }

    @Test("Concurrent cold callers share the disk miss, network response and cache write")
    func concurrentMisses() async throws {
        let cache = MemoryRateCache()
        let transport = ControlledTransport()
        let provider = OpenExchangeRateProvider(cache: cache, now: { .distantFuture }) { _ in
            await transport.send()
        }
        let first = Task { try await provider.latestSnapshot() }
        await transport.waitForRequest(1)
        let second = await joinedWaiter(provider)
        let third = await joinedWaiter(provider)
        #expect(await transport.count == 1)
        await transport.respond(1, with: try successResponse())
        let result = try await first.value
        let other = try await second.value
        let last = try await third.value
        #expect(result == other && other == last)
        #expect(await transport.count == 1)
        #expect(await cache.writes == [result.exchangeRates])
    }

    @Test("Fresh through 05:59:59, reload at 06:00:00 even when the publication date is unchanged")
    func exactTTL() async throws {
        let clock = Clock()
        let cache = MemoryRateCache()
        let request = RequestStub(outcomes: [.response(try successResponse()), .response(try successResponse())])
        let provider = OpenExchangeRateProvider(cache: cache, now: { clock.read() }) { url in
            try await request.perform(url: url)
        }
        let first = try await provider.latestSnapshot()
        clock.advance(21_599)
        let hit = try await provider.latestSnapshot()
        #expect(hit == first)
        #expect(await request.callCount() == 1)
        clock.advance(1)
        let refreshed = try await provider.latestSnapshot()
        #expect(refreshed.fetchedAt == first.fetchedAt.addingTimeInterval(21_600))
        #expect(refreshed.providerDate == first.providerDate)
        #expect(await request.callCount() == 2)
    }

    @Test("Cancelling the initiating waiter leaves the joined caller and transport alive")
    func cancelInitiator() async throws {
        let transport = ControlledTransport()
        let cache = MemoryRateCache()
        let provider = OpenExchangeRateProvider(cache: cache, now: { .distantFuture }) { _ in
            let response = await transport.send()
            try Task.checkCancellation()
            return response
        }
        let first = Task { try await provider.latestSnapshot() }
        await transport.waitForRequest(1)
        let second = await joinedWaiter(provider)
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        await transport.respond(1, with: try successResponse())
        let result = try await second.value
        #expect(result.freshness == .fresh)
        #expect(await transport.count == 1)
        #expect(await cache.writes == [result.exchangeRates])
    }

    @Test("All waiters leave; a late response cannot replace a successor even with a later source date")
    func abandonedResponse() async throws {
        let transport = ControlledTransport()
        let cache = MemoryRateCache()
        let clock = Clock()
        let provider = OpenExchangeRateProvider(cache: cache, now: { clock.read() }) { _ in
            await transport.send()
        }
        let first = Task { try await provider.latestSnapshot() }
        await transport.waitForRequest(1)
        let second = await joinedWaiter(provider)
        first.cancel()
        second.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        await #expect(throws: CancellationError.self) { try await second.value }

        let next = Task { try await provider.latestSnapshot() }
        await transport.waitForRequest(2)
        await transport.respond(2, with: try successResponse())
        let accepted = try await next.value
        #expect(accepted.rates["RUB"] == 90)

        // The obsolete request reads the clock after decoding, on the provider actor.
        // Wait for that read, then cross the actor before inspecting both caches.
        let (reads, observed) = AsyncStream<Void>.makeStream()
        clock.observeNextRead(observed)
        await transport.respond(1, with: try successResponse(date: "Wed, 15 Jul 2026 00:00:00 +0000", rub: 110))
        var iterator = reads.makeAsyncIterator()
        _ = await iterator.next()
        await Self.barrier(provider)
        let memory = try await provider.latestSnapshot()
        #expect(memory == accepted)
        let published = await provider.revisions?.current
        #expect(published?.snapshot == accepted)
        #expect(await cache.load() == accepted.exchangeRates)
        #expect(await cache.writes == [accepted.exchangeRates])
        #expect(await transport.count == 2)
        let cancelled = await transport.cancelledRequests
        #expect(cancelled == Set([1]))
    }

    @Test("Older or unverified network date cannot renew a verified quote", arguments: [
        "Mon, 13 Jul 2026 00:00:00 +0000", "unknown"
    ])
    func rejectObsoleteQuotation(date: String) async throws {
        let clock = Clock()
        let cache = MemoryRateCache()
        let request = RequestStub(outcomes: [
            .response(try successResponse()),
            .response(try successResponse(date: date, rub: 11)),
            .response(try successResponse(date: "Wed, 15 Jul 2026 00:00:00 +0000", rub: 99))
        ])
        let provider = OpenExchangeRateProvider(cache: cache, now: { clock.read() }) { url in
            try await request.perform(url: url)
        }
        let original = try await provider.latestSnapshot()
        clock.advance(21_600)
        let fallback = try await provider.latestSnapshot()
        #expect(fallback.exchangeRates == original.exchangeRates)
        #expect(fallback.freshness == .stale(age: 21_600))
        #expect(await cache.writes == [original.exchangeRates])
        let recovered = try await provider.latestSnapshot()
        #expect(recovered.providerDate > original.providerDate)
        #expect(recovered.rates["RUB"] == 99)
        #expect(await cache.load() == recovered.exchangeRates)
    }

    @Test("Legacy synthesized date does not block a verified quotation predating the fetch")
    func legacyCache() async throws {
        let clock = Clock()
        let fetched = clock.read().addingTimeInterval(-21_600)
        let legacy = ExchangeRates(base: "USD", date: fetched, rates: ["RUB": 80], fetchedAt: fetched)
        let cache = MemoryRateCache(stored: legacy)
        let request = RequestStub(outcomes: [.response(try successResponse())])
        let provider = OpenExchangeRateProvider(cache: cache, now: { clock.read() }) { url in
            try await request.perform(url: url)
        }
        let result = try await provider.latestSnapshot()
        #expect(result.providerDate < fetched)
        #expect(result.rates["RUB"] == 90)
        #expect(await cache.load() == result.exchangeRates)
    }

    @Test("Transport cancellation propagates despite stale cache, then the next request succeeds")
    func cancelledTransport() async throws {
        let clock = Clock()
        let cache = MemoryRateCache(stored: rates(fetchedAt: clock.read().addingTimeInterval(-28_800)))
        let request = RequestStub(outcomes: [.cancelled, .response(try successResponse())])
        let provider = OpenExchangeRateProvider(cache: cache, now: { clock.read() }) { url in
            try await request.perform(url: url)
        }
        await #expect(throws: CancellationError.self) { try await provider.latestSnapshot() }
        #expect(await cache.writes == [])
        let cancelledRevision = await provider.revisions?.current
        #expect(cancelledRevision == nil)
        let recovered = try await provider.latestSnapshot()
        #expect(recovered.freshness == .fresh)
        #expect(await request.callCount() == 2)
    }

    @Test("A failed cold request releases ownership for a subsequent success")
    func recoverFromUnavailable() async throws {
        let request = RequestStub(outcomes: [.failure, .response(try successResponse())])
        let provider = OpenExchangeRateProvider(cache: MemoryRateCache(), now: { .distantFuture }) { url in
            try await request.perform(url: url)
        }
        await #expect(throws: ExchangeRateError.unavailable) { try await provider.latestSnapshot() }
        let recovered = try await provider.latestSnapshot()
        #expect(recovered.freshness == .fresh)
        #expect(await request.callCount() == 2)
    }

    @Test("Three refreshes persist in order after cancellation during the first two writes")
    func suspendedSave() async throws {
        let clock = Clock()
        let cache = MemoryRateCache()
        let request = RequestStub(outcomes: [
            .response(try successResponse()),
            .response(try successResponse(date: "Wed, 15 Jul 2026 00:00:00 +0000", rub: 99)),
            .response(try successResponse(date: "Thu, 16 Jul 2026 00:00:00 +0000", rub: 105))
        ])
        let provider = OpenExchangeRateProvider(cache: cache, now: { clock.read() }) { url in
            try await request.perform(url: url)
        }
        let (started, signal) = AsyncStream<Void>.makeStream()
        await cache.pauseNextSave(signal)
        let first = Task { try await provider.latestSnapshot() }
        var events = started.makeAsyncIterator()
        _ = await events.next()
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        clock.advance(21_600)
        await cache.pauseNextSave(signal)
        let second = await joinedWaiter(provider)
        #expect(await request.callCount() == 1)
        await cache.resumeSave()
        _ = await events.next()
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
        clock.advance(21_600)
        let third = await joinedWaiter(provider)
        #expect(await request.callCount() == 2)
        let persisted = await cache.load()
        #expect(persisted?.rates["RUB"] == 90)
        await cache.resumeSave()
        let latest = try await third.value
        #expect(latest.rates["RUB"] == 105)
        let writes = await cache.writes
        let amounts = writes.compactMap { $0.rates["RUB"] }
        #expect(amounts == [90, 99, 105])
        #expect(await cache.load() == latest.exchangeRates)
        let memory = try await provider.latestSnapshot()
        #expect(memory == latest)
        #expect(await request.callCount() == 3)
    }

    @Test("An unknown publication date cannot produce a fresh quotation on a cold miss")
    func invalidDateWithoutCache() async throws {
        let cache = MemoryRateCache()
        let request = RequestStub(outcomes: [.response(try successResponse(date: "invalid"))])
        let provider = OpenExchangeRateProvider(cache: cache, now: { .distantFuture }) { url in
            try await request.perform(url: url)
        }
        await #expect(throws: ExchangeRateError.unavailable) { try await provider.latestSnapshot() }
        #expect(await cache.load() == nil)
        #expect(await cache.writes == [])
    }

    @Test("The persistent cache distinguishes legacy fallback dates from verified equal timestamps")
    func persistentSourceProvenance() async throws {
        let suite = "test.fxProvider.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let date = Date(timeIntervalSince1970: 1_783_987_200)
        let oldJSON = """
        {"base":"USD","date":\(date.timeIntervalSinceReferenceDate),
         "rates":{"RUB":80},"fetchedAt":\(date.timeIntervalSinceReferenceDate)}
        """
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(Data(oldJSON.utf8), forKey: "soren.exchangeRates")
        let cache = UserDefaultsExchangeRateCache(defaults: defaults)
        let legacy = try #require(await cache.loadEntry())
        #expect(legacy.rates.date == date)
        #expect(legacy.rates.rates["RUB"] == 80)
        #expect(legacy.sourceDate == nil)
        let reader = OpenExchangeRateProvider(cache: cache, now: { date.addingTimeInterval(60) }) { _ in
            throw ExchangeRateError.unavailable
        }
        let unknown = try await reader.latestSnapshot()
        #expect(unknown.verifiedProviderDate == nil)
        #expect(SpendAggregationRateMetadata(snapshot: unknown).providerDate == nil)
        #expect(unknown.fetchedAt == date)
        #expect(unknown.freshness == .fresh)
        let replay = try await reader.latestSnapshot()
        #expect(replay == unknown)

        let verified = ExchangeRates(base: "USD", date: date, rates: ["RUB": 90], fetchedAt: date)
        await cache.save(verified)
        let reopened = UserDefaultsExchangeRateCache(defaults: try #require(UserDefaults(suiteName: suite)))
        let request = RequestStub(outcomes: [
            .response(try successResponse(date: "Mon, 13 Jul 2026 00:00:00 +0000", rub: 70))
        ])
        let provider = OpenExchangeRateProvider(cache: reopened, now: { date.addingTimeInterval(21_600) }) { url in
            try await request.perform(url: url)
        }
        let fallback = try await provider.latestSnapshot()
        #expect(fallback.exchangeRates == verified)
        #expect(SpendAggregationRateMetadata(snapshot: fallback).providerDate == date)
        #expect(fallback.freshness == .stale(age: 21_600))
        #expect(await reopened.load() == verified)
        #expect(await request.callCount() == 1)
    }
}
