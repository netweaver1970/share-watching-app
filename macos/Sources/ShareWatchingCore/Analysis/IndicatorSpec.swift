// SPDX-License-Identifier: Apache-2.0
// User-built indicators: a kind plus its settings, edited in the app without code. The chart
// draws any number of them (overlays on the price, the rest in their own panes) and alerts can
// watch any of their lines.
import Foundation

public enum PriceSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case close = "Close", open = "Open", high = "High", low = "Low"
    case hl2 = "(High + Low) / 2", hlc3 = "(High + Low + Close) / 3", ohlc4 = "(O + H + L + C) / 4"
    public var id: String { rawValue }
    public func values(_ bars: [Bar]) -> [Double] {
        switch self {
        case .close: bars.map(\.close)
        case .open: bars.map(\.open)
        case .high: bars.map(\.high)
        case .low: bars.map(\.low)
        case .hl2: bars.map { ($0.high + $0.low) / 2 }
        case .hlc3: bars.map { ($0.high + $0.low + $0.close) / 3 }
        case .ohlc4: bars.map { ($0.open + $0.high + $0.low + $0.close) / 4 }
        }
    }
}

/// The period an anchored indicator restarts at (VWAP, period open).
public enum PeriodAnchor: String, Codable, CaseIterable, Identifiable, Sendable {
    case day = "Day", week = "Week", month = "Month", year = "Year", all = "All history"
    public var id: String { rawValue }

    /// Start of the period `t` falls in; nil for `.all` (one period).
    public func start(_ t: Date, calendar: Calendar = .utcGregorian) -> Date? {
        switch self {
        case .day: calendar.startOfDay(for: t)
        case .week: calendar.dateInterval(of: .weekOfYear, for: t)?.start
        case .month: calendar.dateInterval(of: .month, for: t)?.start
        case .year: calendar.dateInterval(of: .year, for: t)?.start
        case .all: nil
        }
    }
}

/// Shading between two lines (or a line and a value): one colour where A is above B, another below.
public struct FillSpec: Codable, Hashable, Sendable {
    public var a: TriggerOperand
    public var b: TriggerOperand
    public var aboveColor: String
    public var belowColor: String
    public var opacity: Double
    public init(a: TriggerOperand, b: TriggerOperand, aboveColor: String = "#34C759", belowColor: String = "#FF3B30", opacity: Double = 0.15) {
        self.a = a
        self.b = b
        self.aboveColor = aboveColor
        self.belowColor = belowColor
        self.opacity = opacity
    }
}

public enum MAType: String, Codable, CaseIterable, Identifiable, Sendable {
    case sma = "Simple", ema = "Exponential", wma = "Weighted", rma = "Smoothed", hma = "Hull", vwma = "Volume-weighted"
    public var id: String { rawValue }
    public var short: String {
        switch self { case .sma: "SMA"; case .ema: "EMA"; case .wma: "WMA"; case .rma: "RMA"; case .hma: "HMA"; case .vwma: "VWMA" }
    }
    /// The average of `x`; VWMA needs `volume` (without it, it is the simple average).
    public func apply(_ x: [Double], _ n: Int, volume: [Double?] = []) -> [Double?] {
        switch self {
        case .vwma: volume.count == x.count ? Indicators.vwma(x, volume, n) : Indicators.sma(x, n)
        case .sma: Indicators.sma(x, n)
        case .ema: Indicators.ema(x, n)
        case .wma: Indicators.wma(x, n)
        case .rma: Indicators.rma(x, n)
        case .hma: Indicators.hma(x, n)
        }
    }
}

public enum IndicatorKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case movingAverage = "Moving average"
    case bollinger = "Bollinger Bands"
    case donchian = "Price channel (highest high, lowest low)"
    case vwap = "VWAP"
    case rsi = "RSI"
    case macd = "MACD"
    case stochastic = "Stochastic"
    case atr = "ATR (average true range)"
    case rateOfChange = "Rate of change (%)"
    case fromHigh = "Distance from high (%)"
    case periodOpen = "Period open (day, week, month, year)"
    case volumeProfile = "Volume profile"
    case rsiDivergence = "RSI divergence"
    case fill = "Fill between two lines"
    case marketIndex = "Market index (S&P 500, CAC 40, …)"
    public var id: String { rawValue }

    /// Drawn on the price chart (same scale as the price) rather than in a pane of its own.
    public var overlay: Bool { [.movingAverage, .bollinger, .donchian, .vwap, .periodOpen, .volumeProfile, .fill, .marketIndex].contains(self) }

    public var about: String {
        switch self {
        case .movingAverage: "The average price over a number of bars. Above a rising long average (often 200 days) is read as an uptrend."
        case .bollinger: "An average with bands a number of standard deviations above and below it: price near a band is stretched compared with its recent range."
        case .donchian: "The highest high and lowest low of the last bars: a close outside the previous channel is a breakout."
        case .vwap: "Average price weighted by volume, per day for intraday bars, over the whole history for daily bars."
        case .rsi: "Momentum on a 0–100 scale: below 30 is usually read as oversold, above 70 as overbought."
        case .macd: "The gap between a fast and a slow EMA, with a signal line: MACD crossing its signal marks a change in momentum."
        case .stochastic: "Where the close sits in the recent high–low range, 0–100: below 20 oversold, above 80 overbought."
        case .atr: "The average size of a bar's move, in price: how volatile the instrument is now."
        case .rateOfChange: "Percent change over a number of bars."
        case .fromHigh: "How far the close is below its highest close of the last bars: shows each dip's depth."
        case .periodOpen: "The opening price of the current day, week, month or year: a level many traders watch."
        case .volumeProfile: "How much volume traded at each price in the bars on screen, as bars along the right edge. The longest bar (point of control) is the price where most changed hands."
        case .rsiDivergence: "RSI with divergences marked: the price makes a lower low while RSI makes a higher low (bullish), or a higher high with a lower RSI high (bearish). Marked once the low or high is confirmed, a few bars later."
        case .fill: "Shades the space between two lines, or a line and a value: one colour where the first is above, another where it is below."
        case .marketIndex: "A stock exchange index on the price, starting at the price of the first bar on screen: above the price means the index did better over what you see. The legend shows its level and both changes."
        }
    }
}

public struct IndicatorSpec: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var kind: IndicatorKind
    public var visible: Bool
    public var source: PriceSource
    public var maType: MAType
    /// Main length (MA, RSI, bands, …); MACD: fast; stochastic: %K length.
    public var length: Int
    /// MACD: slow; stochastic: %K smoothing.
    public var length2: Int
    /// MACD: signal; stochastic: %D.
    public var length3: Int
    /// Bollinger: standard deviations.
    public var multiplier: Double
    /// Optional: replace the line by its average (e.g. a smoothed RSI). 0 = off.
    public var smoothing: Int
    /// Hex colour, e.g. "#FF9500"; lines after the first use shades of it.
    public var color: String
    public var lineWidth: Double
    /// Horizontal reference levels (oscillators), e.g. 30 and 70.
    public var levels: [Double]
    /// Optional own name; empty = generated from the settings.
    public var name: String
    /// VWAP and period open: where it restarts (nil = VWAP's automatic choice: day for intraday
    /// bars, the whole history for daily bars).
    public var anchor: PeriodAnchor?
    /// VWAP: bands this many standard deviations around it (nil or 0 = none).
    public var bands: Double?
    /// The fill's two lines and colours.
    public var fill: FillSpec?
    /// Market index: a MarketIndex id, or "eodhd:SYMBOL" for one you typed.
    public var index: String?

    public init(id: UUID = UUID(), kind: IndicatorKind, visible: Bool = true, source: PriceSource = .close,
                maType: MAType = .sma, length: Int? = nil, length2: Int? = nil, length3: Int? = nil,
                multiplier: Double = 2, smoothing: Int = 0, color: String? = nil, lineWidth: Double = 1.3,
                levels: [Double]? = nil, name: String = "") {
        self.id = id
        self.kind = kind
        self.visible = visible
        self.source = source
        self.maType = maType
        let d = Self.defaults(kind)
        self.length = length ?? d.lengths.0
        self.length2 = length2 ?? d.lengths.1
        self.length3 = length3 ?? d.lengths.2
        self.multiplier = multiplier
        self.smoothing = smoothing
        self.color = color ?? d.color
        self.lineWidth = lineWidth
        self.levels = levels ?? d.levels
        self.name = name
    }

    public static func defaults(_ k: IndicatorKind) -> (lengths: (Int, Int, Int), color: String, levels: [Double]) {
        switch k {
        case .movingAverage: ((50, 0, 0), "#FF9500", [])
        case .bollinger: ((20, 0, 0), "#8E8E93", [])
        case .donchian: ((20, 0, 0), "#30B0C7", [])
        case .vwap: ((0, 0, 0), "#00C7BE", [])
        case .rsi: ((14, 0, 0), "#5856D6", [30, 70])
        case .macd: ((12, 26, 9), "#007AFF", [0])
        case .stochastic: ((14, 3, 3), "#AF52DE", [20, 80])
        case .atr: ((14, 0, 0), "#A2845E", [])
        case .rateOfChange: ((12, 0, 0), "#34C759", [0])
        case .fromHigh: ((252, 0, 0), "#FF3B30", [-10, -20])
        case .periodOpen: ((0, 0, 0), "#8E8E93", [])
        case .volumeProfile: ((24, 0, 0), "#5AC8FA", [])
        case .rsiDivergence: ((14, 5, 60), "#5856D6", [30, 70])
        case .fill: ((0, 0, 0), "#34C759", [])
        case .marketIndex: ((0, 0, 0), "#FF2D55", [])
        }
    }

    /// Short label, e.g. "EMA 20", "RSI 14", "BB 20, 2".
    public var label: String {
        if !name.isEmpty { return name }
        let src = source == .close ? "" : " " + source.rawValue.lowercased()
        let smooth = smoothing > 1 ? " ~\(smoothing)" : ""
        return switch kind {
        case .movingAverage: "\(maType.short) \(length)\(src)"
        case .bollinger: "BB \(length), \(multiplier.formatted())\(src)"
        case .donchian: "Channel \(length)"
        case .vwap: "VWAP" + (anchor.map { $0 == .all ? " all" : " " + $0.rawValue.lowercased() } ?? "") + ((bands ?? 0) > 0 ? " ±\(bands!.formatted())σ" : "")
        case .periodOpen: "\((anchor ?? .day).rawValue) open"
        case .volumeProfile: "Volume profile"
        case .rsiDivergence: "RSI \(length) divergence"
        case .fill: "Fill"
        case .marketIndex: index.flatMap(MarketIndex.resolve)?.name ?? "Market index"
        case .rsi: "RSI \(length)\(src)\(smooth)"
        case .macd: "MACD \(length) \(length2) \(length3)"
        case .stochastic: "Stoch \(length) \(length2) \(length3)"
        case .atr: "ATR \(length)"
        case .rateOfChange: "ROC \(length)\(smooth)"
        case .fromHigh: "From \(length)-bar high"
        }
    }

    /// Which settings the editor shows for this kind.
    public var usesSource: Bool { [.movingAverage, .bollinger, .rsi, .macd, .rateOfChange, .fromHigh, .rsiDivergence].contains(kind) }
    public var usesMAType: Bool { kind == .movingAverage || kind == .bollinger }
    public var usesSmoothing: Bool { [.rsi, .rateOfChange, .atr].contains(kind) }
    public var usesAnchor: Bool { kind == .vwap || kind == .periodOpen }
    public var lengthNames: [String] {
        switch kind {
        case .vwap, .periodOpen, .fill, .marketIndex: []
        case .volumeProfile: ["Price rows"]
        case .rsiDivergence: ["RSI length", "Bars each side of a low/high", "Look back (bars)"]
        case .macd: ["Fast", "Slow", "Signal"]
        case .stochastic: ["%K length", "%K smoothing", "%D length"]
        case .fromHigh: ["Bars back"]
        default: ["Length"]
        }
    }

    /// Names of the lines it draws, in order (alerts refer to them by index).
    public var lineNames: [String] {
        switch kind {
        case .bollinger: ["Middle", "Upper", "Lower"]
        case .donchian: ["Upper", "Middle", "Lower"]
        case .macd: ["MACD", "Signal", "Histogram"]
        case .stochastic: ["%K", "%D"]
        case .vwap: (bands ?? 0) > 0 ? ["VWAP", "Upper band", "Lower band"] : [label]
        case .rsiDivergence: ["RSI", "Bullish divergence", "Bearish divergence"]
        case .volumeProfile, .fill: []
        default: [label]
        }
    }
}

public struct IndicatorLine: Sendable {
    public enum Style: Sendable { case line, faint, histogram, marker }
    public var name: String
    public var values: [Double?]
    public var style: Style
    /// 0 = the spec's colour, 1… = alternative shades.
    public var shade: Int
}

public struct IndicatorOutput: Sendable, Identifiable {
    public var spec: IndicatorSpec
    public var lines: [IndicatorLine]
    /// Fixed y range for bounded oscillators.
    public var fixedRange: ClosedRange<Double>?
    public var id: UUID { spec.id }
}

public enum IndicatorEngine {
    /// - external: other series an indicator draws, by key (a market index's bars by its spec's `index`).
    public static func compute(_ s: IndicatorSpec, bars: [Bar], intraday: Bool = false, external: [String: [Bar]] = [:]) -> IndicatorOutput {
        let src = s.source.values(bars)
        func smooth(_ v: [Double?]) -> [Double?] { s.smoothing > 1 ? Indicators.applyDefined(v) { Indicators.sma($0, s.smoothing) } : v }
        func line(_ n: String, _ v: [Double?], _ st: IndicatorLine.Style = .line, _ shade: Int = 0) -> IndicatorLine {
            IndicatorLine(name: n, values: v, style: st, shade: shade)
        }
        let n = max(1, s.length)
        switch s.kind {
        case .movingAverage:
            return IndicatorOutput(spec: s, lines: [line(s.label, s.maType.apply(src, n, volume: bars.map(\.volume)))])
        case .bollinger:
            let mid = s.maType.apply(src, n, volume: bars.map(\.volume))
            var up = [Double?](repeating: nil, count: src.count), lo = up
            for i in src.indices where i >= n - 1 {
                guard let m = mid[i] else { continue }
                let w = src[(i - n + 1)...i]
                let mean = w.reduce(0, +) / Double(n)
                let sd = (w.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(n)).squareRoot()
                up[i] = m + s.multiplier * sd
                lo[i] = m - s.multiplier * sd
            }
            return IndicatorOutput(spec: s, lines: [line("Middle", mid, .faint), line("Upper", up), line("Lower", lo)])
        case .donchian:
            let b = Indicators.donchian(bars, n)
            return IndicatorOutput(spec: s, lines: [line("Upper", b.upper), line("Middle", b.middle, .faint), line("Lower", b.lower)])
        case .vwap:
            let v = Indicators.vwap(bars, anchor: s.anchor ?? (intraday ? .day : .all), bands: s.bands ?? 0)
            guard (s.bands ?? 0) > 0 else { return IndicatorOutput(spec: s, lines: [line("VWAP", v.vwap)]) }
            return IndicatorOutput(spec: s, lines: [line("VWAP", v.vwap), line("Upper band", v.upper, .faint), line("Lower band", v.lower, .faint)])
        case .periodOpen:
            return IndicatorOutput(spec: s, lines: [line(s.label, Indicators.periodOpen(bars, anchor: s.anchor ?? .day))])
        case .volumeProfile, .fill:
            return IndicatorOutput(spec: s, lines: [])  // drawn by the chart from the bars or other lines
        case .marketIndex:
            // The index's own level at each bar; the chart puts it on the price scale.
            guard let key = s.index, let idx = external[key], !idx.isEmpty else { return IndicatorOutput(spec: s, lines: [line(s.label, bars.map { _ in nil })]) }
            let step = zip(bars, bars.dropFirst()).map { $1.time.timeIntervalSince($0.time) }.sorted().dropFirst(max(0, bars.count / 2 - 1)).first ?? 86_400
            let daily = step >= 86_400 / 2
            return IndicatorOutput(spec: s, lines: [line(s.label, IndexAlign.asOf(bars, index: idx, maxGap: IndexAlign.maxGap(barSeconds: daily ? max(step, 86_400) : step), daily: daily))])
        case .rsiDivergence:
            let r = smooth(Indicators.rsi(src, n))
            let d = Indicators.divergences(price: bars, oscillator: r, pivot: max(1, s.length2), lookBack: max(5, s.length3))
            return IndicatorOutput(spec: s, lines: [line("RSI", r), line("Bullish divergence", d.bullish, .marker, 0),
                                                    line("Bearish divergence", d.bearish, .marker, 2)], fixedRange: 0...100)
        case .rsi:
            return IndicatorOutput(spec: s, lines: [line(s.label, smooth(Indicators.rsi(src, n)))], fixedRange: 0...100)
        case .macd:
            let m = Indicators.macd(src, fast: n, slow: max(n + 1, s.length2), signal: max(1, s.length3))
            return IndicatorOutput(spec: s, lines: [line("MACD", m.macd), line("Signal", m.signal, .line, 1),
                                                    line("Histogram", m.histogram, .histogram)])
        case .stochastic:
            let st = Indicators.stochastic(bars, n, smoothK: max(1, s.length2), d: max(1, s.length3))
            return IndicatorOutput(spec: s, lines: [line("%K", st.k), line("%D", st.d, .line, 1)], fixedRange: 0...100)
        case .atr:
            return IndicatorOutput(spec: s, lines: [line(s.label, smooth(Indicators.atr(bars, n)))])
        case .rateOfChange:
            return IndicatorOutput(spec: s, lines: [line(s.label, smooth(Indicators.rateOfChange(src, n)))])
        case .fromHigh:
            return IndicatorOutput(spec: s, lines: [line(s.label, Indicators.fromHigh(src, n))])
        }
    }

    /// The indicators a chart had before the builder existed, as specs.
    public static func legacy(sma: Int?, ema: Int?, bollinger: Bool, vwap: Bool, rsi: Bool, macd: Bool) -> [IndicatorSpec] {
        var out: [IndicatorSpec] = []
        if let n = sma { out.append(IndicatorSpec(kind: .movingAverage, maType: .sma, length: n, color: "#FF9500")) }
        if let n = ema { out.append(IndicatorSpec(kind: .movingAverage, maType: .ema, length: n, color: "#AF52DE")) }
        if bollinger { out.append(IndicatorSpec(kind: .bollinger)) }
        if vwap { out.append(IndicatorSpec(kind: .vwap)) }
        if rsi { out.append(IndicatorSpec(kind: .rsi)) }
        if macd { out.append(IndicatorSpec(kind: .macd)) }
        return out
    }
}
