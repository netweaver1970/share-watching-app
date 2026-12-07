// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct TimeAxisTests {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Brussels")!
        return c
    }
    func at(_ day: Int, _ h: Int, _ m: Int, month: Int = 12, year: Int = 2026) -> Date {
        cal.date(from: DateComponents(year: year, month: month, day: day, hour: h, minute: m))!
    }
    /// 5-minute bars of the Xetra sessions (09:00–17:30) on the given days.
    func sessions(_ days: [Int]) -> [Date] {
        days.flatMap { d in stride(from: 0, to: 510, by: 5).map { at(d, 9, 0).addingTimeInterval(Double($0) * 60) } }
    }

    @Test func roundHoursWithinADay() {
        let t = sessions([7])
        let ticks = TimeAxis.ticks(t, visible: 0..<t.count, target: 7, calendar: cal)
        // 2-hour marks: 10:00, 12:00, 14:00, 16:00.
        #expect(ticks.map { cal.component(.hour, from: t[$0.index]) } == [10, 12, 14, 16])
        #expect(ticks.allSatisfy { $0.label == .time && !$0.major && cal.component(.minute, from: t[$0.index]) == 0 })
    }

    @Test func newDaysAreMajor() {
        let t = sessions([7, 8, 9])
        let ticks = TimeAxis.ticks(t, visible: 0..<t.count, target: 7, calendar: cal)
        let days = ticks.filter(\.major)
        #expect(days.count == 2)
        #expect(days.allSatisfy { $0.label == .day && cal.component(.hour, from: t[$0.index]) == 9 })
        #expect(ticks.count <= 7)
    }

    @Test func firstVisibleBarStartingADayIsMarked() {
        let t = sessions([7, 8])
        let start = 102   // the first bar of the 8th
        let ticks = TimeAxis.ticks(t, visible: start..<t.count, target: 7, calendar: cal)
        #expect(ticks.first?.index == start)
        #expect(ticks.first?.major == true)
    }

    @Test func dailyBarsMarkMonthsAndYears() {
        // Weekdays from October 2025 to March 2026.
        var t: [Date] = []
        var d = at(1, 0, 0, month: 10, year: 2025)
        while d < at(31, 0, 0, month: 3, year: 2026) {
            if !cal.isDateInWeekend(d) { t.append(d) }
            d = cal.date(byAdding: .day, value: 1, to: d)!
        }
        let ticks = TimeAxis.ticks(t, visible: 0..<t.count, target: 7, calendar: cal)
        #expect(ticks.count == 5)                                   // Nov, Dec, Jan, Feb, Mar
        #expect(ticks.filter(\.major).map(\.label) == [.year])     // January 2026
        #expect(ticks.allSatisfy { cal.component(.day, from: t[$0.index]) <= 3 })
    }
}
