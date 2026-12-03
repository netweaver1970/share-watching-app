// SPDX-License-Identifier: Apache-2.0
// Alert rules: a condition on one instrument, checked on every quote refresh. A rule fires when
// its condition becomes true and re-arms once it is false again, so a price hovering at a level
// does not notify on every poll.
import Foundation

public enum AlertCondition: Codable, Hashable, Sendable {
    case priceAbove(Double)
    case priceBelow(Double)
    case dayChangeBelow(percent: Double)       // e.g. -3 → falls 3% or more today
    case dayChangeAbove(percent: Double)
    case dropFromHigh(percent: Double, days: Int)  // below the highest close of the last `days` trading days
    case aboveAverage(days: Int)               // price above its N-day simple moving average
    case belowAverage(days: Int)
    case rsiBelow(Double)                      // RSI(14) on daily closes
    case rsiAbove(Double)

    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case priceAbove = "Price rises above"
        case priceBelow = "Price falls below"
        case dayChangeBelow = "Falls today by at least (%)"
        case dayChangeAbove = "Rises today by at least (%)"
        case dropFromHigh = "Drops from its 1-year high by (%)"
        case aboveAverage = "Crosses above its moving average (days)"
        case belowAverage = "Crosses below its moving average (days)"
        case rsiBelow = "RSI(14) falls below"
        case rsiAbove = "RSI(14) rises above"
        public var id: String { rawValue }
    }

    public var kind: Kind {
        switch self {
        case .priceAbove: .priceAbove
        case .priceBelow: .priceBelow
        case .dayChangeBelow: .dayChangeBelow
        case .dayChangeAbove: .dayChangeAbove
        case .dropFromHigh: .dropFromHigh
        case .aboveAverage: .aboveAverage
        case .belowAverage: .belowAverage
        case .rsiBelow: .rsiBelow
        case .rsiAbove: .rsiAbove
        }
    }

    public var value: Double {
        switch self {
        case .priceAbove(let v), .priceBelow(let v), .rsiBelow(let v), .rsiAbove(let v): v
        case .dayChangeBelow(let p), .dayChangeAbove(let p): p
        case .dropFromHigh(let p, _): p
        case .aboveAverage(let d), .belowAverage(let d): Double(d)
        }
    }

    public static func make(_ kind: Kind, _ value: Double) -> AlertCondition {
        switch kind {
        case .priceAbove: .priceAbove(value)
        case .priceBelow: .priceBelow(value)
        case .dayChangeBelow: .dayChangeBelow(percent: abs(value))
        case .dayChangeAbove: .dayChangeAbove(percent: abs(value))
        case .dropFromHigh: .dropFromHigh(percent: abs(value), days: 252)
        case .aboveAverage: .aboveAverage(days: max(2, Int(value)))
        case .belowAverage: .belowAverage(days: max(2, Int(value)))
        case .rsiBelow: .rsiBelow(value)
        case .rsiAbove: .rsiAbove(value)
        }
    }

    /// Needs daily history, not just the latest quote.
    public var needsHistory: Bool {
        switch self {
        case .dropFromHigh, .aboveAverage, .belowAverage, .rsiBelow, .rsiAbove: true
        default: false
        }
    }

    public var text: String {
        func n(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...4))) }
        return switch self {
        case .priceAbove(let v): "price above \(n(v))"
        case .priceBelow(let v): "price below \(n(v))"
        case .dayChangeBelow(let p): "down \(n(p))% or more today"
        case .dayChangeAbove(let p): "up \(n(p))% or more today"
        case .dropFromHigh(let p, _): "\(n(p))% or more below its 1-year high"
        case .aboveAverage(let d): "above its \(d)-day average"
        case .belowAverage(let d): "below its \(d)-day average"
        case .rsiBelow(let v): "RSI(14) below \(n(v))"
        case .rsiAbove(let v): "RSI(14) above \(n(v))"
        }
    }
}

public struct AlertRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var instrument: Instrument
    public var condition: AlertCondition
    public var enabled: Bool
    /// Fires only when armed; disarmed after firing, re-armed when the condition is false again.
    public var armed: Bool
    public var lastFired: Date?
    public var note: String

    public init(id: UUID = UUID(), instrument: Instrument, condition: AlertCondition, enabled: Bool = true,
                armed: Bool = true, lastFired: Date? = nil, note: String = "") {
        self.id = id
        self.instrument = instrument
        self.condition = condition
        self.enabled = enabled
        self.armed = armed
        self.lastFired = lastFired
        self.note = note
    }
}

public struct AlertEvent: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var ruleID: UUID
    public var date: Date
    public var title: String
    public var message: String

    public init(id: UUID = UUID(), ruleID: UUID, date: Date, title: String, message: String) {
        self.id = id
        self.ruleID = ruleID
        self.date = date
        self.title = title
        self.message = message
    }
}

public enum AlertEvaluator {
    /// The measured value and whether the condition holds; nil when there is not enough data.
    public struct Reading: Sendable, Equatable {
        public var met: Bool
        public var detail: String
    }

    /// `closes`: daily closes, oldest first, up to yesterday or today. The live `price` replaces
    /// today's close for indicators, so they react intraday.
    public static func read(_ c: AlertCondition, price: Double, previousClose: Double?, closes: [Double],
                            closesIncludeToday: Bool = false) -> Reading? {
        guard price.isFinite else { return nil }
        func f(_ v: Double, _ d: Int = 2) -> String { v.formatted(.number.precision(.fractionLength(d))) }
        let series = (closesIncludeToday ? Array(closes.dropLast()) : closes) + [price]
        switch c {
        case .priceAbove(let v): return Reading(met: price > v, detail: "price \(f(price))")
        case .priceBelow(let v): return Reading(met: price < v, detail: "price \(f(price))")
        case .dayChangeBelow(let p), .dayChangeAbove(let p):
            guard let pc = previousClose, pc > 0 else { return nil }
            let ch = (price - pc) / pc * 100
            if case .dayChangeBelow = c { return Reading(met: ch <= -p, detail: "today \(f(ch))%") }
            return Reading(met: ch >= p, detail: "today \(f(ch))%")
        case .dropFromHigh(let p, let days):
            let window = series.suffix(days)
            guard window.count >= min(days, 20), let high = window.max(), high > 0 else { return nil }
            let drop = (high - price) / high * 100
            return Reading(met: drop >= p, detail: "\(f(drop, 1))% below the high of \(f(high))")
        case .aboveAverage(let d), .belowAverage(let d):
            guard series.count >= d, let ma = Indicators.sma(series, d).last ?? nil else { return nil }
            let gap = (price - ma) / ma * 100
            let above = price > ma
            if case .aboveAverage = c { return Reading(met: above, detail: "\(f(gap, 1))% vs the \(d)-day average \(f(ma))") }
            return Reading(met: !above, detail: "\(f(gap, 1))% vs the \(d)-day average \(f(ma))")
        case .rsiBelow(let v), .rsiAbove(let v):
            guard let r = Indicators.rsi(series, 14).last ?? nil else { return nil }
            if case .rsiBelow = c { return Reading(met: r < v, detail: "RSI \(f(r, 1))") }
            return Reading(met: r > v, detail: "RSI \(f(r, 1))")
        }
    }

    /// Advances a rule with a new reading; returns the updated rule and whether it fired.
    public static func step(_ rule: AlertRule, reading: Reading, now: Date = .now) -> (AlertRule, fired: Bool) {
        var r = rule
        guard r.enabled else { return (r, false) }
        if reading.met {
            if r.armed {
                r.armed = false
                r.lastFired = now
                return (r, true)
            }
        } else {
            r.armed = true
        }
        return (r, false)
    }
}
