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
}
