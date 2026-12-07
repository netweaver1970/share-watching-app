// SPDX-License-Identifier: Apache-2.0
// The marks of a chart's time axis on real clock and calendar boundaries: round hours (or 5, 15,
// 30 minutes…), the start of a day, week, month or year, at the first bar on or after each one.
// The bars are evenly spaced by index (nights and weekends are left out), so a mark sits where
// the boundary falls in the data, and a new day or year is a major mark.
import Foundation

public enum TimeAxis {
    public enum Unit: Hashable, Sendable {
        case minutes(Int), hours(Int), day, week, months(Int), years(Int)

        /// Finest first.
        public static let all: [Unit] = [.minutes(1), .minutes(5), .minutes(10), .minutes(15), .minutes(30),
                                         .hours(1), .hours(2), .hours(3), .hours(4), .hours(6), .day, .week,
                                         .months(1), .months(3), .months(6), .years(1), .years(2), .years(5), .years(10)]
        public var isIntraday: Bool {
            switch self { case .minutes, .hours: true; default: false }
        }
    }

    public enum Label: Hashable, Sendable {
        /// A clock time within the day.
        case time
        /// A new day (on an intraday axis), day and month otherwise.
        case day
        case month
        case year
    }

    public struct Tick: Hashable, Sendable {
        public var index: Int
        public var label: Label
        /// A new day on an intraday axis, a new year otherwise.
        public var major: Bool
    }

    /// The bucket a time falls in for a unit; a mark goes where it changes.
    static func bucket(_ d: Date, _ u: Unit, _ cal: Calendar) -> Int {
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .weekOfYear, .yearForWeekOfYear], from: d)
        let day = (c.year! * 12 + c.month!) * 32 + c.day!
        switch u {
        case .minutes(let n): return day * 1_440 + (c.hour! * 60 + c.minute!) / n
        case .hours(let n): return day * 24 + c.hour! / n
        case .day: return day
        case .week: return c.yearForWeekOfYear! * 60 + c.weekOfYear!
        case .months(let n): return (c.year! * 12 + c.month! - 1) / n
        case .years(let n): return c.year! / n
        }
    }

    /// The marks for the visible bars: the finest unit that gives at most `target` of them.
    public static func ticks(_ times: [Date], visible: Range<Int>, target: Int = 7, calendar: Calendar = .current) -> [Tick] {
        let r = visible.clamped(to: times.indices)
        guard r.count > 1 else { return [] }
        let intradayBars = zip(times[r], times[r].dropFirst()).contains { $1.timeIntervalSince($0) < 86_400 / 2 }
        // The bar before the window decides whether its first bar starts something new.
        let from = max(times.startIndex, r.lowerBound - 1)
        for u in Unit.all where intradayBars || !u.isIntraday {
            var marks: [Int] = []
            var previous = bucket(times[from], u, calendar)
            for i in (from + 1)..<r.upperBound {
                let b = bucket(times[i], u, calendar)
                if b != previous, i >= r.lowerBound { marks.append(i) }
                previous = b
            }
            guard marks.count <= target else { continue }
            return marks.map { i in
                let before = times[i - 1], now = times[i]
                let newDay = !calendar.isDate(before, inSameDayAs: now)
                let newYear = calendar.component(.year, from: before) != calendar.component(.year, from: now)
                let label: Label
                switch u {
                case .minutes, .hours: label = newDay ? .day : .time
                case .day, .week: label = .day
                case .months: label = newYear ? .year : .month
                case .years: label = .year
                }
                return Tick(index: i, label: label, major: u.isIntraday ? newDay : newYear)
            }
        }
        return []
    }
}
