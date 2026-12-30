import SwiftUI

enum CalendarScrollBudget {
    static func fits(availableHeight: CGFloat, contextHeight: CGFloat?,
                     headingHeight: CGFloat?, ordinaryRowHeight: CGFloat) -> Bool {
        guard let contextHeight, let headingHeight else { return false }
        let minimumAgenda = max(112, headingHeight + 10 + ordinaryRowHeight + Spacing.sm)
        return availableHeight >= contextHeight + Spacing.md + minimumAgenda
    }
}

/// Measure even offscreen weeks when Dynamic Type changes in the common scroll view.
struct CalendarMonthGrid: View {
    let days: [CalendarDay]
    let cell: (CalendarDay) -> CalendarDayCell

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(Array(stride(from: 0, to: days.count, by: 7)), id: \.self) { start in
                GridRow {
                    ForEach(days[start...].prefix(7)) { day in
                        cell(day)
                    }
                }
            }
        }
    }
}

/// Presentation only; SOR-105A owns canonical occurrence projection and money.
struct CalendarView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.navigateToItem) private var navigateToItem
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @State private var viewModel: CalendarViewModel?
    @State private var contextHeight: CGFloat?
    @State private var selectedHeadingHeight: CGFloat?
    @ScaledMetric(relativeTo: .title) private var monthTitleSize = 24.0
    @ScaledMetric(relativeTo: .headline) private var headingSize = 17.0
    @ScaledMetric(relativeTo: .caption2) private var weekdaySize = 11.0
    @ScaledMetric(relativeTo: .caption) private var numberSize = 15.0
    @ScaledMetric(relativeTo: .subheadline) private var emptySize = 14.0
    private var agendaMetrics = CalendarAgendaRowMetrics()

    var body: some View {
        Group {
            if let vm = viewModel {
                calendarContent(vm)
            } else {
                LoadingStateView()
            }
        }
        .background(SoftClubColor.canvas.ignoresSafeArea())
        .task(id: container.refreshIdentity(for: .calendar)) {
            if viewModel == nil { viewModel = container.makeCalendarViewModel() }
            viewModel?.load(forceReload: true)
        }
    }

    @ViewBuilder private func calendarContent(_ vm: CalendarViewModel) -> some View {
        Group {
            if vm.error != nil {
                ErrorStateView(message: "Не удалось загрузить данные") {
                    vm.load(forceReload: true)
                }
            } else {
                GeometryReader { proxy in
                    let width = min(proxy.size.width, 460)
                    let informationWidth = width - 2 * Spacing.lg
                    let independent = CalendarScrollBudget.fits(
                        availableHeight: proxy.size.height, contextHeight: contextHeight,
                        headingHeight: selectedHeadingHeight, ordinaryRowHeight: agendaMetrics.ordinaryHeight
                    )
                    VStack(spacing: 0) {
                        if independent {
                            calendarContext(vm, width: width, informationWidth: informationWidth)
                            agendaHeading(vm)
                        }
                        // Keep a single scroll owner while the measured context moves above or into it.
                        // Only a genuinely different civil day resets its identity.
                        ScrollView {
                            VStack(spacing: 0) {
                                if !independent {
                                    calendarContext(vm, width: width, informationWidth: informationWidth)
                                    agendaHeading(vm)
                                }
                                selectedDayContent(vm, availableWidth: informationWidth)
                                    .padding(.horizontal, Spacing.lg)
                                    .padding(.bottom, Spacing.sm)
                            }
                            .frame(width: width)
                        }
                        .id(try? BillingCivilDay.civilDate(containing: vm.selectedDate,
                                                          in: vm.presentationCalendar.timeZone))
                    }
                    .frame(width: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .task(id: vm.aggregationRevision) {
            let revision = vm.aggregationRevision
            await vm.refreshCurrencyAggregation(revision: revision)
        }
    }

    private func calendarContext(_ vm: CalendarViewModel, width: CGFloat, informationWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            monthHeader(vm)
                .padding(.horizontal, Spacing.lg)
            calendarBoard(vm, availableWidth: width)
            CalendarMonthSummary(aggregation: vm.monthlyAggregation, status: vm.monthStatus, hasEvents: vm.hasMonthlyEvents || vm.incompleteMonthSchedule,
                                 availableWidth: informationWidth)
                .padding(.horizontal, Spacing.lg)
                .padding(.top, Spacing.sm)
        }
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
            if contextHeight != $0 { contextHeight = $0 }
        }
    }

    private func monthHeader(_ vm: CalendarViewModel) -> some View {
        ZStack {
            Text(vm.monthTitle)
                .font(.system(size: monthTitleSize, weight: .semibold))
                .foregroundStyle(SoftClubColor.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 44)
                .accessibilityAddTraits(.isHeader)
                .accessibilitySortPriority(3)
            HStack(spacing: 0) {
                Button {
                    HapticEngine.selection()
                    vm.previousMonth()
                } label: {
                    navigationSymbol("chevron.left", enabled: vm.canNavigatePreviousMonth)
                }
                .disabled(!vm.canNavigatePreviousMonth)
                .accessibilityLabel(String(localized: "Предыдущий месяц"))
                .accessibilitySortPriority(2)
                Spacer(minLength: 0)
                Button {
                    HapticEngine.selection()
                    vm.nextMonth()
                } label: {
                    navigationSymbol("chevron.right", enabled: true)
                }
                .accessibilityLabel(String(localized: "Следующий месяц"))
                .accessibilitySortPriority(1)
            }
            .buttonStyle(.plain)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
    }

    private func navigationSymbol(_ name: String, enabled: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(enabled ? SoftClubColor.textPrimary : SoftClubColor.textSecondary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func calendarBoard(_ vm: CalendarViewModel, availableWidth: CGFloat) -> some View {
        let inset = CalendarPresentation.gridInset(availableWidth: availableWidth)
        let column = max(44, (availableWidth - 2 * inset) / 7)
        return ViewThatFits(in: .horizontal) {
            calendarBoardContent(vm, column: column)
            ScrollView(.horizontal) { calendarBoardContent(vm, column: column) }
        }
        .padding(.horizontal, inset)
    }

    private func calendarBoardContent(_ vm: CalendarViewModel, column: CGFloat) -> some View {
        let daySize = dynamicTypeSize.isAccessibilitySize
            ? CalendarTextFit.gridSize(requested: numberSize, labels: CalendarTextFit.dayLabels(locale: locale),
                                       weight: .semibold, column: column)
            : numberSize
        return VStack(spacing: 0) {
            weekdayHeader(calendar: vm.presentationCalendar, column: column)
                .padding(.top, Spacing.xs)
                .padding(.bottom, 6)
            calendarGrid(vm, column: column, daySize: daySize)
        }
        .frame(width: column * 7)
    }

    private func weekdayHeader(calendar: Calendar, column: CGFloat) -> some View {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let labels = Array(symbols.dropFirst()) + Array(symbols.prefix(1))
        let size = dynamicTypeSize.isAccessibilitySize
            ? CalendarTextFit.gridSize(requested: weekdaySize, labels: labels, weight: .medium, column: column)
            : weekdaySize
        return HStack(spacing: 0) {
            ForEach(Array(labels.enumerated()), id: \.offset) { _, label in
                Text(label)
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(SoftClubColor.textSecondary)
                    .fixedSize()
                    .frame(width: column)
            }
        }
        .accessibilityHidden(true) // Every day button speaks its full weekday and date.
    }

    private func calendarGrid(_ vm: CalendarViewModel, column: CGFloat, daySize: CGFloat) -> some View {
        CalendarMonthGrid(days: vm.daysInGrid) { day in
            let selected = vm.presentationCalendar.isDate(day.date, inSameDayAs: vm.selectedDate)
            let events = vm.occurrencesByDate[day.date] ?? []
            return CalendarDayCell(
                presentation: CalendarDayPresentation(day: day, isSelected: selected, occurrences: events),
                calendar: vm.presentationCalendar,
                columnWidth: column,
                numberSize: daySize
            ) {
                vm.selectDate(day.date)
                if !events.isEmpty { HapticEngine.selection() }
            }
        }
    }

    private func agendaHeading(_ vm: CalendarViewModel) -> some View {
        let day = vm.daysInGrid.first { vm.presentationCalendar.isDate($0.date, inSameDayAs: vm.selectedDate) }
        return VStack(alignment: .leading, spacing: 0) {
            if let day {
                Text(CalendarPresentation.selectedDayTitle(day: day, calendar: vm.presentationCalendar))
                    .font(.system(size: headingSize, weight: .semibold))
                    .foregroundStyle(SoftClubColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
            if selectedHeadingHeight != $0 { selectedHeadingHeight = $0 }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.md)
        .padding(.bottom, 10)
    }

    private func selectedDayContent(_ vm: CalendarViewModel, availableWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if vm.selectedDayOccurrences.isEmpty {
                Text(String(localized: "calendar.emptySelectedDay"))
                    .font(.system(size: emptySize, weight: .regular))
                    .foregroundStyle(SoftClubColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                CalendarAgendaView(occurrences: vm.selectedDayOccurrences, availableWidth: availableWidth,
                                   openItem: { navigateToItem($0) })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
