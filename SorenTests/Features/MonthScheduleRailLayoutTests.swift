import Foundation
import Testing
@testable import Soren

@Suite("Overview month schedule rail")
struct MonthScheduleRailLayoutTests {
    private func presentation(
        daysInMonth: Int = 31,
        todayDay: Int = 15,
        occurrenceDays: [Int]
    ) -> MonthSchedulePresentation {
        MonthSchedulePresentation(
            year: 2026,
            month: 9,
            daysInMonth: daysInMonth,
            todayDay: todayDay,
            occurrences: occurrenceDays.map {
                MonthSchedulePresentation.Occurrence(itemID: UUID(), day: $0)
            }
        )
    }

    private func layout(
        daysInMonth: Int = 31,
        todayDay: Int = 15,
        occurrenceDays: [Int],
        width: CGFloat = 300,
        labelWidth: CGFloat = 15
    ) -> MonthScheduleRailLayout {
        MonthScheduleRailLayout.make(
            presentation: presentation(daysInMonth: daysInMonth, todayDay: todayDay, occurrenceDays: occurrenceDays),
            width: width,
            labelWidths: Dictionary(uniqueKeysWithValues: (1...daysInMonth).map { ($0, labelWidth) })
        )
    }

    @Test("Empty month preserves rail endpoints and TODAY without fake events")
    func emptyMonth() {
        let result = layout(occurrenceDays: [])
        #expect(result.isDrawable)
        #expect(result.markers.isEmpty)
        #expect(result.labels.map(\.day) == [1, 31])
        #expect(result.todayFrame?.midX == result.x(for: 15))
    }

    @Test("Occupied month endpoints use the inset canonical coordinate space", arguments: [28, 29, 30, 31])
    func canonicalPositions(days: Int) {
        let result = layout(daysInMonth: days, occurrenceDays: [days, 2, 1])
        #expect(result.markers.map(\.day) == [1, 2, days])
        #expect(result.x(for: 1) == 2.5)
        #expect(result.x(for: days) == 297.5)
        #expect(abs(result.x(for: 2) - (2.5 + 295 / CGFloat(days - 1))) < 0.001)
        #expect(result.markers.first?.frame.minX == 0)
        #expect(result.markers.last?.frame.maxX == 300)
    }

    @Test("Same-day event counts set categorical marker height and preserve exact counts")
    func clusterSizes() {
        let result = layout(occurrenceDays: [2, 5, 5, 10, 10, 10] + Array(repeating: 20, count: 1002))
        #expect(result.markers.map(\.count) == [1, 2, 3, 1002])
        #expect(result.markers.map(\.frame.height) == [5, 10, 20, 20])
        #expect(result.markers.map(\.frame.width) == [5, 5, 5, 5])
        #expect(result.markers.reduce(0) { $0 + $1.count } == 1008)
    }

    @Test("Adjacent occupied days remain on one canonical axis")
    func adjacentDaysShareAxis() {
        let result = layout(occurrenceDays: [1, 2, 2, 3, 3, 3])
        #expect(result.markers.map(\.count) == [1, 2, 3])
        #expect(result.markers.map(\.frame.midX) == [1, 2, 3].map { result.x(for: $0) })
        #expect(result.markers[0].frame.midY == result.axisY)
        #expect(result.markers[1].frame.maxY == result.axisY)
        #expect(result.markers[2].frame.maxY == result.axisY)
    }

    @Test("Dense month keeps every marker, shrinking widths only if measured day separation requires it", arguments: [300.0, 100.0])
    func denseMonth(width: CGFloat) {
        let result = layout(occurrenceDays: Array(1...31), width: width)
        #expect(result.isDrawable)
        #expect(result.markers.count == 31)
        #expect(result.markers.allSatisfy { abs($0.frame.midX - result.x(for: $0.day)) < 0.001 })
        #expect(result.markers.allSatisfy { abs($0.frame.midY - result.axisY) < 0.001 })
        #expect(result.markers.allSatisfy { $0.frame.width <= 5 && $0.frame.width >= 1 })
        for (lhs, rhs) in zip(result.markers, result.markers.dropFirst()) {
            #expect(rhs.frame.minX - lhs.frame.maxX >= 2 - 0.001)
        }
        #expect((result.markers.first?.frame.minX ?? -1) >= 0)
        #expect((result.markers.last?.frame.maxX ?? width + 1) <= width)
    }

    @Test("TODAY is below the axis even when it coincides with three or more events")
    func todayOnOccupiedDay() throws {
        let result = layout(todayDay: 15, occurrenceDays: [15, 15, 15])
        let today = try #require(result.todayFrame)
        let marker = try #require(result.markers.first)
        #expect(today.midX == marker.frame.midX)
        #expect(today.width == 1.5)
        #expect(today.height == 10)
        #expect(today.minY == result.axisY + 4)
        #expect(!today.intersects(marker.frame))
        #expect(result.labelTop > today.maxY)
    }

    @Test("TODAY outside the displayed month has no marker", arguments: [0, 32])
    func todayOutsideMonth(day: Int) {
        let result = layout(todayDay: day, occurrenceDays: [1, 31])
        #expect(!result.showsToday)
        #expect(result.todayFrame == nil)
    }

    @Test("Meaningless narrow geometry chooses text fallback and retains all dates and counts")
    func narrowFallback() {
        let result = layout(occurrenceDays: Array(1...31) + Array(repeating: 1, count: 1001), width: 70)
        #expect(!result.isDrawable)
        #expect(result.markers.count == 31)
        #expect(result.markers.first?.count == 1002)
        #expect(result.markers.reduce(0) { $0 + $1.count } == 1032)
        #expect(result.showsToday)
    }

    @Test("Measured wide date labels prioritize first, last, then remaining chronological dates")
    func collisionFreeLabels() {
        let result = layout(occurrenceDays: [31, 2, 15, 1, 30], width: 120, labelWidth: 30)
        #expect(result.labels.map(\.day) == [1, 15, 31])
        #expect(result.markers.count == 5)
        #expect(result.labels.allSatisfy { $0.leading >= 0 && $0.trailing <= result.width })
        for (lhs, rhs) in zip(result.labels, result.labels.dropFirst()) {
            #expect(rhs.leading - lhs.trailing >= 6)
        }
    }

    @Test("When endpoints cannot coexist the first label is visible and both markers remain")
    func firstLabelWins() {
        let result = layout(occurrenceDays: [31, 1], width: 40, labelWidth: 24)
        #expect(result.isDrawable)
        #expect(result.labels.map(\.day) == [1])
        #expect(result.markers.map(\.day) == [1, 31])
    }

    @Test("A label wider than the rail chooses the readable schedule fallback")
    func oversizedLabel() {
        let result = layout(occurrenceDays: [1, 31], width: 40, labelWidth: 60)
        #expect(!result.isDrawable)
        #expect(result.markers.map(\.day) == [1, 31])
    }
}
