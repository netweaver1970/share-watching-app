// SPDX-License-Identifier: Apache-2.0
// Target allocation: holdings grouped into parts of the portfolio (US shares, Europe, gold, cash…),
// each with a target share, and what-if scenarios on top: prices moving, money added or taken out,
// and buying (or buying and selling) towards the targets.
import Foundation

/// A part of the portfolio with a target share of the total.
public struct AllocationGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Percent of the total; targets are scaled to add up to 100.
    public var target: Double
    /// Instrument.id of the holdings in this group. A holding counts in the first group that lists it.
    public var members: [String]
    /// The cash account's balance counts in this group (the first group that says so).
    public var includesCash: Bool
    /// Held outside the app (a savings account, gold coins…), in the base currency.
    public var outside: Double
    /// What the money held elsewhere is, for the asset split and risk profile.
    public var outsideClass: AssetClass

    public init(id: String = UUID().uuidString, name: String, target: Double = 0, members: [String] = [],
                includesCash: Bool = false, outside: Double = 0, outsideClass: AssetClass = .cash) {
        self.outsideClass = outsideClass
        self.id = id
        self.name = name
        self.target = target
        self.members = members
        self.includesCash = includesCash
        self.outside = outside
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        target = try c.decodeIfPresent(Double.self, forKey: .target) ?? 0
        members = try c.decodeIfPresent([String].self, forKey: .members) ?? []
        includesCash = try c.decodeIfPresent(Bool.self, forKey: .includesCash) ?? false
        outside = try c.decodeIfPresent(Double.self, forKey: .outside) ?? 0
        outsideClass = (try? c.decodeIfPresent(AssetClass.self, forKey: .outsideClass)) ?? Self.guessClass(name)
    }
}

extension AllocationGroup {
    /// What money held elsewhere for a group probably is, from its name ("Gold" → gold); cash otherwise.
    public static func guessClass(_ name: String) -> AssetClass {
        // Only a name that clearly says gold, bonds or cash; a share index name stays cash.
        let m = AssetMix.guess(Instrument(symbol: "", name: name, providerID: ""))
        for c in [AssetClass.gold, .bonds] where m[c] == 100 { return c }
        return .cash
    }
}

/// A what-if: prices move, money comes in or goes out, and what is done with it.
public struct AllocationScenario: Hashable, Sendable {
    public enum Mode: String, CaseIterable, Identifiable, Sendable {
        case keep = "Keep it as cash"
        case buyTowardsTargets = "Buy towards the targets, no selling"
        case rebalance = "Rebalance fully: buy and sell"
        public var id: String { rawValue }
    }

    /// Price change in percent, by line id (a group's id, or `Allocation.unassignedID`).
    public var moves: [String: Double] = [:]
    /// Added (or, negative, taken out), in the base currency.
    public var newMoney: Double = 0
    public var mode: Mode = .keep
    /// Other targets to try, by group id (percent); groups not listed keep their own.
    public var targets: [String: Double] = [:]

    public init(moves: [String: Double] = [:], newMoney: Double = 0, mode: Mode = .keep, targets: [String: Double] = [:]) {
        self.moves = moves
        self.newMoney = newMoney
        self.mode = mode
        self.targets = targets
    }

    public var isEmpty: Bool { moves.values.allSatisfy { $0 == 0 } && newMoney == 0 && mode == .keep && targets.isEmpty }
}

public struct AllocationLine: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Now, in the base currency.
    public var value: Double
    /// Percent of the total now.
    public var weight: Double
    /// Target in percent (scaled so the targets add up to 100).
    public var target: Double
    /// The amount that would bring it exactly to target now (negative: above target).
    public var toTarget: Double
    /// After the scenario's price moves.
    public var moved: Double
    /// After the whole scenario.
    public var after: Double
    public var weightAfter: Double
    /// Target in the scenario (percent, scaled).
    public var targetAfter: Double
    /// The line that holds the cash account (its group, or the cash's own line).
    public var isCash = false
    public var drift: Double { weight - target }
    public var driftAfter: Double { weightAfter - targetAfter }
    /// Bought (positive) or sold (negative) in the scenario; on the cash line, money in or out.
    public var change: Double { after - moved }
}

public struct AllocationResult: Sendable {
    public var lines: [AllocationLine]
    public var total: Double
    public var totalAfter: Double
    /// What the groups' targets add up to before scaling (100 when they are complete).
    public var targetSum: Double
    public var scenarioTargetSum: Double
    /// Instrument ids listed in more than one group (counted in the first).
    public var overlaps: [String]
    /// Bought and sold: the cash line's change is money kept or spent, not a trade.
    public var bought: Double { lines.filter { !$0.isCash }.map { max(0, $0.change) }.reduce(0, +) }
    public var sold: Double { lines.filter { !$0.isCash }.map { max(0, -$0.change) }.reduce(0, +) }
    /// Money the scenario takes out that isn't there (more than the cash line, or more than everything).
    public var shortfall: Double
}

public enum Allocation {
    /// The line for holdings that are in no group.
    public static let unassignedID = "unassigned"
    /// The cash account's line when no group counts it.
    public static let cashID = "cash-unassigned"

    /// - Parameters:
    ///   - values: each holding's value in the base currency, by Instrument.id.
    ///   - cash: the cash account's balance in the base currency.
    public static func compute(groups allGroups: [AllocationGroup], values: [String: Double], cash: Double,
                               scenario: AllocationScenario = AllocationScenario()) -> AllocationResult {
        // A group id seen twice (a hand-edited file) or one of the reserved ids counts once / not at all.
        var seen: Set<String> = [unassignedID, cashID]
        let groups = allGroups.filter { seen.insert($0.id).inserted }
        // Each holding in the first group that lists it; the cash in the first group that takes it.
        var owner: [String: String] = [:], overlaps: [String] = []
        for g in groups {
            for m in g.members {
                if owner[m] == nil { owner[m] = g.id } else if owner[m] != g.id, !overlaps.contains(m) { overlaps.append(m) }
            }
        }
        // Without a group for it, the cash gets a line of its own: it is not mixed with holdings.
        let cashLine = groups.first { $0.includesCash }?.id ?? cashID
        var value: [String: Double] = [:]
        for g in groups { value[g.id] = g.outside }
        var unassigned = 0.0
        for (id, v) in values {
            if let o = owner[id] { value[o, default: 0] += v } else { unassigned += v }
        }
        value[cashLine, default: 0] += cash

        var ids = groups.map(\.id)
        var names = Dictionary(groups.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        if abs(unassigned) > 0.005 {
            ids.append(unassignedID)
            value[unassignedID] = unassigned
            names[unassignedID] = "Not in a group"
        }
        func addCashLine() {
            guard cashLine == cashID, !ids.contains(cashID) else { return }
            ids.append(cashID)
            names[cashID] = "Cash (in no group)"
            value[cashID] = value[cashID] ?? 0
        }
        if cashLine == cashID && abs(cash) > 0.005 { addCashLine() }
        let rawTargets = Dictionary(groups.map { ($0.id, max(0, $0.target)) }, uniquingKeysWith: { a, _ in a })
        let rawScenario = Dictionary(groups.map { ($0.id, max(0, scenario.targets[$0.id] ?? $0.target)) }, uniquingKeysWith: { a, _ in a })
        func scaled(_ t: [String: Double]) -> (targets: [String: Double], sum: Double) {
            let sum = t.values.reduce(0, +)
            return (t.mapValues { sum > 0 ? $0 / sum * 100 : 0 }, sum)
        }
        let (targets, targetSum) = scaled(rawTargets)
        let (scenarioTargets, scenarioSum) = scaled(rawScenario)
        let money = scenario.newMoney
        let mode = scenarioSum > 0 ? scenario.mode : .keep
        if mode == .keep && money != 0 { addCashLine() }

        let total = ids.map { value[$0] ?? 0 }.reduce(0, +)
        // 1. Prices move (a fall of more than 100% leaves nothing).
        var moved: [String: Double] = [:]
        for id in ids {
            let v = value[id] ?? 0
            moved[id] = v * max(0, 1 + (scenario.moves[id] ?? 0) / 100)
        }
        // 2. Money in or out, and what is done with it. Without targets there is nothing to buy
        // or sell towards, so the money stays cash whatever the mode.
        var after = moved
        var shortfall = 0.0
        let movedTotal = ids.map { moved[$0] ?? 0 }.reduce(0, +)
        switch mode {
        case .keep:
            if money > 0 {
                after[cashLine, default: 0] += money
            } else if money < 0 {
                // Only what the cash line holds can be taken out; an overdraft stays as it is.
                let available = max(0, after[cashLine] ?? 0)
                let take = min(-money, available)
                after[cashLine, default: 0] -= take
                shortfall = -money - take
            }
        case .buyTowardsTargets:
            if money > 0 {
                let plan = Rebalancer.plan(ids.map { RebalanceHolding(id: $0, value: moved[$0] ?? 0, target: scenarioTargets[$0] ?? 0) }, cash: money)
                for l in plan { after[l.id] = (moved[l.id] ?? 0) + l.buy }
            } else if money < 0 {
                let positive = ids.map { max(0, moved[$0] ?? 0) }.reduce(0, +)
                let sells = sellTowards(ids.map { ($0, max(0, moved[$0] ?? 0), scenarioTargets[$0] ?? 0) }, amount: min(-money, positive))
                for (id, s) in sells { after[id] = (moved[id] ?? 0) - s }
                shortfall = max(0, -money - positive)
            }
        case .rebalance:
            let end = movedTotal + money
            if end < 0 { shortfall = -end }
            for id in ids { after[id] = max(0, end) * (scenarioTargets[id] ?? 0) / 100 }
        }
        let totalAfter = ids.map { after[$0] ?? 0 }.reduce(0, +)
        let lines = ids.map { id -> AllocationLine in
            let v = value[id] ?? 0, a = after[id] ?? 0, t = targets[id] ?? 0
            return AllocationLine(id: id, name: names[id] ?? id, value: v, weight: total > 0 ? v / total * 100 : 0, target: t,
                                  toTarget: total * t / 100 - v, moved: moved[id] ?? 0, after: a,
                                  weightAfter: totalAfter > 0 ? a / totalAfter * 100 : 0, targetAfter: scenarioTargets[id] ?? 0,
                                  isCash: id == cashLine)
        }
        return AllocationResult(lines: lines, total: total, totalAfter: totalAfter, targetSum: targetSum,
                                scenarioTargetSum: scenarioSum, overlaps: overlaps, shortfall: shortfall)
    }

    /// Takes `amount` out, from what is furthest above target first: finds the level L with
    /// Σ max(0, vᵢ − tᵢ·L) = amount (tᵢ as fractions), so lines without a target go first.
    static func sellTowards(_ lines: [(id: String, value: Double, target: Double)], amount: Double) -> [String: Double] {
        let total = lines.map(\.value).reduce(0, +)
        guard amount > 0, total > 0 else { return [:] }
        if amount >= total { return Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0.value) }) }
        func sold(_ L: Double) -> Double { lines.map { max(0, $0.value - $0.target / 100 * L) }.reduce(0, +) }
        // sold(0) = total ≥ amount; sold falls as L grows.
        var lo = 0.0, hi = total * 2 + 1
        while sold(hi) > amount && hi < 1e15 { hi *= 2 }
        for _ in 0..<100 {
            let mid = (lo + hi) / 2
            if sold(mid) > amount { lo = mid } else { hi = mid }
        }
        var out: [String: Double] = [:]
        for l in lines { out[l.id] = max(0, l.value - l.target / 100 * hi) }
        let s = out.values.reduce(0, +)
        if s > 0 { for k in out.keys { out[k]! *= amount / s } }
        return out
    }
}

// MARK: - Rebalancing over the groups

/// One group in a rebalance with new money: what it gets, and how that is split over its ETFs.
public struct GroupRebalanceLine: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var value: Double
    /// Percent of the total now, and the target (scaled), as on the Allocation pane.
    public var weight: Double
    public var target: Double
    public var buy: Double
    public var weightAfter: Double
    /// The group has ETFs to buy (cash, money held elsewhere and empty groups can't be bought).
    public var buyable: Bool
    /// The group's ETFs and what each gets.
    public var members: [RebalanceLine]
    public var drift: Double { weight - target }
}

public struct GroupRebalance: Sendable {
    public var groups: [GroupRebalanceLine]
    /// Per ETF, for the orders: weights and targets in percent of the whole total.
    public var lines: [RebalanceLine]
    /// Each ETF's share of its group's target (percent of the total): the per-ETF targets the groups imply.
    public var targets: [String: Double]
}

extension Allocation {
    /// New money over the groups first (most underweight first, no selling), then within each group over
    /// its ETFs, which share the group's target equally. Only groups with ETFs can be bought: cash, money
    /// held elsewhere and empty groups count in the total but get nothing, so all the money is invested.
    /// Buys smaller than `minOrder` are dropped and their share goes to the others.
    /// - Parameter canBuy: the ETFs that can be bought (with a price); nil for all. Others count but get nothing.
    public static func rebalance(groups allGroups: [AllocationGroup], values: [String: Double], cash: Double,
                                 newCash: Double, minOrder: Double = 0, canBuy: Set<String>? = nil) -> GroupRebalance {
        let r = compute(groups: allGroups, values: values, cash: cash)
        var seen: Set<String> = [unassignedID, cashID]
        let groups = allGroups.filter { seen.insert($0.id).inserted }
        // The ETFs each group owns: a holding listed twice belongs to the first group, as on the pane.
        var taken = Set<String>(), owned: [String: [String]] = [:]
        for g in groups {
            owned[g.id] = g.members.filter { taken.insert($0).inserted }
        }
        let byID = Dictionary(uniqueKeysWithValues: r.lines.map { ($0.id, $0) })
        func purchasable(_ id: String) -> Bool { canBuy?.contains(id) ?? true }
        let buyable = Set(groups.filter { (owned[$0.id] ?? []).contains(where: purchasable) }.map(\.id))
        // Unbuyable lines take part with a target of 0: they count in the values, not in the buying.
        let holdings = r.lines.map { RebalanceHolding(id: $0.id, value: $0.value, target: buyable.contains($0.id) ? $0.target : 0) }
        let plan = buyable.isEmpty || newCash <= 0 ? [] : Rebalancer.plan(holdings, cash: newCash, minOrder: minOrder)
        let buys = Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0.buy) })
        let after = r.total + buys.values.reduce(0, +)
        func pct(_ v: Double, _ of: Double) -> Double { of > 0 ? v / of * 100 : 0 }

        var out: [GroupRebalanceLine] = [], lines: [RebalanceLine] = [], targets: [String: Double] = [:]
        for g in groups {
            guard let l = byID[g.id] else { continue }
            let members = owned[g.id] ?? []
            let b = buys[g.id] ?? 0
            let each = members.isEmpty ? 0 : l.target / Double(members.count)
            var split: [String: Double] = [:]
            if b > 0 {
                for m in Rebalancer.plan(members.filter(purchasable).map { RebalanceHolding(id: $0, value: values[$0] ?? 0, target: 1) }, cash: b, minOrder: minOrder) {
                    split[m.id] = m.buy
                }
            }
            let ml = members.map { id -> RebalanceLine in
                let v = values[id] ?? 0, buy = split[id] ?? 0
                return RebalanceLine(id: id, value: v, weight: pct(v, r.total), target: each, buy: buy, weightAfter: pct(v + buy, after))
            }
            for id in members { targets[id] = each }
            lines += ml
            out.append(GroupRebalanceLine(id: g.id, name: g.name, value: l.value, weight: l.weight, target: l.target, buy: b,
                                          weightAfter: pct(l.value + b, after), buyable: buyable.contains(g.id), members: ml))
        }
        // Holdings and cash in no group: shown, never bought.
        for l in r.lines where l.id == unassignedID || l.id == cashID {
            out.append(GroupRebalanceLine(id: l.id, name: l.name, value: l.value, weight: l.weight, target: 0, buy: 0,
                                          weightAfter: pct(l.value, after), buyable: false, members: []))
        }
        return GroupRebalance(groups: out, lines: lines, targets: targets)
    }
}
