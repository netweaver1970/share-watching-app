// SPDX-License-Identifier: Apache-2.0
// Builds coarser bars locally, so a provider only has to serve a few intervals.
import Foundation

public enum BarAggregator {
    /// The coarsest supported interval that can build `target` (finer intervals cost more requests).
    public static func bestSource(for target: BarInterval, available: Set<BarInterval>) -> BarInterval? {
        available
            .filter { $0.seconds < target.seconds && canBuild(target, from: $0) }
            .max { $0.seconds < $1.seconds }
    }

    static func canBuild(_ target: BarInterval, from source: BarInterval) -> Bool {
        switch target {
        case .w1, .mn1: return true  // calendar buckets: any finer interval works
        case .d1: return true        // calendar day buckets
        default: return target.seconds.truncatingRemainder(dividingBy: source.seconds) == 0
        }
    }

    /// Buckets bars by interval. Intraday buckets are aligned to UTC epoch multiples;
    /// days, weeks (Monday start) and months use the given calendar.
    public static func aggregate(_ bars: [Bar], to interval: BarInterval, calendar: Calendar = .utcGregorian) -> [Bar] {
        var out: [Bar] = []
        var currentKey: Date?
        for b in bars where b.isValid {
            let key = bucketStart(b.time, interval: interval, calendar: calendar)
            if key == currentKey, var last = out.popLast() {
                last.high = max(last.high, b.high)
                last.low = min(last.low, b.low)
                last.close = b.close
                if let v = b.volume { last.volume = (last.volume ?? 0) + v }
                out.append(last)
            } else {
                currentKey = key
                out.append(Bar(time: key, open: b.open, high: b.high, low: b.low, close: b.close, volume: b.volume))
            }
        }
        return out
    }

    public static func bucketStart(_ t: Date, interval: BarInterval, calendar: Calendar) -> Date {
        switch interval {
        case .d1:
            return calendar.startOfDay(for: t)
        case .w1:
            return calendar.dateInterval(of: .weekOfYear, for: t)?.start ?? t
        case .mn1:
            return calendar.dateInterval(of: .month, for: t)?.start ?? t
        default:
            let s = interval.seconds
            return Date(timeIntervalSince1970: (t.timeIntervalSince1970 / s).rounded(.down) * s)
        }
    }

    /// Heikin Ashi transform of regular bars.
    public static func heikinAshi(_ bars: [Bar]) -> [Bar] {
        var out: [Bar] = []
        out.reserveCapacity(bars.count)
        for b in bars {
            let c = (b.open + b.high + b.low + b.close) / 4
            let o = out.last.map { ($0.open + $0.close) / 2 } ?? (b.open + b.close) / 2
            out.append(Bar(time: b.time, open: o, high: max(b.high, o, c), low: min(b.low, o, c), close: c, volume: b.volume))
        }
        return out
    }
}

public extension Calendar {
    static let utcGregorian: Calendar = {
        var c = Calendar(identifier: .iso8601)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
}
