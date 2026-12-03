// SPDX-License-Identifier: Apache-2.0
// Built-in indicators. Each returns one value per input bar; nil where the indicator is not
// yet defined (warm-up), so charts never draw invented values.
import Foundation

public enum Indicators {
    public static func sma(_ x: [Double], _ n: Int) -> [Double?] {
        guard n > 0 else { return x.map { _ in nil } }
        var out = [Double?](repeating: nil, count: x.count)
        var sum = 0.0
        for i in x.indices {
            sum += x[i]
            if i >= n { sum -= x[i - n] }
            if i >= n - 1 { out[i] = sum / Double(n) }
        }
        return out
    }

    public static func ema(_ x: [Double], _ n: Int) -> [Double?] {
        smoothed(x, n, alpha: 2 / (Double(n) + 1))
    }

    /// Wilder's smoothing (RMA), used by RSI and ATR.
    public static func rma(_ x: [Double], _ n: Int) -> [Double?] {
        smoothed(x, n, alpha: 1 / Double(n))
    }

    /// Seeded with the SMA of the first n values, like most charting packages.
    static func smoothed(_ x: [Double], _ n: Int, alpha: Double) -> [Double?] {
        guard n > 0, x.count >= n else { return x.map { _ in nil } }
        var out = [Double?](repeating: nil, count: x.count)
        var prev = x[0..<n].reduce(0, +) / Double(n)
        out[n - 1] = prev
        for i in n..<x.count {
            prev = alpha * x[i] + (1 - alpha) * prev
            out[i] = prev
        }
        return out
    }

    public static func rsi(_ close: [Double], _ n: Int = 14) -> [Double?] {
        guard close.count > n else { return close.map { _ in nil } }
        var gains = [Double](), losses = [Double]()
        for i in 1..<close.count {
            let d = close[i] - close[i - 1]
            gains.append(max(d, 0))
            losses.append(max(-d, 0))
        }
        let g = rma(gains, n), l = rma(losses, n)
        var out: [Double?] = [nil]
        for i in gains.indices {
            guard let gi = g[i], let li = l[i] else { out.append(nil); continue }
            out.append(li == 0 ? 100 : 100 - 100 / (1 + gi / li))
        }
        return out
    }

    public struct MACD: Sendable {
        public var macd: [Double?], signal: [Double?], histogram: [Double?]
    }

    public static func macd(_ close: [Double], fast: Int = 12, slow: Int = 26, signal: Int = 9) -> MACD {
        let f = ema(close, fast), s = ema(close, slow)
        let line: [Double?] = zip(f, s).map { a, b in a.flatMap { a in b.map { a - $0 } } }
        // Signal is the EMA of the defined part of the MACD line.
        let firstDefined = line.firstIndex { $0 != nil } ?? line.count
        let defined = line[firstDefined...].compactMap { $0 }
        let sigDefined = ema(defined, signal)
        var sig = [Double?](repeating: nil, count: line.count)
        for (k, v) in sigDefined.enumerated() { sig[firstDefined + k] = v }
        let hist: [Double?] = zip(line, sig).map { a, b in a.flatMap { a in b.map { a - $0 } } }
        return MACD(macd: line, signal: sig, histogram: hist)
    }

    public struct Bands: Sendable {
        public var middle: [Double?], upper: [Double?], lower: [Double?]
    }

    public static func bollinger(_ close: [Double], _ n: Int = 20, k: Double = 2) -> Bands {
        let mid = sma(close, n)
        var up = [Double?](repeating: nil, count: close.count), lo = up
        for i in close.indices {
            guard let m = mid[i] else { continue }
            let window = close[(i - n + 1)...i]
            let sd = (window.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(n)).squareRoot()
            up[i] = m + k * sd
            lo[i] = m - k * sd
        }
        return Bands(middle: mid, upper: up, lower: lo)
    }

    public static func atr(_ bars: [Bar], _ n: Int = 14) -> [Double?] {
        var tr = [Double]()
        for (i, b) in bars.enumerated() {
            if i == 0 { tr.append(b.high - b.low); continue }
            let pc = bars[i - 1].close
            tr.append(max(b.high - b.low, abs(b.high - pc), abs(b.low - pc)))
        }
        return rma(tr, n)
    }

    /// VWAP anchored to each calendar day (UTC) for intraday bars, or cumulative for daily+ bars.
    public static func vwap(_ bars: [Bar], anchorDaily: Bool, calendar: Calendar = .utcGregorian) -> [Double?] {
        var out = [Double?]()
        var pv = 0.0, vol = 0.0
        var day: Date?
        for b in bars {
            if anchorDaily {
                let d = calendar.startOfDay(for: b.time)
                if d != day { day = d; pv = 0; vol = 0 }
            }
            guard let v = b.volume, v > 0 else { out.append(vol > 0 ? pv / vol : nil); continue }
            pv += (b.high + b.low + b.close) / 3 * v
            vol += v
            out.append(pv / vol)
        }
        return out
    }

    /// Volume-weighted moving average: Σ(price·volume) / Σvolume over n bars (bars without volume count as 0).
    public static func vwma(_ x: [Double], _ volume: [Double?], _ n: Int) -> [Double?] {
        guard n > 0 else { return x.map { _ in nil } }
        var out = [Double?](repeating: nil, count: x.count)
        var pv = 0.0, v = 0.0
        for i in x.indices {
            let vi = volume[i] ?? 0
            pv += x[i] * vi; v += vi
            if i >= n { let vo = volume[i - n] ?? 0; pv -= x[i - n] * vo; v -= vo }
            if i >= n - 1 { out[i] = v > 1e-12 ? pv / v : nil }
        }
        return out
    }

    /// VWAP restarting at each period, with bands of `bands` volume-weighted standard deviations.
    public static func vwap(_ bars: [Bar], anchor: PeriodAnchor, bands: Double, calendar: Calendar = .utcGregorian)
        -> (vwap: [Double?], upper: [Double?], lower: [Double?]) {
        var mid = [Double?](), up = [Double?](), lo = [Double?]()
        var pv = 0.0, p2v = 0.0, vol = 0.0
        var period: Date?
        for b in bars {
            let p = anchor.start(b.time, calendar: calendar)
            if p != period { period = p; pv = 0; p2v = 0; vol = 0 }
            if let v = b.volume, v > 0 {
                let tp = (b.high + b.low + b.close) / 3
                pv += tp * v; p2v += tp * tp * v; vol += v
            }
            guard vol > 0 else { mid.append(nil); up.append(nil); lo.append(nil); continue }
            let m = pv / vol
            let sd = max(0, p2v / vol - m * m).squareRoot()
            mid.append(m)
            up.append(bands > 0 ? m + bands * sd : nil)
            lo.append(bands > 0 ? m - bands * sd : nil)
        }
        return (mid, up, lo)
    }

    /// The open of the period each bar falls in.
    public static func periodOpen(_ bars: [Bar], anchor: PeriodAnchor, calendar: Calendar = .utcGregorian) -> [Double?] {
        var out = [Double?](), period: Date?, open: Double?
        for (i, b) in bars.enumerated() {
            let p = anchor.start(b.time, calendar: calendar)
            if i == 0 || p != period { period = p; open = b.open }
            out.append(open)
        }
        return out
    }

    /// Divergences between price and an oscillator at swing lows/highs (a low/high with `pivot`
    /// bars on each side). Each is marked at the bar it is confirmed (`pivot` bars after the
    /// swing), with the oscillator's value at the swing, so nothing uses bars not yet seen.
    public static func divergences(price bars: [Bar], oscillator o: [Double?], pivot k: Int, lookBack: Int)
        -> (bullish: [Double?], bearish: [Double?]) {
        var bull = [Double?](repeating: nil, count: bars.count), bear = bull
        var lastLow: Int?, lastHigh: Int?
        guard bars.count > 2 * k else { return (bull, bear) }
        for i in k..<(bars.count - k) {
            let w = bars[(i - k)...(i + k)]
            let confirm = i + k
            if bars[i].low == w.map(\.low).min(), let oi = o[i] {
                if let j = lastLow, i - j <= lookBack, let oj = o[j], bars[i].low < bars[j].low, oi > oj { bull[confirm] = oi }
                lastLow = i
            }
            if bars[i].high == w.map(\.high).max(), let oi = o[i] {
                if let j = lastHigh, i - j <= lookBack, let oj = o[j], bars[i].high > bars[j].high, oi < oj { bear[confirm] = oi }
                lastHigh = i
            }
        }
        return (bull, bear)
    }

    /// Volume per price row over `bars`: `rows` equal slices of their low–high range, each bar's
    /// volume spread over the rows it spans.
    public static func volumeProfile(_ bars: [Bar], rows: Int) -> (low: Double, step: Double, volume: [Double])? {
        guard rows > 0, let lo = bars.map(\.low).min(), let hi = bars.map(\.high).max(), hi > lo else { return nil }
        let step = (hi - lo) / Double(rows)
        var v = [Double](repeating: 0, count: rows)
        for b in bars {
            guard let vol = b.volume, vol > 0 else { continue }
            let a = min(rows - 1, max(0, Int((b.low - lo) / step))), z = min(rows - 1, max(0, Int((b.high - lo) / step)))
            let share = vol / Double(z - a + 1)
            for r in a...z { v[r] += share }
        }
        return (lo, step, v)
    }

    /// Linearly weighted moving average (newest weight n).
    public static func wma(_ x: [Double], _ n: Int) -> [Double?] {
        guard n > 0 else { return x.map { _ in nil } }
        let denom = Double(n * (n + 1) / 2)
        return x.indices.map { i in
            guard i >= n - 1 else { return nil }
            var s = 0.0
            for k in 0..<n { s += x[i - k] * Double(n - k) }
            return s / denom
        }
    }

    /// Hull moving average: WMA(2·WMA(n/2) − WMA(n), √n).
    public static func hma(_ x: [Double], _ n: Int) -> [Double?] {
        let half = wma(x, max(1, n / 2)), full = wma(x, n)
        let diff: [Double?] = zip(half, full).map { a, b in a.flatMap { a in b.map { 2 * a - $0 } } }
        return applyDefined(diff) { wma($0, max(1, Int(Double(n).squareRoot().rounded()))) }
    }

    /// Runs `f` on the defined tail of `x` (indicators of indicators) and puts the result back in place.
    public static func applyDefined(_ x: [Double?], _ f: ([Double]) -> [Double?]) -> [Double?] {
        let first = x.firstIndex { $0 != nil } ?? x.count
        let inner = f(x[first...].map { $0 ?? .nan })
        var out = [Double?](repeating: nil, count: x.count)
        for (k, v) in inner.enumerated() { out[first + k] = v.flatMap { $0.isNaN ? nil : $0 } }
        return out
    }

    /// Highest high and lowest low of the last n bars.
    public static func donchian(_ bars: [Bar], _ n: Int) -> Bands {
        var up = [Double?](repeating: nil, count: bars.count), lo = up, mid = up
        for i in bars.indices where i >= n - 1 {
            let w = bars[(i - n + 1)...i]
            let h = w.map(\.high).max()!, l = w.map(\.low).min()!
            up[i] = h; lo[i] = l; mid[i] = (h + l) / 2
        }
        return Bands(middle: mid, upper: up, lower: lo)
    }

    /// Stochastic oscillator: %K (smoothed by `smoothK`) and %D (SMA of %K).
    public static func stochastic(_ bars: [Bar], _ n: Int = 14, smoothK: Int = 3, d: Int = 3) -> (k: [Double?], d: [Double?]) {
        var raw = [Double?](repeating: nil, count: bars.count)
        for i in bars.indices where i >= n - 1 {
            let w = bars[(i - n + 1)...i]
            let h = w.map(\.high).max()!, l = w.map(\.low).min()!
            raw[i] = h > l ? (bars[i].close - l) / (h - l) * 100 : 50
        }
        let k = smoothK > 1 ? applyDefined(raw) { sma($0, smoothK) } : raw
        return (k, applyDefined(k) { sma($0, d) })
    }

    /// Percent change over n bars.
    public static func rateOfChange(_ x: [Double], _ n: Int) -> [Double?] {
        x.indices.map { i in i >= n && x[i - n] != 0 ? (x[i] / x[i - n] - 1) * 100 : nil }
    }

    /// Percent below the highest close of the last n bars (0 at a new high).
    public static func fromHigh(_ x: [Double], _ n: Int) -> [Double?] {
        x.indices.map { i in
            let h = x[max(0, i - n + 1)...i].max()!
            return h > 0 ? (x[i] / h - 1) * 100 : nil
        }
    }
}
