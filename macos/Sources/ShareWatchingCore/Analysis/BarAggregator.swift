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

    /// Renko bricks: a new brick each time the close moves a full box beyond the last brick
    /// (two boxes to turn). Each brick's time is when it started forming; volume is summed.
    /// `box` ≤ 0 uses the 14-bar ATR of the last bar.
    public static func renko(_ bars: [Bar], box: Double) -> (bricks: [Bar], box: Double) {
        guard let first = bars.first else { return ([], box) }
        var size = box
        if !(size > 0) { size = Indicators.atr(bars, 14).last.flatMap { $0 } ?? 0 }
        if !(size > 0) { size = max(abs(first.close) * 0.01, 1e-9) }
        var out: [Bar] = []
        var base = (first.close / size).rounded(.down) * size
        var dir = 0
        var start = first.time
        var vol: Double?
        for b in bars {
            if let v = b.volume { vol = (vol ?? 0) + v }
            while true {
                let upNeed = dir >= 0 ? base + size : base + 2 * size
                let downNeed = dir <= 0 ? base - size : base - 2 * size
                if b.close >= upNeed {
                    let o = dir >= 0 ? base : base + size
                    out.append(Bar(time: start, open: o, high: o + size, low: o, close: o + size, volume: vol))
                    base = o + size; dir = 1
                } else if b.close <= downNeed {
                    let o = dir <= 0 ? base : base - size
                    out.append(Bar(time: start, open: o, high: o, low: o - size, close: o - size, volume: vol))
                    base = o - size; dir = -1
                } else { break }
                start = b.time
                vol = nil
            }
        }
        return (out, size)
    }

    /// Kagi lines: the line follows the close until it turns back by `percent` from its extreme.
    /// Each segment runs open → close; `yang` (thick) after it broke the previous high, until it
    /// breaks the previous low. The last segment is still forming.
    public static func kagi(_ bars: [Bar], percent: Double) -> (lines: [Bar], yang: [Bool]) {
        guard let first = bars.first else { return ([], []) }
        let pct = percent > 0 ? percent : 4
        func rev(_ p: Double) -> Double { abs(p) * pct / 100 }
        var startPx = first.close, extreme = first.close
        var dir = 0
        var segStart = first.time, extTime = first.time
        var lastHigh: Double?, lastLow: Double?
        var yangNow = false
        var vol: Double?
        var lines: [Bar] = [], yang: [Bool] = []
        func emit() {
            lines.append(Bar(time: segStart, open: startPx, high: max(startPx, extreme), low: min(startPx, extreme), close: extreme, volume: vol))
            yang.append(yangNow)
        }
        for b in bars {
            let px = b.close
            if let v = b.volume { vol = (vol ?? 0) + v }
            if dir == 0 {
                if abs(px - startPx) >= rev(startPx) { dir = px > startPx ? 1 : -1; extreme = px; extTime = b.time }
                continue
            }
            if (dir > 0 && px > extreme) || (dir < 0 && px < extreme) { extreme = px; extTime = b.time; continue }
            if abs(extreme - px) >= rev(extreme) {
                if dir > 0 {
                    if let h = lastHigh, extreme > h { yangNow = true }
                    lastHigh = extreme
                } else {
                    if let l = lastLow, extreme < l { yangNow = false }
                    lastLow = extreme
                }
                emit()
                vol = nil
                startPx = extreme; segStart = extTime
                dir = -dir
                extreme = px; extTime = b.time
            }
        }
        if dir != 0 { emit() }
        return (lines, yang)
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
