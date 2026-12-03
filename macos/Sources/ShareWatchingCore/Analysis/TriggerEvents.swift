// SPDX-License-Identifier: Apache-2.0
// The trigger events list: every time a chart's trigger fires on the newest bar, the app logs it
// (and notifies), whether the chart is open or the app watches daily charts in the background.
import Foundation

public struct TriggerEvent: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// When the app saw it.
    public var date: Date
    public var instrumentID: String
    public var symbol: String
    public var ruleID: UUID
    public var rule: String
    /// The bar it fired on, and that bar's interval ("1d", "15m", …).
    public var barTime: Date
    public var interval: String
    public var price: Double
    /// "Own chart" or "General chart".
    public var chart: String

    public init(id: UUID = UUID(), date: Date, instrumentID: String, symbol: String, ruleID: UUID, rule: String,
                barTime: Date, interval: String, price: Double, chart: String) {
        self.id = id
        self.date = date
        self.instrumentID = instrumentID
        self.symbol = symbol
        self.ruleID = ruleID
        self.rule = rule
        self.barTime = barTime
        self.interval = interval
        self.price = price
        self.chart = chart
    }

}

public enum TriggerLog {
    public static let cap = 500

    /// Remembers removed events (newest last, capped) so they stay removed.
    public static func dismiss(_ events: [TriggerEvent], in dismissed: inout [String]) {
        dismissed += events.map(\.key).filter { !dismissed.contains($0) }
        if dismissed.count > cap { dismissed.removeFirst(dismissed.count - cap) }
    }

    /// Events for the rules that fire on the newest bar.
    public static func newestBar(_ results: [TriggerResult], bars: [Bar], specs: [IndicatorSpec],
                                 instrumentID: String, symbol: String, interval: BarInterval,
                                 chart: String, now: Date = .now) -> [TriggerEvent] {
        guard let last = bars.indices.last else { return [] }
        return results.filter { $0.rule.enabled && $0.hits.last == last }.map {
            TriggerEvent(date: now, instrumentID: instrumentID, symbol: symbol, ruleID: $0.rule.id,
                         rule: $0.rule.title(specs: specs), barTime: bars[last].time, interval: interval.rawValue,
                         price: bars[last].close, chart: chart)
        }
    }

    /// Adds the events not logged yet (same rule, symbol, interval and bar), newest first, capped.
    /// Returns the ones that were new.
    /// Events whose key is in `dismissed` (removed by the user) are not added again.
    @discardableResult
    public static func add(_ events: [TriggerEvent], to log: inout [TriggerEvent], dismissed: [String] = []) -> [TriggerEvent] {
        var added: [TriggerEvent] = []
        for e in events where !dismissed.contains(e.key) && !log.contains(where: { $0.key == e.key }) {
            log.insert(e, at: 0)
            added.append(e)
        }
        if log.count > cap { log.removeLast(log.count - cap) }
        return added
    }

    /// Daily bars with today's live price folded in (a partial bar for today when the provider
    /// has none yet), so a trigger can fire during the session.
    public static func withLive(_ bars: [Bar], includesToday: Bool, price: Double?, now: Date = .now) -> [Bar] {
        guard let price, price > 0, var last = bars.last else { return bars }
        var out = bars
        if includesToday {
            last.close = price
            last.high = max(last.high, price)
            last.low = min(last.low, price)
            out[out.count - 1] = last
        } else {
            out.append(Bar(time: Calendar.utcGregorian.startOfDay(for: now), open: price, high: price, low: price, close: price))
        }
        return out
    }
}

extension TriggerEvent {
    /// One firing: the rule, symbol, interval and bar.
    public var key: String { "\(ruleID.uuidString)|\(instrumentID)|\(interval)|\(barTime.timeIntervalSince1970)" }
}
