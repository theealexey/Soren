import Foundation

/// Visual compression only. The selected-day agenda keeps the complete event array.
struct CalendarDayPresentation {
    let day: CalendarDay
    let isSelected: Bool
    let occurrences: [CalendarScheduleOccurrence]

    var isInteractive: Bool { day.isCurrentMonth }
    var isToday: Bool { day.isCurrentMonth && day.isToday }
    var markerOptions: [CalendarMarkerOption] {
        guard isInteractive else { return [] }
        return CalendarMarkerOption.preferredOptions(count: occurrences.count)
    }
    var scheduledChargeCount: Int { occurrences.filter { $0.money != nil }.count }
    var trialEndCount: Int { occurrences.count - scheduledChargeCount }

    func accessibilityLabel(calendar: Calendar) -> String {
        let formatter = PresentationLocale.dateFormatter(template: "EEEE d MMMM yyyy", calendar: calendar)
        formatter.timeZone = calendar.timeZone
        var parts = [formatter.string(from: day.date)]
        if isToday { parts.append(String(localized: "Сегодня")) }
        if day.isCurrentMonth {
            parts.append(String(localized: "\(scheduledChargeCount) списаний"))
            parts.append(String(localized: "\(trialEndCount) пробных"))
        }
        return parts.joined(separator: ", ")
    }
}

enum CalendarMarkerOption: Hashable {
    case marks(Int, remainder: Int)
    case exactTotal(Int)
    case over(Int)
    case activity

    var markCount: Int {
        if case let .marks(count, _) = self { return count }
        return 0
    }

    var counter: String? {
        switch self {
        case .marks(_, 0), .activity: nil
        case let .marks(_, remainder): "+" + remainder.formatted(.number.grouping(.never))
        case let .exactTotal(count): count.formatted(.number.grouping(.never))
        case let .over(threshold): threshold.formatted(.number.grouping(.never)) + "+"
        }
    }

    static func preferredOptions(count: Int) -> [Self] {
        guard count > 0 else { return [] }
        let marks = (1...min(2, count)).reversed().map { Self.marks($0, remainder: count - $0) }
        let compact = [999, 99, 9].filter { $0 < count }.map(Self.over)
        return marks + [.exactTotal(count)] + compact + [.activity]
    }
}

enum CalendarPresentation {
    static func gridInset(availableWidth: CGFloat) -> CGFloat {
        min(Spacing.lg, max(0, floor((availableWidth - 7 * 44) / 2)))
    }

    static func selectedDayTitle(day: CalendarDay, calendar: Calendar) -> String {
        if day.isToday { return String(localized: "Сегодня") }
        let formatter = PresentationLocale.dateFormatter(template: "d MMMM", calendar: calendar)
        formatter.timeZone = calendar.timeZone
        return formatter.string(from: day.date)
    }

    static func metadata(for occurrence: CalendarScheduleOccurrence) -> String {
        if occurrence.money == nil { return String(localized: "Пробный период заканчивается") }
        let cycle = RecurringItemFormatter.cycleLabel(for: occurrence.item.billingCycle).accessibilityText
        let provider = occurrence.item.providerName
        if !provider.isEmpty, provider != occurrence.item.title {
            return "\(provider) · \(cycle)"
        }
        return cycle
    }
}
