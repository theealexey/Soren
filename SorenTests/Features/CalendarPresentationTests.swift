import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Soren

@MainActor
struct CalendarPresentationTests {
    private final class Repository: RecurringItemRepository {
        var items: [RecurringItem]
        init(_ items: [RecurringItem]) { self.items = items }
        func fetchAll() throws -> [RecurringItem] { items }
        func fetchActive() throws -> [RecurringItem] { items }
        func fetchUpcoming(within days: Int, from date: Date) throws -> [RecurringItem] { [] }
        func fetchByCategory(_ category: ItemCategory) throws -> [RecurringItem] { [] }
        func fetch(id: UUID) throws -> RecurringItem? { nil }
        func save(_ item: RecurringItem) throws {}
        func update(_ item: RecurringItem) throws {}
        func delete(id: UUID) throws {}
        func saveAll(_ items: [RecurringItem]) throws {}
        func deleteAll() throws {}
    }

    private struct Rates: ExchangeRateProvider {
        func latestSnapshot() async throws -> ExchangeRateSnapshot { throw CancellationError() }
    }

    private func day(_ number: Int = 15) throws -> CivilDate {
        try CivilDate(year: 2026, month: 8, day: number)
    }

    private func date(_ number: Int = 15) throws -> Date {
        try BillingCivilDay.canonicalDate(for: day(number))
    }

    private func item(cycle: BillingCycle = .monthly) throws -> RecurringItem {
        RecurringItem(title: "Calendar QA", amount: 124, currencyCode: "RUB", billingCycle: cycle,
                      startDate: try date(1), nextChargeDate: try date())
    }

    private func event(trial: Bool = false) throws -> CalendarScheduleOccurrence {
        let item = try item()
        let event: RecurringScheduleEvent = trial
            ? .trialEnd(itemID: item.id, date: try date())
            : .scheduledCharge(itemID: item.id, date: try date(), money: try Money(amount: 124, currencyCode: "RUB"))
        return CalendarScheduleOccurrence(item: item, event: event, day: try day())
    }

    private func model(_ items: [RecurringItem]) throws -> CalendarViewModel {
        let now = try date()
        let defaults = try #require(UserDefaults(suiteName: "CalendarPresentationTests.\(UUID().uuidString)"))
        return CalendarViewModel(repository: Repository(items), preferences: UserPreferencesRepository(defaults: defaults),
                                 exchangeRateProvider: Rates(), now: { now }, calendar: BillingCivilDay.calendar)
    }

    @Test(arguments: [1, 1002])
    func standardWeekRowUsesCompactGeometry(_ count: Int) throws {
        let occurrence = try event()
        let occurrences = Array(repeating: occurrence, count: count)
        let presentation = CalendarDayPresentation(
            day: CalendarDay(date: try date(), isCurrentMonth: true, isToday: true),
            isSelected: true, occurrences: occurrences
        )
        let cell = CalendarDayCell(presentation: presentation, calendar: BillingCivilDay.calendar,
                                   columnWidth: 48, numberSize: 15, select: {})
        let host = UIHostingController(rootView: cell.environment(\.dynamicTypeSize, .large))
        let size = host.sizeThatFits(in: CGSize(width: 48, height: 100))
        #expect(abs(size.height - 54) < 0.5)
        #expect(size.width >= 44)
        #expect(presentation.occurrences == occurrences)
        #expect(presentation.scheduledChargeCount == count)
        #expect(presentation.day.date == (try date()))
        #expect(CalendarScrollBudget.fits(availableHeight: 500, contextHeight: 100 + 5 * size.height,
                                         headingHeight: 20, ordinaryRowHeight: 56))
    }

    @Test func monthGridReturnsToStandardHeightAfterAccessibilityScaling() throws {
        let vm = try model([item()])
        vm.load(forceReload: true)
        vm.nextMonth() // September 2026 occupies five weeks.
        let days = vm.daysInGrid
        let selection = vm.selectedDate
        let month = vm.displayedMonth
        #expect(days.count == 35)
        let grid = CalendarMonthGrid(days: days) { day in
            let selected = vm.presentationCalendar.isDate(day.date, inSameDayAs: selection)
            let presentation = CalendarDayPresentation(day: day, isSelected: selected,
                                                       occurrences: vm.occurrencesByDate[day.date] ?? [])
            return CalendarDayCell(presentation: presentation, calendar: vm.presentationCalendar,
                                   columnWidth: 48, numberSize: 15, select: {})
        }
        let host = UIHostingController(rootView: grid.dynamicTypeSize(.large))
        let proposal = CGSize(width: 336, height: 900)
        func measure(_ size: DynamicTypeSize) -> CGFloat {
            host.rootView = grid.dynamicTypeSize(size)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            return host.sizeThatFits(in: proposal).height
        }
        let standard = measure(.large)
        #expect(abs(standard - 270) < 0.5)
        for _ in 0..<2 {
            let expanded = measure(.accessibility2)
            #expect(expanded > standard)
            let restored = measure(.large)
            #expect(abs(restored - standard) < 0.5)
            #expect(CalendarScrollBudget.fits(availableHeight: 570, contextHeight: 114 + restored,
                                              headingHeight: 21, ordinaryRowHeight: 56))
        }
        #expect(vm.daysInGrid == days)
        #expect(vm.selectedDate == selection)
        #expect(vm.displayedMonth == month)
    }

    @Test func ordinaryAgendaRowUsesCompactGeometry() throws {
        let occurrence = try event()
        let agenda = CalendarAgendaView(occurrences: [occurrence], availableWidth: 335, openItem: { _ in })
        let host = UIHostingController(rootView: agenda.environment(\.dynamicTypeSize, .large))
        let size = host.sizeThatFits(in: CGSize(width: 335, height: 300))
        #expect(abs(size.height - 56) < 1)
    }

    @Test func independentAgendaRequiresTheWholeMinimumBudget() {
        #expect(!CalendarScrollBudget.fits(availableHeight: 527, contextHeight: 400,
                                          headingHeight: 20, ordinaryRowHeight: 56))
        #expect(CalendarScrollBudget.fits(availableHeight: 528, contextHeight: 400,
                                         headingHeight: 20, ordinaryRowHeight: 56))
        #expect(CalendarScrollBudget.fits(availableHeight: 600, contextHeight: 400,
                                         headingHeight: 20, ordinaryRowHeight: 56))
        #expect(!CalendarScrollBudget.fits(availableHeight: 600, contextHeight: nil,
                                          headingHeight: 20, ordinaryRowHeight: 56))
        #expect(!CalendarScrollBudget.fits(availableHeight: 600, contextHeight: 400,
                                          headingHeight: nil, ordinaryRowHeight: 56))
    }

    @Test(arguments: [4, 5, 6])
    func independentAgendaBudgetUsesActualWeekCount(_ weeks: Int) {
        // A 100pt natural header/summary plus the measured week rows.
        let contextHeight = 100 + CGFloat(weeks) * 54
        #expect(CalendarScrollBudget.fits(availableHeight: 520, contextHeight: contextHeight,
                                         headingHeight: 20, ordinaryRowHeight: 56) == (weeks < 6))
    }

    @Test func independentAgendaBudgetIncludesScaledTextAndDiagnostics() {
        #expect(CalendarScrollBudget.fits(availableHeight: 550, contextHeight: 400,
                                         headingHeight: 20, ordinaryRowHeight: 56))
        #expect(!CalendarScrollBudget.fits(availableHeight: 550, contextHeight: 435,
                                          headingHeight: 20, ordinaryRowHeight: 56))
        #expect(!CalendarScrollBudget.fits(availableHeight: 580, contextHeight: 400,
                                          headingHeight: 40, ordinaryRowHeight: 120))
        #expect(CalendarScrollBudget.fits(availableHeight: 598, contextHeight: 400,
                                         headingHeight: 40, ordinaryRowHeight: 120))
    }

    @Test(arguments: [1, 2, 3, 4, 5])
    func marksCompressOnlyVisualOverflow(_ count: Int) throws {
        let occurrence = try event()
        let all = Array(repeating: occurrence, count: count) // Same provider/item must not be deduplicated.
        let presentation = CalendarDayPresentation(
            day: CalendarDay(date: try date(), isCurrentMonth: true, isToday: false),
            isSelected: true, occurrences: all
        )
        #expect(presentation.markerOptions.first == .marks(min(count, 2), remainder: max(0, count - 2)))
        #expect(presentation.occurrences == all)
        #expect(presentation.scheduledChargeCount == count)
    }

    @Test func markerCandidatesKeepExactRemaindersBeforeCompactLowerBounds() {
        #expect(CalendarMarkerOption.preferredOptions(count: 0).isEmpty)
        #expect(CalendarMarkerOption.preferredOptions(count: 1) == [.marks(1, remainder: 0), .exactTotal(1), .activity])
        #expect(CalendarMarkerOption.preferredOptions(count: 12) == [
            .marks(2, remainder: 10), .marks(1, remainder: 11), .exactTotal(12), .over(9), .activity,
        ])
        #expect(CalendarMarkerOption.preferredOptions(count: 1002) == [
            .marks(2, remainder: 1000), .marks(1, remainder: 1001), .exactTotal(1002),
            .over(999), .over(99), .over(9), .activity,
        ])
        #expect(CalendarMarkerOption.marks(1, remainder: 101).counter == "+101")
        #expect(CalendarMarkerOption.exactTotal(1002).counter == "1002")
        #expect(CalendarMarkerOption.over(999).counter == "999+")
        #expect(!CalendarMarkerOption.preferredOptions(count: 999).contains(.over(999)))
    }

    #if DEBUG
    @Test func calendarFixtureRequiresSeparateOptInForExtremeCounts() throws {
        let visual = try #require(DebugHomeScenario.requested(in: ["--calendar-layout-scenario"]))
        let stress = try #require(DebugHomeScenario.requested(in: ["--calendar-stress-scenario"]))
        #expect(visual == .calendarLayout)
        #expect(stress == .calendarStress)
        #expect(DebugHomeScenario.requested(in: ["--calendar-start"]) == nil)
        let visualCounts = Dictionary(grouping: visual.items, by: \.nextChargeDate).values.map(\.count)
        let stressCounts = Dictionary(grouping: stress.items, by: \.nextChargeDate).values.map(\.count)
        #expect(visualCounts.sorted() == [1, 1, 1, 2, 2])
        #expect(stressCounts.sorted() == [1, 2, 3, 5, 12, 102, 1002])
    }
    #endif

    @Test(arguments: [320.0, 375.0, 402.0])
    func sevenColumnsRespectIndependentTapWidths(_ width: CGFloat) {
        let inset = CalendarPresentation.gridInset(availableWidth: width)
        #expect((width - 2 * inset) / 7 >= 44)
        #expect(inset <= 20)
        if width == 320 { #expect(inset == 6) }
    }

    @Test func pillUsesEqualSlotsUntilTheLongestLabelNeedsMoreSpace() throws {
        let minimums: [CGFloat] = [55, 79, 53, 54]
        #expect(FloatingPillLayout.widths(for: minimums, available: 344) == [86, 86, 86, 86])
        let compact = try #require(FloatingPillLayout.widths(for: minimums, available: 286))
        #expect(compact.reduce(0, +) == 286)
        #expect(zip(compact, minimums).allSatisfy { $0.0 >= $0.1 })
        #expect(compact[1] > compact[0])
        // The layout receives the screen width after the 8 pt outer and 6 pt inner insets.
        #expect(FloatingPillLayout.contentWidth(available: 292, minimumWidth: 247) == 292)
        #expect(FloatingPillLayout.contentWidth(available: 347, minimumWidth: 247) == 323)
        #expect(FloatingPillLayout.contentWidth(available: 374, minimumWidth: 247) == 350)
    }

    @Test func pillReclaimsOptionalInsetsBeforeRejectingAnInsufficientBudget() {
        let minimums: [CGFloat] = [65, 110, 75, 71]
        let gap = 3 * Spacing.xxxs
        let natural = minimums.reduce(0, +) + gap
        let width = FloatingPillLayout.contentWidth(available: 347, minimumWidth: natural)
        #expect(width == natural)
        #expect(FloatingPillLayout.widths(for: minimums, available: width - gap) == minimums)
        let insufficient = FloatingPillLayout.contentWidth(available: 326, minimumWidth: natural)
        #expect(insufficient == 326)
        #expect(FloatingPillLayout.widths(for: minimums, available: insufficient - gap) == nil)
    }

    @Test(arguments: [
        ["Обзор", "Подписки", "Календарь", "Аналитика"],
        ["Overview", "Subscriptions", "Calendar", "Analytics"],
    ], [320.0, 375.0, 402.0])
    func fourNativePillLabelsFitWithIndependentTargets(_ labels: [String], _ screenWidth: CGFloat) throws {
        let font = UIFont.systemFont(ofSize: 11, weight: .medium)
        let minimums = labels.map { max(44, CalendarTextFit.width(of: $0, font: font) + 2 * Spacing.xxxs) }
        let gaps = 3 * Spacing.xxxs
        let natural = minimums.reduce(0, +) + gaps
        let outerBudget = screenWidth - 2 * Spacing.xs - 12
        let width = FloatingPillLayout.contentWidth(available: outerBudget, minimumWidth: natural)
        let widths = try #require(FloatingPillLayout.widths(for: minimums, available: width - gaps))
        #expect(widths.count == 4)
        #expect(widths.reduce(0, +) + gaps <= width + 0.001)
        #expect(zip(widths, minimums).allSatisfy { $0.0 >= $0.1 })
    }

    @Test(arguments: [
        UIContentSizeCategory.extraSmall, .small, .medium, .large, .extraLarge,
        .extraExtraLarge, .extraExtraExtraLarge, .accessibilityMedium, .accessibilityLarge,
        .accessibilityExtraLarge, .accessibilityExtraExtraLarge, .accessibilityExtraExtraExtraLarge,
    ], ["ru_RU", "en_US"])
    func gridAndStressAmountFitEveryTextCategory(_ category: UIContentSizeCategory, _ identifier: String) throws {
        let locale = Locale(identifier: identifier)
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let column: CGFloat = 44

        for (labels, metrics, standard, weight) in [
            (CalendarTextFit.dayLabels(locale: locale), UIFontMetrics(forTextStyle: .caption1), 15.0, UIFont.Weight.semibold),
            (calendar.veryShortStandaloneWeekdaySymbols, UIFontMetrics(forTextStyle: .caption2), 11.0, UIFont.Weight.medium),
        ] {
            let requested = metrics.scaledValue(for: standard, compatibleWith: traits)
            let size = category.isAccessibilityCategory
                ? CalendarTextFit.gridSize(requested: requested, labels: labels, weight: weight, column: column)
                : requested
            let font = UIFont.systemFont(ofSize: size, weight: weight)
            #expect(labels.allSatisfy { CalendarTextFit.width(of: $0, font: font) <= column - 4 })
        }

        let amount = identifier == "ru_RU" ? "123\u{00a0}456\u{00a0}789\u{00a0}₽" : "RUB\u{00a0}123,456,789"
        let requestedSize = UIFontMetrics(forTextStyle: .headline).scaledValue(for: 16, compatibleWith: traits)
        let width: CGFloat = 375 - 2 * Spacing.lg - 28
        let size = try #require(CalendarTextFit.amountSize(for: amount, requested: requestedSize, standard: 16, width: width))
        #expect(size >= min(16, requestedSize))
        #expect(size <= requestedSize)
        #expect(CalendarTextFit.width(of: amount, font: .monospacedDigitSystemFont(ofSize: size, weight: .semibold)) <= width)
        #expect(CalendarTextFit.amountSize(for: amount, requested: requestedSize, standard: 16, width: 1) == nil)
    }

    @Test(arguments: [true, false])
    func todayIsIndependentOfSelection(_ selected: Bool) throws {
        let presentation = CalendarDayPresentation(
            day: CalendarDay(date: try date(), isCurrentMonth: true, isToday: true),
            isSelected: selected, occurrences: []
        )
        #expect(presentation.isToday)
        #expect(presentation.isSelected == selected)
        #expect(presentation.accessibilityLabel(calendar: BillingCivilDay.calendar).contains(String(localized: "Сегодня")))
    }

    @Test func outsideMonthCannotInteractOrShowMarks() throws {
        let presentation = CalendarDayPresentation(
            day: CalendarDay(date: try date(), isCurrentMonth: false, isToday: false),
            isSelected: false, occurrences: [try event()]
        )
        #expect(presentation.isInteractive == false)
        #expect(presentation.markerOptions.isEmpty)
    }

    @Test func trialAndChargeHaveSeparateAccessibleCountsAndMoney() throws {
        let trial = try event(trial: true)
        let charge = try event()
        let presentation = CalendarDayPresentation(
            day: CalendarDay(date: try date(), isCurrentMonth: true, isToday: false),
            isSelected: true, occurrences: [trial, charge]
        )
        #expect(presentation.trialEndCount == 1)
        #expect(presentation.scheduledChargeCount == 1)
        let label = presentation.accessibilityLabel(calendar: BillingCivilDay.calendar)
        #expect(label.contains(String(localized: "\(1) списаний")))
        #expect(label.contains(String(localized: "\(1) пробных")))
        #expect(trial.money == nil)
        #expect(CalendarPresentation.metadata(for: trial) == String(localized: "Пробный период заканчивается"))
        #expect(charge.money?.amount == 124)
    }

    @Test func selectedDayAndAgendaPreserveEveryOccurrence() throws {
        let vm = try model([item(), item()])
        vm.load()
        vm.selectDate(try date())
        #expect(vm.selectedDate == (try date()))
        #expect(vm.selectedDayOccurrences.count == 2)
        #expect(vm.monthlyAggregation?.total?.amount == 248)
        vm.selectDate(try date(16))
        #expect(vm.selectedDayOccurrences.isEmpty)
        #expect(vm.monthlyAggregation?.total?.amount == 248)
    }

    @Test func emptyMonthAndTrialMonthAreDifferentPresentationStates() throws {
        let empty = try model([])
        empty.load()
        #expect(empty.hasMonthlyEvents == false)
        #expect(empty.selectedDayOccurrences.isEmpty)
        var trial = try item()
        trial.status = .trial
        trial.autoRenew = false
        trial.endDate = try date()
        trial.trialEndDate = try date()
        let vm = try model([trial])
        vm.load()
        #expect(vm.hasMonthlyEvents)
        #expect(vm.hasMonthlyCharges == false)
        #expect(vm.selectedDayOccurrences.count == 1)
        #expect(vm.selectedDayOccurrences.first?.money == nil)
        #expect(vm.monthlyAggregation == nil)
    }

    @Test func previousRemainsDisabledAtCurrentMonth() throws {
        let vm = try model([])
        vm.load()
        #expect(vm.canNavigatePreviousMonth == false)
        let current = vm.displayedMonth
        vm.previousMonth()
        #expect(vm.displayedMonth == current)
        vm.nextMonth()
        #expect(vm.canNavigatePreviousMonth)
    }

    @Test func selectedHeadingUsesTodayOnlyForToday() throws {
        let today = CalendarDay(date: try date(), isCurrentMonth: true, isToday: true)
        #expect(CalendarPresentation.selectedDayTitle(day: today, calendar: BillingCivilDay.calendar) == String(localized: "Сегодня"))
        let other = CalendarDay(date: try date(16), isCurrentMonth: true, isToday: false)
        #expect(CalendarPresentation.selectedDayTitle(day: other, calendar: BillingCivilDay.calendar).contains("16"))
    }

    @Test func weeklyMonthTotalIsNotSelectedDayMoney() throws {
        let vm = try model([item(cycle: .weekly)])
        vm.load()
        #expect(vm.occurrencesByDay.values.flatMap { $0 }.count == 5)
        #expect(vm.monthlyAggregation?.total?.amount == 620)
        #expect(vm.selectedDayOccurrences.count == 1)
        #expect(vm.selectedDayOccurrences.first?.money?.amount == 124)
    }

    @Test(arguments: [
        ("ru_RU", 10, "Октябрь 2026 г."),
        ("ru_RU", 11, "Ноябрь 2026 г."),
        ("en_US", 10, "October 2026"),
        ("en_US", 11, "November 2026")
    ], ["UTC", "Europe/Stockholm", "America/Los_Angeles", "Asia/Tokyo"])
    func monthHeadingPreservesLocalizedSuffixSpacingAndCivilMonth(
        _ example: (locale: String, month: Int, expected: String), _ zone: String
    ) throws {
        var calendar = BillingCivilDay.calendar
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        let firstDay = try CivilDate(year: 2026, month: example.month, day: 1)
        let carrier = try BillingDatePresentation.pickerCarrier(for: firstDay, in: calendar.timeZone)
        let defaults = try #require(UserDefaults(suiteName: "CalendarMonthHeadingTests.\(UUID().uuidString)"))
        let vm = CalendarViewModel(
            repository: Repository([]), preferences: UserPreferencesRepository(defaults: defaults),
            exchangeRateProvider: Rates(), now: { carrier }, calendar: calendar
        )
        let displayedMonth = vm.displayedMonth

        #expect(vm.monthTitle(locale: Locale(identifier: example.locale)) == example.expected)
        #expect(vm.monthTitle == vm.monthTitle(locale: PresentationLocale.current))
        #expect(vm.displayedMonth == displayedMonth)
        #expect(try BillingCivilDay.civilDate(containing: displayedMonth, in: calendar.timeZone) == firstDay)
    }
}
