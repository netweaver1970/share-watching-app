// SPDX-License-Identifier: Apache-2.0
// What a regular buying plan loses to costs, by how often you buy: every month, every two or three
// months, twice a year or once a year; each round spread over all the funds or put into one. Fixed
// and minimum fees weigh on small orders; the stock exchange tax (TOB), the spread and currency
// conversion are a percentage whatever the size. Buying less often saves fees but leaves money
// waiting: both are shown. Plain arithmetic on the tariffs, no forecast.
import Foundation

public struct RhythmOption: Hashable, Sendable, Identifiable {
    /// Months between purchases.
    public var months: Int
    /// Each round spread over every fund (true) or put into one fund (false).
    public var spread: Bool
    public var ordersPerYear: Int
    /// The typical order (the largest one when spread).
    public var orderSize: Double
    public var costPerYear: Double
    /// Of what is invested in a year.
    public var costPercent: Double
    /// The months money waits on average before it is invested.
    public var averageWait: Double
    /// False when the tariff has no price for one of the venues (that part is left out).
    public var complete: Bool
    public var id: String { "\(months)-\(spread)" }

    public var label: String {
        switch months {
        case 1: "Every month"
        case 12: "Once a year"
        case 6: "Twice a year"
        default: "Every \(months) months"
        }
    }
}

public enum BuyingRhythm {
    public static let cadences = [1, 2, 3, 6, 12]

    /// - Parameters:
    ///   - monthly: the amount put aside each month.
    ///   - funds: the funds bought and their share of each purchase (any scale; normalised here).
    public static func options(monthly: Double, funds: [(Instrument, Double)], tariff: BrokerTariff,
                               info: (Instrument) -> InstrumentCostInfo, cadences: [Int] = cadences) -> [RhythmOption] {
        let total = funds.map(\.1).filter { $0 > 0 }.reduce(0, +)
        guard monthly > 0, total > 0 else { return [] }
        let parts = funds.filter { $0.1 > 0 }.map { ($0.0, $0.1 / total) }
        func cost(_ inst: Instrument, _ amount: Double) -> OrderCost {
            CostCalculator.cost(amount: amount, side: .buy, symbol: inst.symbol, currency: inst.currency, tariff: tariff, info: info(inst))
        }
        var out: [RhythmOption] = []
        for m in cadences where m > 0 {
            let round = monthly * Double(m)
            let rounds = 12 / Double(m)
            // Spread: every fund in every round.
            let spreadCosts = parts.map { cost($0.0, round * $0.1) }
            let spreadRound = spreadCosts.map(\.total).reduce(0, +)
            out.append(RhythmOption(months: m, spread: true, ordersPerYear: Int((rounds * Double(parts.count)).rounded()),
                                    orderSize: round * (parts.map(\.1).max() ?? 1), costPerYear: spreadRound * rounds,
                                    costPercent: spreadRound / round * 100, averageWait: Double(m - 1) / 2,
                                    complete: spreadCosts.allSatisfy(\.complete)))
            // One fund per round, taking turns in proportion to the shares.
            if parts.count > 1 {
                let oneCosts = parts.map { (cost($0.0, round), $0.1) }
                let oneRound = oneCosts.map { $0.0.total * $0.1 }.reduce(0, +)
                out.append(RhythmOption(months: m, spread: false, ordersPerYear: Int(rounds.rounded()), orderSize: round,
                                        costPerYear: oneRound * rounds, costPercent: oneRound / round * 100,
                                        averageWait: Double(m - 1) / 2, complete: oneCosts.allSatisfy(\.0.complete)))
            }
        }
        return out
    }

    /// The part of the costs that is a fixed percentage whatever the order size (TOB, spread,
    /// currency conversion), in percent: no rhythm gets below it.
    public static func floorPercent(funds: [(Instrument, Double)], tariff: BrokerTariff, info: (Instrument) -> InstrumentCostInfo) -> Double {
        let total = funds.map(\.1).filter { $0 > 0 }.reduce(0, +)
        guard total > 0 else { return 0 }
        return funds.filter { $0.1 > 0 }.map { inst, w in
            let c = CostCalculator.cost(amount: 100_000, side: .buy, symbol: inst.symbol, currency: inst.currency, tariff: tariff, info: info(inst))
            return (c.tob + (c.fx ?? 0) + c.spread) / 100_000 * 100 * w / total
        }.reduce(0, +)
    }
}
