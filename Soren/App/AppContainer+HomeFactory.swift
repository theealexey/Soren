import Foundation

// MARK: - AppContainer + Home Factory

extension AppContainer {
    func makeHomeViewModel() -> HomeViewModel {
        let repositoryBridge = HomeRecurringItemRepositoryBridge(
            base: repositories.recurringItems
        )
        let planUseCase = CurrentMonthSubscriptionPlanUseCase(repository: repositoryBridge)
        let insightUseCase = OverviewInsightUseCase(repository: repositoryBridge)

        let planCalculation: CurrentMonthSnapshotCalculation = {
            today,
            calendar,
            reportingCurrencyCode,
            exchangeRateSnapshot in
            try await planUseCase.executeSnapshot(
                today: today,
                calendar: calendar,
                reportingCurrencyCode: reportingCurrencyCode,
                exchangeRateSnapshot: exchangeRateSnapshot
            )
        }
        let insightCalculation: OverviewInsightCalculation = {
            today,
            calendar,
            reportingCurrencyCode,
            exchangeRateSnapshot in
            try await insightUseCase.execute(
                today: today,
                calendar: calendar,
                reportingCurrencyCode: reportingCurrencyCode,
                exchangeRateSnapshot: exchangeRateSnapshot
            )
        }

        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        let now: @Sendable () -> Date = {
            DebugHomeScenario.homeDate(in: arguments, runtimeInstant: .now)
        }
        var productionCalendar = Calendar(identifier: .gregorian)
        productionCalendar.timeZone = .autoupdatingCurrent
        let calendar = DebugHomeScenario.homeCalendar(in: arguments, runtimeCalendar: productionCalendar)
        #else
        let now: @Sendable () -> Date = { .now }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        #endif

        return HomeViewModel(
            getUpcomingCharges: GetUpcomingCharges(repository: repositories.recurringItems),
            preferences: preferences,
            exchangeRateProvider: exchangeRateProvider,
            calculateCurrentMonth: planCalculation,
            calculateOverviewInsight: insightCalculation,
            now: now,
            calendar: calendar,
            timeZone: { [timeZone = calendar.timeZone] in timeZone }
        )
    }
}

/// Bridges the composition root's repository existential into the generic,
/// Sendable Domain use cases without changing the repository contract.
@MainActor
private final class HomeRecurringItemRepositoryBridge: RecurringItemRepository {
    private let base: any RecurringItemRepository

    init(base: any RecurringItemRepository) {
        self.base = base
    }

    func fetchAll() throws -> [RecurringItem] { try base.fetchAll() }
    func fetchActive() throws -> [RecurringItem] { try base.fetchActive() }

    func fetchUpcoming(within days: Int, from date: Date) throws -> [RecurringItem] {
        try base.fetchUpcoming(within: days, from: date)
    }

    func fetchByCategory(_ category: ItemCategory) throws -> [RecurringItem] {
        try base.fetchByCategory(category)
    }

    func fetch(id: UUID) throws -> RecurringItem? { try base.fetch(id: id) }
    func save(_ item: RecurringItem) throws { try base.save(item) }
    func update(_ item: RecurringItem) throws { try base.update(item) }
    func delete(id: UUID) throws { try base.delete(id: id) }
    func saveAll(_ items: [RecurringItem]) throws { try base.saveAll(items) }
    func deleteAll() throws { try base.deleteAll() }
}

#if DEBUG
/// Coherent, in-memory runtime scenarios. AppState installs the complete item
/// set through the normal repository boundary before Home is constructed.
enum DebugHomeScenario: String, Sendable {
    case annualScale
    case attention
    case denseWeek
    case emptyUpcoming
    case partialRemaining
    case subscriptions
    case calendarLayout
    case calendarStress

    static func requested(in arguments: [String]) -> Self? {
        if arguments.contains("--home-scenario-annual") { return .annualScale }
        if arguments.contains("--home-scenario-attention") { return .attention }
        if arguments.contains("--home-scenario-dense-week") { return .denseWeek }
        if arguments.contains("--home-scenario-empty") { return .emptyUpcoming }
        if arguments.contains("--home-scenario-partial-remaining") { return .partialRemaining }
        if arguments.contains("--calendar-stress-scenario") { return .calendarStress }
        if arguments.contains("--calendar-layout-scenario") { return .calendarLayout }
        if arguments.contains("--subscriptions-scenario") { return .subscriptions }
        return nil
    }

    /// Only the subscriptions QA opt-in shares the live clock used by the other tabs.
    private static func homeClockScenario(in arguments: [String]) -> Self? {
        let scenario = requested(in: arguments)
        if scenario == .calendarLayout || scenario == .calendarStress { return nil }
        if scenario == .subscriptions, arguments.contains("--qa05-live-clock") { return nil }
        return scenario
    }

    static func homeDate(in arguments: [String], runtimeInstant: Date) -> Date {
        homeClockScenario(in: arguments)?.referenceDate ?? runtimeInstant
    }

    static func homeCalendar(in arguments: [String], runtimeCalendar: Calendar) -> Calendar {
        homeClockScenario(in: arguments)?.calendar ?? runtimeCalendar
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "ru_RU")
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow") ?? .gmt
        return calendar
    }

    var referenceDate: Date {
        calendar.date(from: DateComponents(
            year: 2026,
            month: 8,
            day: 13,
            hour: 12
        )) ?? Date(timeIntervalSince1970: 1_786_610_400)
    }

    var items: [RecurringItem] {
        switch self {
        case .annualScale:
            return [
                item(
                    id: 1,
                    title: "Spotify Индивидуальный",
                    providerID: "spotify",
                    providerName: "Spotify",
                    category: .music,
                    amount: 199,
                    day: 15
                ),
                item(
                    id: 2,
                    title: "YouTube Premium Индивидуальный",
                    providerID: "youtube_premium",
                    providerName: "YouTube Premium",
                    category: .video,
                    amount: 299,
                    day: 21
                ),
                item(
                    id: 3,
                    title: "iCloud+ 200 ГБ",
                    providerID: "icloud",
                    providerName: "iCloud+",
                    category: .cloud,
                    amount: 299,
                    day: 28
                ),
            ]

        case .attention:
            return [
                item(
                    id: 11,
                    title: "Apple Music",
                    providerID: "apple_music",
                    providerName: "Apple Music",
                    category: .music,
                    amount: 169,
                    day: 16,
                    status: .trial,
                    trialEndDay: 16
                ),
                item(
                    id: 12,
                    title: "YouTube Premium Индивидуальный",
                    providerID: "youtube_premium",
                    providerName: "YouTube Premium",
                    category: .video,
                    amount: 299,
                    day: 21
                ),
                item(
                    id: 13,
                    title: "iCloud+ 200 ГБ",
                    providerID: "icloud",
                    providerName: "iCloud+",
                    category: .cloud,
                    amount: 299,
                    day: 28
                ),
            ]

        case .denseWeek:
            return [
                item(
                    id: 21,
                    title: "Spotify Индивидуальный",
                    providerID: "spotify",
                    providerName: "Spotify",
                    category: .music,
                    amount: 199,
                    day: 15
                ),
                item(
                    id: 22,
                    title: "YouTube Premium Индивидуальный",
                    providerID: "youtube_premium",
                    providerName: "YouTube Premium",
                    category: .video,
                    amount: 299,
                    day: 18
                ),
                item(
                    id: 23,
                    title: "iCloud+ 200 ГБ",
                    providerID: "icloud",
                    providerName: "iCloud+",
                    category: .cloud,
                    amount: 299,
                    day: 20
                ),
            ]

        case .emptyUpcoming:
            return []

        case .partialRemaining:
            return [
                item(
                    id: 31,
                    title: "Spotify Индивидуальный",
                    providerID: "spotify",
                    providerName: "Spotify",
                    category: .music,
                    amount: 199,
                    day: 11
                ),
                item(
                    id: 32,
                    title: "YouTube Premium Индивидуальный",
                    providerID: "youtube_premium",
                    providerName: "YouTube Premium",
                    category: .video,
                    amount: 299,
                    day: 21
                ),
                item(
                    id: 33,
                    title: "iCloud+ 200 ГБ",
                    providerID: "icloud",
                    providerName: "iCloud+",
                    category: .cloud,
                    amount: 299,
                    day: 28
                ),
            ]

        case .calendarLayout:
            return calendarLayoutItems(stress: false)

        case .calendarStress:
            return calendarLayoutItems(stress: true)

        case .subscriptions:
            return [
                item(
                    id: 41,
                    title: "Spotify",
                    providerID: "spotify",
                    providerName: "Spotify",
                    category: .music,
                    amount: 199,
                    month: 9,
                    day: 11
                ),
                item(
                    id: 42,
                    title: "YouTube Premium",
                    providerID: "youtube_premium",
                    providerName: "YouTube Premium",
                    category: .video,
                    amount: 299,
                    month: 9,
                    day: 14
                ),
                item(
                    id: 43,
                    title: "iCloud+",
                    providerID: "icloud",
                    providerName: "iCloud+",
                    category: .cloud,
                    amount: 599,
                    month: 9,
                    day: 18
                ),
                item(
                    id: 44,
                    title: "Adobe Creative Cloud",
                    providerID: "adobe_cc",
                    providerName: "Adobe Creative Cloud",
                    category: .productivity,
                    amount: 4_599,
                    month: 9,
                    day: 19
                ),
                item(
                    id: 45,
                    title: "Яндекс Плюс",
                    providerID: "yandex_plus",
                    providerName: "Яндекс Плюс",
                    category: .shopping,
                    amount: 399,
                    month: 9,
                    day: 20,
                    status: .paused
                ),
                item(
                    id: 46,
                    title: "GitHub Copilot",
                    providerID: "github_copilot",
                    providerName: "GitHub Copilot",
                    category: .productivity,
                    amount: 10,
                    currencyCode: "USD",
                    month: 9,
                    day: 21
                ),
                item(
                    id: 47,
                    title: "1Password Families",
                    providerID: "1password",
                    providerName: "1Password",
                    category: .productivity,
                    amount: Decimal(string: "59.88") ?? .zero,
                    currencyCode: "USD",
                    billingCycle: .annual,
                    month: 9,
                    day: 24
                ),
                item(
                    id: 48,
                    title: "Microsoft 365 Family — расширенный семейный план",
                    providerID: "microsoft_365",
                    providerName: "Microsoft 365",
                    category: .productivity,
                    amount: 1_199,
                    month: 9,
                    day: 27
                ),
                item(
                    id: 49,
                    title: "Apple Music",
                    providerID: "apple_music",
                    providerName: "Apple Music",
                    category: .music,
                    amount: 169,
                    month: 9,
                    day: 29,
                    status: .trial,
                    trialEndDay: 29
                ),
                item(
                    id: 50,
                    title: "Netflix",
                    providerID: "netflix",
                    providerName: "Netflix",
                    category: .video,
                    amount: 999,
                    month: 10,
                    day: 3,
                    status: .archived
                ),
            ]
        }
    }

    private func calendarLayoutItems(stress: Bool) -> [RecurringItem] {
        let calendar = Calendar.current
        let now = Date()
        let russian = PresentationLocale.current.language.languageCode?.identifier == "ru"
        // Visual review uses one or two planned charges per day. Extreme counts
        // require the separate Calendar-only entry argument.
        let counts = stress ? [1, 2, 3, 5, 12, 102, 1002] : [1, 2, 0, 1, 0, 2, 1]
        return counts.enumerated().flatMap { offset, count -> [RecurringItem] in
            guard count > 0, let instant = calendar.date(byAdding: .day, value: offset, to: now),
                  let day = try? BillingCivilDay.civilDate(containing: instant, in: calendar.timeZone),
                  let canonical = try? BillingCivilDay.canonicalDate(for: day) else { return [] }
            return (0..<count).map { index in
                let spotify = (index + offset).isMultiple(of: 2)
                let provider = spotify ? "Spotify" : "YouTube Premium"
                let longTitle = russian ? "Альбомы и семейная подписка с пользовательским названием" :
                    "A family subscription with a very long user-provided name"
                let title = stress ? (index == 0 ? longTitle : "DS-02B QA \(offset + 1)-\(index)") : provider
                let amount: Decimal = stress && index == 0 ? 123_456_789 : (spotify ? 199 : 299)
                return RecurringItem(
                    title: title,
                    providerID: spotify ? "spotify" : "youtube_premium",
                    providerName: provider,
                    category: spotify ? .music : .video,
                    amount: amount,
                    startDate: canonical, nextChargeDate: canonical, autoRenew: !stress,
                    endDate: stress ? canonical : nil, chargeReminder: .never
                )
            }
        }
    }

    private func item(
        id: UInt8,
        title: String,
        providerID: String,
        providerName: String,
        category: ItemCategory,
        amount: Decimal,
        currencyCode: String = "RUB",
        billingCycle: BillingCycle = .monthly,
        month: Int = 8,
        day: Int,
        status: ItemStatus = .active,
        trialEndDay: Int? = nil
    ) -> RecurringItem {
        let chargeDate = date(month: month, day: day)
        let trialEndDate = trialEndDay.map { date(month: month, day: $0) }
        let startDate = BillingCivilDay.calendar.date(byAdding: .month, value: -4, to: chargeDate) ?? chargeDate

        return RecurringItem(
            id: Self.id(id),
            title: title,
            providerID: providerID,
            providerName: providerName,
            category: category,
            amount: amount,
            currencyCode: currencyCode,
            billingCycle: billingCycle,
            startDate: startDate,
            nextChargeDate: chargeDate,
            trialEndDate: trialEndDate,
            status: status,
            tags: ["runtime-scenario"],
            archivedAt: status == .archived ? referenceDate : nil
        )
    }

    private func date(month: Int = 8, day: Int) -> Date {
        BillingCivilDay.calendar.date(from: DateComponents(
            year: 2026,
            month: month,
            day: day
        )) ?? referenceDate
    }

    private static func id(_ value: UInt8) -> UUID {
        UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, value))
    }
}
#endif
