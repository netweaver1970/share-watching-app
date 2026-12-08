// SPDX-License-Identifier: Apache-2.0
// What the past says about holding something for a while: over every 1-, 3-, 5- and 10-year stretch
// in the price history, how often it ended lower, and the worst, middle and best result per year;
// and how often declines came, how deep and how long they took to recover. It describes the
// history loaded (prices only: dividends paid out are not in it), not what will happen.
import Foundation

public struct HorizonOdds: Hashable, Sendable, Identifiable {
    public var years: Int
    /// Stretches measured (one starting every week); they overlap.
    public var stretches: Int
    /// Stretches that do not overlap in the history: how much evidence there really is.
    public var independent: Int
    /// Share of stretches that ended lower, 0…1.
    public var lossShare: Double
    /// Per year, in percent.
    public var worst: Double
    public var median: Double
    public var best: Double
    public var worstStart: Date
    public var id: Int { years }
}

public struct DeclineOdds: Hashable, Sendable {
    public var threshold: Double
    public var count: Int
    public var perYear: Double
    public var medianDepth: Double?
    /// From the trough back to the old high, recovered ones only.
    public var medianDaysToRecover: Int?
    public var longestUnderWater: Int?
}

public enum HistoricalOdds {
    public static let horizons = [1, 3, 5, 10]

    /// The odds for each horizon the history is long enough for (at least the horizon plus a
    /// year, so there is more than one stretch).
    public static func horizons(_ bars: [Bar], horizons: [Int] = horizons) -> [HorizonOdds] {
        let b = bars.filter { $0.close > 0 }.sorted { $0.time < $1.time }
        guard let first = b.first, let last = b.last else { return [] }
        let span = last.time.timeIntervalSince(first.time) / (365.25 * 86_400)
        let cal = Calendar.utcGregorian
        var out: [HorizonOdds] = []
        for y in horizons where span >= Double(y) + 1 {
            var results: [(Double, Date)] = []
            var j = 0
            var lastStart: Date?
            for i in b.indices {
                // One stretch starting each week.
                if let s = lastStart, b[i].time.timeIntervalSince(s) < 7 * 86_400 { continue }
                guard let end = cal.date(byAdding: .year, value: y, to: b[i].time) else { continue }
                if j < i { j = i }
                while j < b.count, b[j].time < end { j += 1 }
                guard j < b.count, b[j].time.timeIntervalSince(end) < 10 * 86_400 else { break }
                lastStart = b[i].time
                let total = b[j].close / b[i].close
                results.append(((pow(total, 1 / Double(y)) - 1) * 100, b[i].time))
            }
            guard results.count >= 2 else { continue }
            let sorted = results.map(\.0).sorted()
            let worst = results.min { $0.0 < $1.0 }!
            out.append(HorizonOdds(years: y, stretches: results.count, independent: max(1, Int(span / Double(y))),
                                   lossShare: Double(results.filter { $0.0 < 0 }.count) / Double(results.count),
                                   worst: sorted.first!, median: sorted[sorted.count / 2], best: sorted.last!,
                                   worstStart: worst.1))
        }
        return out
    }

    public static func declines(_ bars: [Bar], threshold: Double) -> DeclineOdds {
        let d = ContextAnalysis.drawdowns(bars, threshold: threshold)
        let years = bars.count > 1 ? bars.last!.time.timeIntervalSince(bars.first!.time) / (365.25 * 86_400) : 0
        func median<T: Comparable>(_ v: [T]) -> T? { v.isEmpty ? nil : v.sorted()[v.count / 2] }
        return DeclineOdds(threshold: threshold, count: d.count, perYear: years > 0 ? Double(d.count) / years : 0,
                           medianDepth: median(d.map(\.depth)), medianDaysToRecover: median(d.compactMap(\.daysToRecover)),
                           longestUnderWater: d.compactMap(\.daysUnderWater).max())
    }
}
