// SPDX-License-Identifier: Apache-2.0
// Value types shared by every data provider and the UI.
import Foundation

/// A tradable instrument. `symbol` is the provider-native symbol (e.g. "AAPL.US" for EODHD,
/// "AAPL" for most others); the provider that found it is recorded so a watchlist can mix providers.
public struct Instrument: Codable, Hashable, Identifiable, Sendable {
    public var symbol: String
    public var name: String
    public var exchange: String
    public var currency: String
    public var type: String
    public var providerID: String

    public var id: String { providerID + ":" + symbol }

    public init(symbol: String, name: String = "", exchange: String = "", currency: String = "",
                type: String = "", providerID: String) {
        self.symbol = symbol
        self.name = name
        self.exchange = exchange
        self.currency = currency
        self.type = type
        self.providerID = providerID
    }
}

/// Chart interval. Providers declare which ones they serve natively; the rest are
/// aggregated locally from the nearest finer interval (see `BarAggregator`).
public enum BarInterval: String, Codable, CaseIterable, Identifiable, Sendable, CodingKeyRepresentable {
    case m1 = "1m", m5 = "5m", m15 = "15m", m30 = "30m", h1 = "1h", h4 = "4h", d1 = "1D", w1 = "1W", mn1 = "1M"

    public var id: String { rawValue }
    public var isIntraday: Bool { seconds < 86_400 }

    /// Nominal length; weeks and months are approximations used only for range defaults.
    public var seconds: TimeInterval {
        switch self {
        case .m1: 60
        case .m5: 300
        case .m15: 900
        case .m30: 1_800
        case .h1: 3_600
        case .h4: 14_400
        case .d1: 86_400
        case .w1: 604_800
        case .mn1: 2_592_000
        }
    }

    /// A sensible amount of history to load for this interval.
    public var defaultLookback: TimeInterval {
        switch self {
        case .m1: 2 * 86_400
        case .m5: 7 * 86_400
        case .m15: 14 * 86_400
        case .m30: 30 * 86_400
        case .h1: 60 * 86_400
        case .h4: 180 * 86_400
        case .d1: 20 * 365 * 86_400
        case .w1: 30 * 365 * 86_400
        case .mn1: 40 * 365 * 86_400
        }
    }
}

/// One OHLCV bar. `time` is the bar's open. Volume is optional: missing is never shown as 0.
public struct Bar: Codable, Hashable, Sendable {
    public var time: Date
    public var open: Double
    public var high: Double
    public var low: Double
    public var close: Double
    public var volume: Double?

    public init(time: Date, open: Double, high: Double, low: Double, close: Double, volume: Double? = nil) {
        self.time = time
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.volume = volume
    }

    public var isValid: Bool {
        [open, high, low, close].allSatisfy(\.isFinite) && high >= low
    }
}

/// A latest-price snapshot.
public struct Quote: Codable, Hashable, Sendable {
    public var symbol: String
    public var price: Double
    public var previousClose: Double?
    public var time: Date
    public var delayed: Bool
    /// The best bid and ask, when the source gives them.
    public var bid: Double?
    public var ask: Double?

    public init(symbol: String, price: Double, previousClose: Double? = nil, time: Date = .now, delayed: Bool = false,
                bid: Double? = nil, ask: Double? = nil) {
        self.symbol = symbol
        self.price = price
        self.previousClose = previousClose
        self.time = time
        self.delayed = delayed
        self.bid = bid
        self.ask = ask
    }

    /// The full bid–ask spread in percent of the middle, when both are known.
    public var spreadPercent: Double? {
        guard let b = bid, let a = ask, b > 0, a >= b else { return nil }
        return (a - b) / ((a + b) / 2) * 100
    }

    public var change: Double? { previousClose.map { price - $0 } }
    public var changePercent: Double? {
        guard let p = previousClose, p != 0 else { return nil }
        return (price - p) / p * 100
    }
}

public enum ChartStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case candles = "Candles", hollow = "Hollow Candles", volumeCandles = "Volume Candles", ohlc = "Bars"
    case line = "Line", stepLine = "Stepped Line", area = "Area", heikinAshi = "Heikin Ashi", renko = "Renko", kagi = "Kagi"
    public var id: String { rawValue }
    /// Renko and Kagi draw price moves, not time: one brick or line per move, however long it took.
    public var timeless: Bool { self == .renko || self == .kagi }
}

/// Where an instrument's prices come from when it is not its own data provider: that source's
/// id and its symbol there, with a label to show ("VWCE:xetr · Vanguard FTSE All-World").
public struct PriceRoute: Codable, Hashable, Sendable {
    public var providerID: String
    public var symbol: String
    public var label: String
    public init(providerID: String, symbol: String, label: String = "") {
        self.providerID = providerID
        self.symbol = symbol
        self.label = label
    }
}
