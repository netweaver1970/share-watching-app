// SPDX-License-Identifier: Apache-2.0
// Replays a buying plan on daily history: money arrives every month and each strategy decides
// when to spend it. Every buy pays the broker's commission, stock exchange tax, currency fee and
// half the spread (CostCalculator), and can be limited to whole units. Leftover cash counts at
// face value and earns nothing. Past prices say nothing certain about future ones.
import Foundation

public enum BuyStrategy: Hashable, Sendable, Identifiable {
    /// Everything at the start (as if all the monthly money were there on day one).
    case lumpSum
    /// Buy with the money collected, every `months` months.
    case periodic(months: Int)
    /// Buy whenever the close is below its `days`-day average; otherwise keep collecting cash.
    case belowAverage(days: Int)
    /// Buy whenever the close is at least `percent` below the highest close of the last `days` days.
    case dip(percent: Double, days: Int)

    public var id: String { name }
    public var name: String {
        switch self {
        case .lumpSum: "Everything at the start"
        case .periodic(1): "Every month"
        case .periodic(let m): "Every \(m) months"
        case .belowAverage(let d): "Only below the \(d)-day average"
        case .dip(let p, _): "Only after a \(p.formatted())% dip from the 1-year high"
        }
    }
}

public struct BacktestPlan: Sendable {
    public var monthly: Double
    public var start: Date
    public var end: Date
    public var symbol: String
    public var currency: String
    public var tariff: BrokerTariff
    public var info: InstrumentCostInfo
    public var wholeUnits: Bool

    public init(monthly: Double, start: Date, end: Date, symbol: String, currency: String,
                tariff: BrokerTariff, info: InstrumentCostInfo, wholeUnits: Bool = true) {
        self.monthly = monthly
        self.start = start
        self.end = end
        self.symbol = symbol
        self.currency = currency
        self.tariff = tariff
        self.info = info
        self.wholeUnits = wholeUnits
    }
}

public struct BacktestResult: Sendable, Identifiable {
    public var strategy: BuyStrategy
    public var id: String { strategy.id }
    public var contributed: Double
    public var units: Double
    public var cash: Double
    public var finalValue: Double
    public var costs: Double
    public var orders: Int
    /// Money-weighted annual return (XIRR), percent.
    public var annualReturn: Double?
    /// Portfolio value (units at the close plus cash) per trading day.
    public var curve: [ComparePoint]
    public var gain: Double { finalValue - contributed }
    public var costPercent: Double { contributed > 0 ? costs / contributed * 100 : 0 }
}

public enum Backtester {
    public static func run(_ strategy: BuyStrategy, plan: BacktestPlan, bars allBars: [Bar],
                           calendar: Calendar = .utcGregorian) -> BacktestResult? {
        let bars = allBars.filter { $0.time >= plan.start && $0.time <= plan.end }
        guard let first = bars.first, let last = bars.last else { return nil }
        let closes = allBars.map(\.close)
        let offset = allBars.firstIndex { $0.time >= first.time }!

        // Pay-days: the first trading day of each calendar month (the first bar starts it).
        var payDays: [Int] = [0]
        for i in bars.indices.dropFirst() where calendar.component(.month, from: bars[i].time) != calendar.component(.month, from: bars[i - 1].time) {
            payDays.append(i)
        }
        let paySet = Set(payDays)
        var flows: [(Date, Double)] = []

        var cash = 0.0, units = 0.0, costs = 0.0, orders = 0, contributed = 0.0
        var monthIndex = -1
        if strategy == .lumpSum {
            contributed = plan.monthly * Double(payDays.count)
            cash = contributed
            flows.append((first.time, -contributed))
        }

        var sma: [Double?] = []
        if case .belowAverage(let d) = strategy { sma = Indicators.sma(closes, d) }

        var curve: [ComparePoint] = []
        for (i, b) in bars.enumerated() {
            if paySet.contains(i) {
                monthIndex += 1
                if strategy != .lumpSum {
                    cash += plan.monthly
                    contributed += plan.monthly
                    flows.append((b.time, -plan.monthly))
                }
            }
            let shouldBuy: Bool
            switch strategy {
            case .lumpSum: shouldBuy = i == 0
            case .periodic(let m): shouldBuy = paySet.contains(i) && monthIndex % max(1, m) == max(1, m) - 1
            case .belowAverage: shouldBuy = sma[offset + i].map { b.close < $0 } ?? false
            case .dip(let p, let days):
                let window = closes[max(0, offset + i - days + 1)...(offset + i)]
                shouldBuy = b.close <= window.max()! * (1 - p / 100)
            }
            if shouldBuy && cash > 0 { buy(&cash, &units, &costs, &orders, price: b.close, plan: plan) }
            curve.append(ComparePoint(date: b.time, value: units * b.close + cash))
        }
        let finalValue = units * last.close + cash
        flows.append((last.time, finalValue))
        return BacktestResult(strategy: strategy, contributed: contributed, units: units, cash: cash,
                              finalValue: finalValue, costs: costs, orders: orders,
                              annualReturn: xirr(flows).map { $0 * 100 }, curve: curve)
    }

    /// Spend the cash on one order: the order amount plus its costs fit within the cash.
    static func buy(_ cash: inout Double, _ units: inout Double, _ costs: inout Double, _ orders: inout Int,
                    price: Double, plan: BacktestPlan) {
        func cost(_ a: Double) -> Double {
            CostCalculator.cost(amount: a, side: .buy, symbol: plan.symbol, currency: plan.currency,
                                tariff: plan.tariff, info: plan.info).total
        }
        var amount = cash
        for _ in 0..<4 { amount = max(0, cash - cost(amount)) }
        var qty = amount / price
        if plan.wholeUnits { qty = qty.rounded(.down) }
        guard qty > 0 else { return }
        // Whole units may leave the cost tier lower; recompute for the real order.
        while qty > 0, qty * price + cost(qty * price) > cash + 1e-9 { qty -= plan.wholeUnits ? 1 : qty * 0.001 }
        guard qty > 0 else { return }
        let a = qty * price, c = cost(a)
        cash -= a + c
        units += qty
        costs += c
        orders += 1
    }

    /// Annual internal rate of return of dated cash flows (negative = paid in), by bisection.
    public static func xirr(_ flows: [(Date, Double)]) -> Double? {
        guard let t0 = flows.first?.0, flows.contains(where: { $0.1 < 0 }), flows.contains(where: { $0.1 > 0 }) else { return nil }
        func npv(_ r: Double) -> Double {
            flows.map { $0.1 / pow(1 + r, $0.0.timeIntervalSince(t0) / (365.25 * 86_400)) }.reduce(0, +)
        }
        var lo = -0.99, hi = 10.0
        guard npv(lo).sign != npv(hi).sign else { return nil }
        for _ in 0..<200 {
            let mid = (lo + hi) / 2
            if npv(mid).sign == npv(lo).sign { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }
}
