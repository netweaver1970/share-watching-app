// SPDX-License-Identifier: Apache-2.0
// Belgian capital gains tax on financial assets (from 1 January 2026), as this app models it:
// 10% on the net realised gain of a calendar year above a yearly exemption of €10,000 per
// taxpayer, which grows by up to €1,000 for each year it is not used, to at most €15,000.
// Losses in the same year offset gains. Every parameter is editable because the rules are new;
// check the figures with FOD Financiën or your bank before relying on them.
import Foundation

public struct CapitalGainsRules: Codable, Hashable, Sendable {
    public var rate: Double = 0.10
    public var baseExemption: Double = 10_000
    public var carryForwardPerYear: Double = 1_000
    public var maxExemption: Double = 15_000
    public var firstYear: Int = 2026
    /// Taxpayers sharing the account (each has an exemption); gains are split evenly.
    public var taxpayers: Int = 1

    public init() {}
}

public struct TaxYear: Hashable, Identifiable, Sendable {
    public var year: Int
    public var gains: Double        // sum of positive taxable gains
    public var losses: Double       // sum of losses, as a positive number
    public var exemption: Double    // available this year, all taxpayers together
    public var id: Int { year }
    public var net: Double { gains - losses }
    public var taxable: Double { max(0, net - exemption) }
    /// Exemption left to use this year.
    public var headroom: Double { max(0, exemption - max(0, net)) }
}

public enum CapitalGainsTax {
    public static func years(_ sales: [RealisedSale], rules: CapitalGainsRules, through lastYear: Int,
                             calendar: Calendar = .utcGregorian) -> [TaxYear] {
        guard lastYear >= rules.firstYear else { return [] }
        var byYear: [Int: (gains: Double, losses: Double)] = [:]
        for s in sales {
            let y = calendar.component(.year, from: s.date)
            guard y >= rules.firstYear else { continue }
            let g = s.taxableGain
            if g >= 0 { byYear[y, default: (0, 0)].gains += g } else { byYear[y, default: (0, 0)].losses += -g }
        }
        let n = Double(max(1, rules.taxpayers))
        var bonus = 0.0  // per taxpayer
        var out: [TaxYear] = []
        for y in rules.firstYear...lastYear {
            let ex = min(rules.maxExemption, rules.baseExemption + bonus)
            let row = TaxYear(year: y, gains: byYear[y]?.gains ?? 0, losses: byYear[y]?.losses ?? 0, exemption: ex * n)
            out.append(row)
            // Unused exemption carries forward, at most carryForwardPerYear a year, up to the maximum.
            let unusedPerPerson = row.headroom / n
            bonus = min(rules.maxExemption - rules.baseExemption, min(unusedPerPerson, bonus + rules.carryForwardPerYear))
        }
        return out
    }

    public static func tax(_ year: TaxYear, rules: CapitalGainsRules) -> Double { year.taxable * rules.rate }

    /// Tax a Belgian broker withholds at sale (10% of each positive gain), before any exemption.
    public static func withheld(_ year: TaxYear, rules: CapitalGainsRules) -> Double { year.gains * rules.rate }

    /// The taxable gain of selling `quantity` units at `price` from these lots, oldest first, on `date`.
    public static func gain(selling quantity: Double, at price: Double, fees: Double = 0, lots: [Lot], on date: Date = .now) -> Double {
        var remaining = quantity, cost = 0.0
        for l in lots where remaining > 0 {
            let take = min(remaining, l.quantity)
            cost += take * l.taxUnit(on: date)
            remaining -= take
        }
        return quantity * price - fees - cost
    }

    /// The most whole units that can be sold at `price` with the taxable gain staying within
    /// `headroom`. All units when the position is at a loss overall.
    public static func taxFreeUnits(lots: [Lot], price: Double, headroom: Double, on date: Date = .now) -> Double {
        // Selling k units takes them oldest first, so the gain is linear inside each lot but not
        // monotonic overall (a lot bought high lowers it). Find the largest k with gain(k) ≤ headroom.
        var best = 0.0
        var k0 = 0.0, g0 = 0.0  // units and gain at the start of the lot
        for l in lots {
            let slope = price - l.taxUnit(on: date)
            let k1 = k0 + l.quantity
            var k: Double
            if slope <= 0 {
                k = k1  // gain falls or stays across this lot: its end is the best point in it
                if g0 + slope * l.quantity > headroom { k = -1 }
            } else {
                k = min(k1, k0 + (headroom - g0) / slope)
                if k < k0 { k = -1 }
            }
            if k >= 0 {
                let whole = k.rounded(.down)
                if whole >= k0.rounded(.up) || gain(selling: whole, at: price, lots: lots, on: date) <= headroom { best = max(best, whole) }
            }
            g0 += slope * l.quantity
            k0 = k1
        }
        return best
    }
}
