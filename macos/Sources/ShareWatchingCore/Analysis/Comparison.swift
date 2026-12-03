// SPDX-License-Identifier: Apache-2.0
// Several instruments on one scale (100 at a common start) with return, risk and how closely
// each follows a reference, e.g. SPYL vs CSPX vs an equal-weight fund.
import Foundation

public struct ComparePoint: Hashable, Sendable {
    public var date: Date
    public var value: Double
}

public struct CompareStats: Hashable, Sendable {
    public var totalReturn: Double            // percent
    public var annualReturn: Double?          // percent a year, when the span is at least ~a year
    public var volatility: Double?            // annualised, percent
    public var maxDrawdown: Double            // negative percent
    /// Against the reference series: difference in annual return (percent points) and correlation of daily returns.
    public var differenceToReference: Double?
    public var correlation: Double?
}

public enum Comparison {
    static func day(_ d: Date) -> Date { Calendar.utcGregorian.startOfDay(for: d) }

    /// The first date every series has data for, not before `from`.
    public static func commonStart(_ series: [[Bar]], from: Date) -> Date? {
        let firsts = series.compactMap { $0.first(where: { $0.time >= from })?.time }
        guard firsts.count == series.count, !series.isEmpty else { return nil }
        return firsts.max()
    }

    /// Each series rebased to 100 at `start`.
    public static func normalized(_ bars: [Bar], start: Date) -> [ComparePoint] {
        let from = bars.drop { $0.time < start }
        guard let base = from.first?.close, base > 0 else { return [] }
        return from.map { ComparePoint(date: $0.time, value: $0.close / base * 100) }
    }

    public static func stats(_ points: [ComparePoint], reference: [ComparePoint]? = nil) -> CompareStats? {
        guard let first = points.first, let last = points.last, points.count > 1 else { return nil }
        let total = (last.value / first.value - 1) * 100
        let years = last.date.timeIntervalSince(first.date) / (365.25 * 86_400)
        let annual = years >= 0.95 ? (pow(last.value / first.value, 1 / years) - 1) * 100 : nil
        let r = returns(points)
        var vol: Double?
        if r.count > 20 {
            let m = r.map(\.1).reduce(0, +) / Double(r.count)
            let v = r.map { ($0.1 - m) * ($0.1 - m) }.reduce(0, +) / Double(r.count - 1)
            vol = sqrt(v * 252) * 100
        }
        var peak = first.value, mdd = 0.0
        for p in points { peak = max(peak, p.value); mdd = min(mdd, (p.value / peak - 1) * 100) }

        var diff: Double?, corr: Double?
        if let reference, let refStats = reference.count > 1 ? stats(reference) : nil {
            if let a = annual, let b = refStats.annualReturn { diff = a - b } else { diff = total - refStats.totalReturn }
            let byDay = Dictionary(returns(reference).map { (day($0.0), $0.1) }, uniquingKeysWith: { a, _ in a })
            let pairs = r.compactMap { x in byDay[day(x.0)].map { (x.1, $0) } }
            if pairs.count > 20 { corr = correlation(pairs) }
        }
        return CompareStats(totalReturn: total, annualReturn: annual, volatility: vol, maxDrawdown: mdd,
                            differenceToReference: diff, correlation: corr)
    }

    static func returns(_ p: [ComparePoint]) -> [(Date, Double)] {
        zip(p, p.dropFirst()).map { ($1.date, log($1.value / $0.value)) }
    }

    static func correlation(_ pairs: [(Double, Double)]) -> Double? {
        let n = Double(pairs.count)
        let mx = pairs.map(\.0).reduce(0, +) / n, my = pairs.map(\.1).reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (x, y) in pairs { sxy += (x - mx) * (y - my); sxx += (x - mx) * (x - mx); syy += (y - my) * (y - my) }
        guard sxx > 0, syy > 0 else { return nil }
        return sxy / sqrt(sxx * syy)
    }
}
