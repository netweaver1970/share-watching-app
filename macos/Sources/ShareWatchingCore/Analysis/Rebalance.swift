// SPDX-License-Identifier: Apache-2.0
// Rebalancing with new cash only: selling would cost stock exchange tax, commission and maybe
// capital gains tax, so new money goes to the holdings that are furthest below target first.
import Foundation

public struct RebalanceHolding: Hashable, Sendable {
    public var id: String
    public var value: Double
    /// Target weight in percent; targets are scaled to add up to 100.
    public var target: Double
    public init(id: String, value: Double, target: Double) {
        self.id = id
        self.value = value
        self.target = target
    }
}

public struct RebalanceLine: Hashable, Sendable, Identifiable {
    public var id: String
    public var value: Double
    public var weight: Double       // percent now
    public var target: Double       // percent, scaled
    public var buy: Double          // amount to buy with the new cash
    public var weightAfter: Double  // percent after the buys
    public var drift: Double { weight - target }
}

public enum Rebalancer {
    /// Splits `cash` over the holdings so the weights end as close to target as buying alone allows
    /// (water-filling: the most underweight holdings are topped up first). Buys smaller than
    /// `minOrder` are dropped and their share goes to the others, since each order costs commission.
    public static func plan(_ holdings: [RebalanceHolding], cash: Double, minOrder: Double = 0) -> [RebalanceLine] {
        let sumT = holdings.map(\.target).reduce(0, +)
        guard sumT > 0 else { return [] }
        let t = Dictionary(uniqueKeysWithValues: holdings.map { ($0.id, $0.target / sumT) })
        let value = holdings.map(\.value).reduce(0, +)
        var eligible = Set(holdings.filter { $0.target > 0 }.map(\.id))
        var buys: [String: Double] = [:]
        if cash > 0 {
            while true {
                buys = waterFill(holdings.filter { eligible.contains($0.id) }, weights: t, cash: cash)
                let tiny = buys.filter { $0.value > 0 && $0.value < minOrder }
                guard !tiny.isEmpty, eligible.count > 1 else { break }
                // Drop the smallest tiny order and try again.
                eligible.remove(tiny.min { $0.value < $1.value }!.key)
            }
        }
        let after = value + buys.values.reduce(0, +)
        return holdings.map { h in
            let b = buys[h.id] ?? 0
            return RebalanceLine(id: h.id, value: h.value, weight: value > 0 ? h.value / value * 100 : 0,
                                 target: t[h.id]! * 100, buy: b, weightAfter: after > 0 ? (h.value + b) / after * 100 : 0)
        }
    }

    /// Find the level L with Σ max(0, wᵢ·L − vᵢ) = cash and buy up to it.
    static func waterFill(_ hs: [RebalanceHolding], weights: [String: Double], cash: Double) -> [String: Double] {
        let w = hs.map { weights[$0.id]! }
        let wSum = w.reduce(0, +)
        guard wSum > 0 else { return [:] }
        func spend(_ L: Double) -> Double { zip(hs, w).map { max(0, $1 * L - $0.value) }.reduce(0, +) }
        var lo = 0.0, hi = (hs.map(\.value).reduce(0, +) + cash) / wSum * 2 + 1
        while spend(hi) < cash { hi *= 2 }
        for _ in 0..<100 {
            let mid = (lo + hi) / 2
            if spend(mid) < cash { lo = mid } else { hi = mid }
        }
        var out: [String: Double] = [:]
        for (h, wi) in zip(hs, w) { out[h.id] = max(0, wi * hi - h.value) }
        // Remove the bisection's rounding so the buys add up to the cash exactly.
        let total = out.values.reduce(0, +)
        if total > 0 { for k in out.keys { out[k]! *= cash / total } }
        return out
    }
}
