// SPDX-License-Identifier: Apache-2.0
// Spreads a counted daily allowance (one call per symbol on each refresh) over the trading hours
// left before it resets, instead of spending it in the first minutes of the day. A listing is
// polled while its own market is open, once after its close for the closing price, and once when
// it has no price yet; never while its market is closed otherwise. Regular sessions only:
// public holidays are not known here.
import Foundation

public enum QuotePacing {
    /// Delayed quotes trail the market by 15–20 minutes: the closing price is asked this long after the close.
    public static let closeLag: TimeInterval = 20 * 60

    static let usCodes: Set<String> = ["US", "NYSE", "NASDAQ", "BATS", "AMEX", "NYSE ARCA", "NYSEARCA"]
    /// Exchanges on Brussels hours (London, Dublin and Lisbon trade 08:00–16:30 their time, the same hours).
    static let europeCodes: Set<String> = ["XETRA", "XETR", "F", "BE", "DU", "HM", "HA", "MU", "STU", "GETTEX", "PA", "EPA",
                                           "AS", "AMS", "BR", "BRU", "LS", "LIS", "MI", "MC", "SW", "VI", "LSE", "IR",
                                           "CO", "ST", "OL", "HE", "DE"]

    /// The market whose hours move a listing's price; nil = always (forex, crypto, unknown exchanges).
    public static func market(_ inst: Instrument) -> MarketHours? {
        let sym = inst.symbol.uppercased()
        let code = sym.contains(".") ? String(sym.split(separator: ".").last ?? "") : inst.exchange.uppercased()
        if usCodes.contains(code) { return .us }
        if europeCodes.contains(code) { return .europe }
        return nil
    }

    /// The market's sessions that overlap `from…to`.
    static func sessions(_ m: MarketHours, from: Date, to: Date) -> [DateInterval] {
        var cal = Calendar(identifier: .gregorian)
        guard let tz = TimeZone(identifier: m.timeZone) else { return [] }
        cal.timeZone = tz
        var out: [DateInterval] = []
        var day = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: from))!
        while day <= to {
            let d = cal.dateComponents([.year, .month, .day], from: day)
            if let s = m.session(year: d.year!, month: d.month!, day: d.day!), s.end > from, s.start < to { out.append(s) }
            day = cal.date(byAdding: .day, value: 1, to: day)!
        }
        return out
    }

    /// Seconds the market is open between `from` and `to` (all of it for a listing without hours).
    static func openSeconds(_ m: MarketHours?, from: Date, to: Date) -> TimeInterval {
        guard to > from else { return 0 }
        guard let m else { return to.timeIntervalSince(from) }
        return sessions(m, from: from, to: to).reduce(0) { $0 + min($1.end, to).timeIntervalSince(max($1.start, from)) }
    }

    static func isOpen(_ m: MarketHours?, at now: Date) -> Bool {
        guard let m else { return true }
        return sessions(m, from: now, to: now.addingTimeInterval(1)).contains { $0.start <= now && now < $0.end }
    }

    /// The latest close at or before `now`, within the last week.
    static func lastClose(_ m: MarketHours, before now: Date) -> Date? {
        sessions(m, from: now.addingTimeInterval(-7 * 86_400), to: now).map(\.end).filter { $0 <= now }.max()
    }

    public struct Pace: Equatable, Sendable {
        /// The instruments to ask now (by id).
        public var ask: [String]
        /// Seconds between refreshes while their markets are open; nil = none until the reset
        /// (the calls left are kept for closing prices).
        public var interval: TimeInterval?
        /// Whether the interval is longer than the refresh setting asks for, to make the calls last.
        public var paced: Bool
    }

    /// What a timed refresh asks for now.
    /// - Parameters:
    ///   - lastAsked: when each instrument last got an answer.
    ///   - lastPoll: when the last refresh of the open markets was sent.
    ///   - spendable: the calls timed refreshes may still use today (above the reserve).
    ///   - minimum: the refresh interval the settings ask for.
    ///   - reset: when the allowance starts again.
    public static func plan(_ insts: [Instrument], lastAsked: [String: Date], lastPoll: Date?, spendable: Int,
                            minimum: TimeInterval, now: Date, reset: Date) -> Pace {
        var open: [String] = [], due: [String] = []
        var symbolSeconds: TimeInterval = 0   // trading time left before the reset, summed over the listings
        var closesAhead = 0                   // closing prices still to ask before the reset
        for i in insts {
            let m = market(i)
            let asked = lastAsked[i.id]
            if asked == nil {
                due.append(i.id)              // no price yet: once, whatever the hour
            } else if isOpen(m, at: now) {
                open.append(i.id)
            } else if let m, let c = lastClose(m, before: now), now >= c + closeLag, asked! < c + closeLag {
                due.append(i.id)              // the closing price
            }
            symbolSeconds += openSeconds(m, from: now, to: reset)
            if let m { closesAhead += sessions(m, from: now, to: reset).filter { $0.end > now && $0.end + closeLag <= reset }.count }
        }
        let forOpen = spendable - due.count - closesAhead
        let interval: TimeInterval? = forOpen > 0 ? max(minimum, symbolSeconds / Double(forOpen)) : nil
        let paced = interval.map { $0 > minimum + 1 } ?? true
        var ask = due
        if !open.isEmpty, let interval, lastPoll.map({ now.timeIntervalSince($0) >= interval - 1 }) ?? true { ask += open }
        return Pace(ask: ask, interval: interval, paced: paced)
    }

    /// A short note for the status bar's tooltip.
    public static func note(_ p: Pace) -> String? {
        guard p.paced else { return nil }
        guard let i = p.interval else {
            return "Price refreshes wait: the calls left today are kept for closing prices."
        }
        let d = Duration.seconds(Int(i.rounded())).formatted(.units(allowed: [.hours, .minutes], width: .wide, maximumUnitCount: 2))
        return "Price refreshes are paced to last the day: about every \(d) while the markets of what you follow are open, plus one closing price per listing."
    }
}
