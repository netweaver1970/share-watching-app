// SPDX-License-Identifier: Apache-2.0
// Puts today's price in perspective: distance from the 52-week high and low and the 200-day
// average, the current drawdown, and how deep past drawdowns went and how long they took to recover.
import Foundation

public struct Drawdown: Hashable, Sendable, Identifiable {
    public var peakDate: Date
    public var peak: Double
    public var troughDate: Date
    public var trough: Double
    /// First close back at or above the peak; nil while still under water.
    public var recoveryDate: Date?
    public var id: Date { peakDate }
    /// Negative percent, e.g. -23.5.
    public var depth: Double { (trough / peak - 1) * 100 }
    public var daysDown: Int { Self.days(peakDate, troughDate) }
    public var daysToRecover: Int? { recoveryDate.map { Self.days(troughDate, $0) } }
    public var daysUnderWater: Int? { recoveryDate.map { Self.days(peakDate, $0) } }
    static func days(_ a: Date, _ b: Date) -> Int { Int((b.timeIntervalSince(a) / 86_400).rounded()) }
}

public struct MarketContext: Sendable {
    public var price: Double
    public var asOf: Date
    public var historyStart: Date
    public var high52: Double
    public var low52: Double
    public var sma200: Double?
    public var allTimeHigh: Double        // within the loaded history
    public var allTimeHighDate: Date
    public var drawdowns: [Drawdown]      // largest first
    public var fromHigh52: Double { (price / high52 - 1) * 100 }
    public var fromLow52: Double { (price / low52 - 1) * 100 }
    public var fromSMA200: Double? { sma200.map { (price / $0 - 1) * 100 } }
    public var currentDrawdown: Double { min(0, (price / allTimeHigh - 1) * 100) }
    /// How often past drawdowns reached at least today's depth (counting only finished ones).
    public var pastAtLeastThisDeep: Int { drawdowns.filter { $0.recoveryDate != nil && $0.depth <= currentDrawdown }.count }
}

public enum ContextAnalysis {
    /// Peak-to-trough declines of at least `threshold` percent (positive number), largest first.
    public static func drawdowns(_ bars: [Bar], threshold: Double = 10) -> [Drawdown] {
        guard var peak = bars.first else { return [] }
        var trough = peak
        var out: [Drawdown] = []
        func close(recovery: Date?) {
            let d = Drawdown(peakDate: peak.time, peak: peak.close, troughDate: trough.time, trough: trough.close, recoveryDate: recovery)
            if d.depth <= -threshold { out.append(d) }
        }
        for b in bars.dropFirst() {
            if b.close >= peak.close {
                if trough.close < peak.close { close(recovery: b.time) }
                peak = b
                trough = b
            } else if b.close < trough.close {
                trough = b
            }
        }
        if trough.close < peak.close { close(recovery: nil) }
        return out.sorted { $0.depth < $1.depth }
    }

    /// Context from daily bars, using `livePrice` (if any) as today's value.
    public static func context(_ bars: [Bar], livePrice: Double? = nil, now: Date = .now, threshold: Double = 10) -> MarketContext? {
        guard let last = bars.last, let first = bars.first else { return nil }
        let price = livePrice ?? last.close
        let yearAgo = now.addingTimeInterval(-365 * 86_400)
        let year = bars.filter { $0.time >= yearAgo }
        let yearCloses = year.map(\.close) + [price]
        let closes = bars.map(\.close)
        var sma: Double?
        if closes.count >= 199 {
            let window = Array(closes.suffix(livePrice == nil ? 200 : 199)) + (livePrice.map { [$0] } ?? [])
            sma = window.reduce(0, +) / Double(window.count)
        }
        let ath = bars.max { $0.close < $1.close }!
        let athPrice = max(ath.close, price)
        return MarketContext(price: price, asOf: livePrice == nil ? last.time : now, historyStart: first.time,
                             high52: max(yearCloses.max()!, year.map(\.high).max() ?? 0),
                             low52: min(yearCloses.min()!, year.map(\.low).min() ?? .infinity),
                             sma200: sma, allTimeHigh: athPrice, allTimeHighDate: price > ath.close ? now : ath.time,
                             drawdowns: drawdowns(bars, threshold: threshold))
    }
}
