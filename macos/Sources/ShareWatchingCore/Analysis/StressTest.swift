// SPDX-License-Identifier: Apache-2.0
// Today's portfolio replayed through past market falls: each holding moves as its own price did
// then, or, for a fund too young to have lived through it, as the index it follows (a proxy, said
// so). How deep the whole fell, when it was lowest and how long it took to get back. A replay of
// the past with today's mix, not a forecast.
import Foundation

public struct StressScenario: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// The market's high before the fall, and its low (the S&P 500's dates).
    public var start: Date
    public var end: Date
    public var about: String

    static func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.utcGregorian.date(from: DateComponents(year: y, month: m, day: d))!
    }

    public static let all: [StressScenario] = [
        StressScenario(id: "dotcom", name: "Dot-com crash 2000–2002", start: day(2000, 3, 24), end: day(2002, 10, 9),
                       about: "Technology shares fell for two and a half years."),
        StressScenario(id: "gfc", name: "Financial crisis 2007–2009", start: day(2007, 10, 9), end: day(2009, 3, 9),
                       about: "Banks failed; shares worldwide roughly halved."),
        StressScenario(id: "euro", name: "Euro crisis 2011", start: day(2011, 4, 29), end: day(2011, 10, 3),
                       about: "Government debt worries in southern Europe."),
        StressScenario(id: "2018", name: "End of 2018", start: day(2018, 9, 20), end: day(2018, 12, 24),
                       about: "Rising US interest rates and trade disputes."),
        StressScenario(id: "covid", name: "COVID crash 2020", start: day(2020, 2, 19), end: day(2020, 3, 23),
                       about: "The fastest fall on record, and a quick recovery."),
        StressScenario(id: "2022", name: "Inflation and rates 2022", start: day(2022, 1, 3), end: day(2022, 10, 12),
                       about: "Shares and bonds fell together as interest rates rose."),
    ]
}

/// One holding: what it is worth now and the daily prices it moves with (its own, or a proxy's).
public struct StressHolding: Sendable {
    public var id: String
    public var value: Double
    public var bars: [Bar]
    /// Cash: keeps its value (no prices needed).
    public var isCash: Bool
    /// The index used when the fund's own prices don't reach back (its name).
    public var proxy: String?

    public init(id: String, value: Double, bars: [Bar], proxy: String? = nil, isCash: Bool = false) {
        self.id = id
        self.value = value
        self.bars = bars
        self.isCash = isCash
        self.proxy = proxy
    }
}

public struct StressResult: Sendable, Identifiable {
    public var scenario: StressScenario
    /// The lowest point against the start, percent (negative), and in money.
    public var fall: Double
    public var fallValue: Double
    public var trough: Date
    /// First day back at the start value; nil when not within the data.
    public var recovered: Date?
    /// The value replayed (holdings with prices for the period) and what was left out.
    public var covered: Double
    public var missing: [String]
    /// Holdings that moved with a proxy index: id → index name.
    public var proxies: [String: String]
    public var id: String { scenario.id }
    public var monthsToRecover: Int? {
        recovered.map { Int(($0.timeIntervalSince(trough) / (30.44 * 86_400)).rounded()) }
    }
}

public enum StressTest {
    /// The index a fund follows, guessed from its name: what stands in for its own prices before it existed.
    public static func proxy(for inst: Instrument) -> String? {
        let n = " " + inst.name.lowercased() + " "
        let rules: [([String], String)] = [
            (["s&p 500", "s&p500", "sp 500", "sp500"], "sp500"), (["nasdaq 100", "nasdaq-100", "nasdaq100"], "nasdaq100"),
            (["stoxx europe 600", "stoxx 600", "europe 600"], "stoxx600"), (["euro stoxx 50", "eurostoxx 50", "stoxx 50"], "stoxx50"),
            (["dax"], "dax"), (["cac 40", "cac40"], "cac40"), (["aex"], "aex"), (["bel 20", "bel20"], "bel20"),
            (["ftse 100"], "ftse100"), (["nikkei"], "nikkei"), (["dow jones"], "dow"), (["russell 2000"], "russell2000"),
            // Broad world funds: mostly US shares, the S&P 500 is the nearest long history in the list.
            (["msci world", "ftse all-world", "all-world", "all world", "acwi", " world "], "sp500"),
        ]
        return rules.first { $0.0.contains(where: n.contains) }?.1
    }

    /// The last close at or before `d` (within 10 days), from bars sorted by time.
    static func close(_ bars: [Bar], at d: Date) -> Double? {
        guard let b = bars.last(where: { $0.time <= d }), d.timeIntervalSince(b.time) <= 10 * 86_400, b.close > 0 else { return nil }
        return b.close
    }

    public static func run(_ s: StressScenario, holdings: [StressHolding]) -> StressResult? {
        var used: [(StressHolding, [Bar], Double)] = [], constant = 0.0, missing: [String] = [], proxies: [String: String] = [:]
        for h in holdings where h.value > 0 {
            if h.isCash { constant += h.value; continue }
            let b = h.bars.filter { $0.close > 0 }.sorted { $0.time < $1.time }
            guard let base = close(b, at: s.start) else { missing.append(h.id); continue }
            used.append((h, b, base))
            if let p = h.proxy { proxies[h.id] = p }
        }
        guard !used.isEmpty else { return nil }
        let startValue = constant + used.map(\.0.value).reduce(0, +)
        // Every day any of them has a price, from the start to the end of the data.
        let days = Set(used.flatMap { $0.1.filter { $0.time > s.start }.map { Calendar.utcGregorian.startOfDay(for: $0.time) } }).sorted()
        var cursor = used.map { _ in 0 }
        var lastClose = used.map(\.2)
        var path: [(Date, Double)] = []
        for d in days {
            let endOfDay = d.addingTimeInterval(86_399)
            for k in used.indices {
                let b = used[k].1
                while cursor[k] < b.count, b[cursor[k]].time <= endOfDay {
                    if b[cursor[k]].time > s.start { lastClose[k] = b[cursor[k]].close }
                    cursor[k] += 1
                }
            }
            path.append((d, constant + used.indices.map { used[$0].0.value * lastClose[$0] / used[$0].2 }.reduce(0, +)))
        }
        // The lowest point within the fall, then the first day back at the start value.
        let inFall = path.filter { $0.0 <= s.end.addingTimeInterval(86_399) }
        let low = inFall.min { $0.1 < $1.1 }
        let lowest = min(startValue, low?.1 ?? startValue)
        let trough = low.map { $0.1 < startValue ? $0.0 : s.start } ?? s.start
        let recovered = lowest < startValue ? path.first { $0.0 > trough && $0.1 >= startValue - 1e-9 }?.0 : nil
        return StressResult(scenario: s, fall: (lowest / startValue - 1) * 100, fallValue: lowest - startValue, trough: trough,
                            recovered: recovered, covered: startValue, missing: missing, proxies: proxies)
    }
}
