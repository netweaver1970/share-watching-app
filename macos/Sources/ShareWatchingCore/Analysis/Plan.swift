// SPDX-License-Identifier: Apache-2.0
// A monthly investment plan: an amount, a buy day and the target mix (the Rebalance targets).
// Each month the app works out the orders (most underweight first, whole units, costs included),
// reminds you on the buy day while the market is open, and keeps a log of what was done.
import Foundation

public struct InvestmentPlan: Codable, Hashable, Sendable {
    public var enabled = false
    public var monthly: Double = 500
    /// Day of the month to buy (1–28); a weekend moves it to the Monday after.
    public var buyDay = 1
    public var tariffID: String?
    public var wholeUnits = true
    public var remind = true
    /// First month of the plan ("2026-12").
    public var startMonth: String
    /// The month the plan was stopped in (nil while it runs or never stopped).
    public var stoppedMonth: String?

    public init(startMonth: String) { self.startMonth = startMonth }
}

public struct PlanMonth: Codable, Hashable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case done = "Done", skipped = "Skipped" }
    public var month: String
    public var status: Status
    public var date: Date
    /// Spent on the orders, costs included (done months).
    public var invested: Double
    public var note: String
    /// The Portfolio buys added for this month (what Undo removes).
    public var trades: [UUID]?
    public var id: String { month }

    public init(month: String, status: Status, date: Date, invested: Double = 0, note: String = "", trades: [UUID]? = nil) {
        self.month = month
        self.status = status
        self.date = date
        self.invested = invested
        self.note = note
        self.trades = trades
    }
}

public struct PlanOrder: Identifiable, Sendable {
    public var instrument: Instrument
    public var units: Double
    public var price: Double
    public var cost: OrderCost
    /// Base currency per unit of the listing's currency (1 when they are the same).
    public var fx: Double = 1
    public var id: String { instrument.id }
    /// In the base currency.
    public var amount: Double { units * price }
    /// The price in the listing's own currency, as the broker shows it.
    public var nativePrice: Double { fx > 0 ? price / fx : price }
    /// A limit a little above the last price (listing currency), so the order fills without paying a spread spike.
    public var limit: Double { (nativePrice * 1.002 * 100).rounded(.up) / 100 }
}

public enum PlanState: Equatable, Sendable {
    case upcoming, due, done, skipped
}

public enum PlanEngine {
    public static var brussels: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Brussels")!
        return c
    }

    public static func monthKey(_ d: Date, calendar: Calendar = brussels) -> String {
        let c = calendar.dateComponents([.year, .month], from: d)
        return String(format: "%04d-%02d", c.year!, c.month!)
    }

    static func components(_ key: String) -> (Int, Int)? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    /// The buy day of a month (start of that day, Brussels time), moved off weekends.
    public static func buyDate(_ key: String, day: Int, calendar: Calendar = brussels) -> Date? {
        guard let (y, m) = components(key),
              var d = calendar.date(from: DateComponents(year: y, month: m, day: min(max(day, 1), 28))) else { return nil }
        while [1, 7].contains(calendar.component(.weekday, from: d)) { d = calendar.date(byAdding: .day, value: 1, to: d)! }
        return d
    }

    public static func state(_ plan: InvestmentPlan, log: [PlanMonth], month: String, now: Date) -> PlanState {
        if let e = log.first(where: { $0.month == month }) { return e.status == .done ? .done : .skipped }
        guard let d = buyDate(month, day: plan.buyDay) else { return .upcoming }
        return now >= d ? .due : .upcoming
    }

    /// Months of the plan up to and including `now`'s month, newest first.
    public static func months(_ plan: InvestmentPlan, through now: Date, calendar: Calendar = brussels) -> [String] {
        guard let (y, m) = components(plan.startMonth), var d = calendar.date(from: DateComponents(year: y, month: m, day: 1)) else { return [] }
        var out: [String] = []
        let last = monthKey(now)
        while out.count < 600 {
            let k = monthKey(d)
            out.append(k)
            if k >= last { break }
            d = calendar.date(byAdding: .month, value: 1, to: d)!
        }
        return out.reversed()
    }

    /// The months from `from` up to but not including `to` ("2026-03" to "2026-06": March to May).
    public static func monthsBetween(_ from: String, _ to: String, calendar: Calendar = brussels) -> [String] {
        guard let (y, m) = components(from), var d = calendar.date(from: DateComponents(year: y, month: m, day: 1)) else { return [] }
        var out: [String] = []
        while out.count < 600 {
            let k = monthKey(d)
            if k >= to { break }
            out.append(k)
            d = calendar.date(byAdding: .month, value: 1, to: d)!
        }
        return out
    }

    /// Money left over from done months (whole units rarely spend the exact amount), available on
    /// top of this month's amount. Skipped months add nothing: the money may not be there.
    public static func carry(_ plan: InvestmentPlan, log: [PlanMonth], before month: String) -> Double {
        let done = log.filter { $0.month < month && $0.month >= plan.startMonth && $0.status == .done }
        return max(0, done.map { plan.monthly - $0.invested }.reduce(0, +))
    }

    /// Orders that spend `cash` towards the target mix: whole units (optionally), costs included,
    /// the most underweight holding first.
    public static func orders(cash: Double, holdings: [RebalanceHolding], instruments: [String: Instrument],
                              prices: [String: Double], tariff: BrokerTariff,
                              info: (Instrument) -> InstrumentCostInfo, wholeUnits: Bool, minOrder: Double,
                              fx: [String: Double] = [:]) -> [PlanOrder] {
        orders(cash: cash, lines: Rebalancer.plan(holdings, cash: cash, minOrder: minOrder), instruments: instruments,
               prices: prices, tariff: tariff, info: info, wholeUnits: wholeUnits, fx: fx)
    }

    /// Orders for buy amounts already worked out (per ETF, e.g. from the groups' rebalance).
    public static func orders(cash: Double, lines: [RebalanceLine], instruments: [String: Instrument],
                              prices: [String: Double], tariff: BrokerTariff,
                              info: (Instrument) -> InstrumentCostInfo, wholeUnits: Bool,
                              fx: [String: Double] = [:]) -> [PlanOrder] {
        func cost(_ inst: Instrument, _ amount: Double) -> OrderCost {
            CostCalculator.cost(amount: amount, side: .buy, symbol: inst.symbol, currency: inst.currency, tariff: tariff, info: info(inst))
        }
        var orders: [PlanOrder] = []
        for l in lines where l.buy > 0 {
            guard let inst = instruments[l.id], let p = prices[l.id], p > 0 else { continue }
            var budget = l.buy
            for _ in 0..<3 { budget = l.buy - cost(inst, budget).total }
            var units = max(0, budget / p)
            if wholeUnits { units = units.rounded(.down) }
            orders.append(PlanOrder(instrument: inst, units: units, price: p, cost: cost(inst, units * p), fx: fx[l.id] ?? 1))
        }
        guard wholeUnits else { return orders.filter { $0.units > 0 } }
        // Spend what whole units left over: one more unit where it fits, most underweight first.
        let order = lines.sorted { $0.weightAfter - $0.target < $1.weightAfter - $1.target }.map(\.id)
        var changed = true
        while changed {
            changed = false
            let spent = orders.map { $0.amount + $0.cost.total }.reduce(0, +)
            for id in order {
                guard let k = orders.firstIndex(where: { $0.id == id }) else { continue }
                var o = orders[k]
                let before = o.amount + o.cost.total
                o.units += 1
                o.cost = cost(o.instrument, o.amount)
                if spent - before + o.amount + o.cost.total <= cash + 1e-9 {
                    orders[k] = o
                    changed = true
                    break
                }
            }
        }
        return orders.filter { $0.units > 0 }
    }
}
