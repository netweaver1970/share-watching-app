// SPDX-License-Identifier: Apache-2.0
// When European and US exchanges are both open. Spreads on European S&P 500 ETFs are usually
// tightest then, because the market makers can hedge in the live US market. Regular sessions
// only, in each exchange's own time zone (so the daylight-saving weeks that differ between
// Europe and the US come out right); public holidays are not known here.
import Foundation

public struct MarketHours: Hashable, Sendable {
    public var name: String
    public var timeZone: String
    public var open: (hour: Int, minute: Int)
    public var close: (hour: Int, minute: Int)

    public init(name: String, timeZone: String, open: (Int, Int), close: (Int, Int)) {
        self.name = name
        self.timeZone = timeZone
        self.open = (open.0, open.1)
        self.close = (close.0, close.1)
    }

    public static func == (a: MarketHours, b: MarketHours) -> Bool {
        a.name == b.name && a.timeZone == b.timeZone && a.open == b.open && a.close == b.close
    }
    public func hash(into h: inout Hasher) { h.combine(name); h.combine(timeZone) }

    /// Xetra and Euronext both trade 09:00–17:30 local time.
    public static let europe = MarketHours(name: "Europe", timeZone: "Europe/Brussels", open: (9, 0), close: (17, 30))
    public static let us = MarketHours(name: "New York", timeZone: "America/New_York", open: (9, 30), close: (16, 0))

    /// The session on the calendar day `year-month-day` in this market's zone; nil on weekends.
    public func session(year: Int, month: Int, day: Int) -> DateInterval? {
        var cal = Calendar(identifier: .gregorian)
        guard let tz = TimeZone(identifier: timeZone) else { return nil }
        cal.timeZone = tz
        guard let o = cal.date(from: DateComponents(year: year, month: month, day: day, hour: open.hour, minute: open.minute)),
              let c = cal.date(from: DateComponents(year: year, month: month, day: day, hour: close.hour, minute: close.minute))
        else { return nil }
        let weekday = cal.component(.weekday, from: o)
        guard weekday != 1 && weekday != 7 else { return nil }
        return DateInterval(start: o, end: c)
    }
}

public enum TradingPhase: String, Sendable {
    case overlap = "Europe and US open"
    case europe = "Europe open"
    case us = "Only US open"
    case closed = "Markets closed"
}

public struct TradingStatus: Sendable {
    public var phase: TradingPhase
    /// When the current phase ends (nil when closed).
    public var until: Date?
    /// The next start of the overlap, if we're not in it now (within a week).
    public var nextOverlap: Date?
    /// Today's overlap, by the Brussels calendar day.
    public var todayOverlap: DateInterval?
}

public enum TradingWindow {
    static var brussels: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Brussels")!
        return c
    }

    public static func overlap(onBrusselsDayOf date: Date, europe: MarketHours = .europe, us: MarketHours = .us) -> DateInterval? {
        let d = brussels.dateComponents([.year, .month, .day], from: date)
        guard let y = d.year, let m = d.month, let day = d.day,
              let eu = europe.session(year: y, month: m, day: day),
              let ny = us.session(year: y, month: m, day: day) else { return nil }
        let s = max(eu.start, ny.start), e = min(eu.end, ny.end)
        return s < e ? DateInterval(start: s, end: e) : nil
    }

    public static func status(at now: Date, europe: MarketHours = .europe, us: MarketHours = .us) -> TradingStatus {
        let d = brussels.dateComponents([.year, .month, .day], from: now)
        let eu = europe.session(year: d.year!, month: d.month!, day: d.day!)
        // The US session that could be running now is the one of New York's own calendar day.
        var nyCal = Calendar(identifier: .gregorian)
        nyCal.timeZone = TimeZone(identifier: us.timeZone)!
        let nd = nyCal.dateComponents([.year, .month, .day], from: now)
        let ny = us.session(year: nd.year!, month: nd.month!, day: nd.day!)
        let today = overlap(onBrusselsDayOf: now, europe: europe, us: us)

        var next: Date?
        for i in 0..<8 {
            guard let day = brussels.date(byAdding: .day, value: i, to: now),
                  let o = overlap(onBrusselsDayOf: day, europe: europe, us: us), o.start > now else { continue }
            next = o.start
            break
        }
        let inEU = eu.map { $0.start <= now && now < $0.end } ?? false
        let inUS = ny.map { $0.start <= now && now < $0.end } ?? false
        switch (inEU, inUS) {
        case (true, true): return TradingStatus(phase: .overlap, until: today?.end ?? min(eu!.end, ny!.end), nextOverlap: nil, todayOverlap: today)
        case (true, false): return TradingStatus(phase: .europe, until: eu!.end, nextOverlap: next, todayOverlap: today)
        case (false, true): return TradingStatus(phase: .us, until: ny!.end, nextOverlap: next, todayOverlap: today)
        default: return TradingStatus(phase: .closed, until: nil, nextOverlap: next, todayOverlap: today)
        }
    }
}
