// SPDX-License-Identifier: Apache-2.0
// Stock exchange indexes to draw on a chart: the index's level at each bar of the instrument, so
// the chart can start both at the same point and show which one did better. The EODHD codes
// are the usual ones (INDX exchange); one that isn't found says so, and any other symbol can be
// typed instead.
import Foundation

public struct MarketIndex: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var region: String
    /// EODHD symbol, e.g. "GSPC.INDX".
    public var eodhd: String
    /// What to search for at Saxo (asset type StockIndex).
    public var saxoSearch: String
    /// The names of Saxo's CFD that follows the index, when it has no index prices.
    public var saxoCFD: [String]

    public init(_ id: String, _ name: String, _ region: String, _ eodhd: String, saxo: String? = nil, cfd: [String] = []) {
        self.id = id
        self.name = name
        self.region = region
        self.eodhd = eodhd
        self.saxoSearch = saxo ?? name
        self.saxoCFD = cfd
    }

    public static let regions = ["United States", "Europe", "Asia and Pacific", "Americas"]

    public static let all: [MarketIndex] = [
        MarketIndex("sp500", "S&P 500", "United States", "GSPC.INDX", cfd: ["US 500", "US500"]),
        MarketIndex("nasdaq100", "Nasdaq 100", "United States", "NDX.INDX", cfd: ["US Tech 100", "USNAS100"]),
        MarketIndex("nasdaq", "Nasdaq Composite", "United States", "IXIC.INDX", saxo: "NASDAQ Composite"),
        MarketIndex("dow", "Dow Jones Industrial Average", "United States", "DJI.INDX", saxo: "Dow Jones Industrial", cfd: ["US 30", "US30"]),
        MarketIndex("russell2000", "Russell 2000", "United States", "RUT.INDX", cfd: ["US 2000", "US2000"]),
        MarketIndex("stoxx50", "Euro Stoxx 50", "Europe", "STOXX50E.INDX", cfd: ["EU Stoxx50", "EU50"]),
        MarketIndex("stoxx600", "STOXX Europe 600", "Europe", "STOXX.INDX", saxo: "Stoxx Europe 600", cfd: ["EU Stoxx 600", "Europe 600"]),
        MarketIndex("dax", "DAX", "Europe", "GDAXI.INDX", cfd: ["Germany 40", "GER40", "Germany 30", "GER30", "DAX"]),
        MarketIndex("cac40", "CAC 40", "Europe", "FCHI.INDX", cfd: ["France 40", "FRA40", "CAC 40"]),
        MarketIndex("aex", "AEX", "Europe", "AEX.INDX", cfd: ["Netherlands 25", "NETH25", "NL25", "AEX"]),
        MarketIndex("bel20", "BEL 20", "Europe", "BFX.INDX", saxo: "BEL 20", cfd: ["Belgium 20", "BEL20", "BELG20"]),
        MarketIndex("ftse100", "FTSE 100", "Europe", "FTSE.INDX", cfd: ["UK 100", "UK100", "FTSE 100"]),
        MarketIndex("smi", "SMI", "Europe", "SSMI.INDX", saxo: "Swiss Market Index", cfd: ["Switzerland 20", "SWISS20"]),
        MarketIndex("ibex35", "IBEX 35", "Europe", "IBEX.INDX", cfd: ["Spain 35", "SPAIN35"]),
        MarketIndex("ftsemib", "FTSE MIB", "Europe", "FTSEMIB.INDX", cfd: ["Italy 40", "ITALY40"]),
        MarketIndex("nikkei", "Nikkei 225", "Asia and Pacific", "N225.INDX", cfd: ["Japan 225", "JP225"]),
        MarketIndex("hangseng", "Hang Seng", "Asia and Pacific", "HSI.INDX", cfd: ["Hong Kong 50", "HK50"]),
        MarketIndex("shanghai", "Shanghai Composite", "Asia and Pacific", "SSEC.INDX"),
        MarketIndex("kospi", "KOSPI", "Asia and Pacific", "KS11.INDX"),
        MarketIndex("asx200", "S&P/ASX 200", "Asia and Pacific", "AXJO.INDX", saxo: "ASX 200", cfd: ["Australia 200", "AUS200"]),
        MarketIndex("nifty50", "Nifty 50", "Asia and Pacific", "NSEI.INDX", cfd: ["India 50", "IND50"]),
        MarketIndex("tsx", "S&P/TSX Composite", "Americas", "GSPTSE.INDX", saxo: "TSX"),
        MarketIndex("bovespa", "Bovespa", "Americas", "BVSP.INDX"),
    ]

    /// A catalog index, or a symbol you typed ("eodhd:XYZ.INDX").
    public static func resolve(_ key: String) -> MarketIndex? {
        if let m = all.first(where: { $0.id == key }) { return m }
        guard key.hasPrefix(custom), key.count > custom.count else { return nil }
        let sym = String(key.dropFirst(custom.count))
        return MarketIndex(key, sym, "Other", sym, saxo: sym.components(separatedBy: ".").first)
    }
    public static let custom = "eodhd:"
}

public enum IndexAlign {
    /// The index level at each bar: its last close at or before the bar (on the same day or
    /// before for daily bars, whatever time of day each source stamps them with); nil before the
    /// index starts or when its last bar is more than `maxGap` older.
    public static func asOf(_ bars: [Bar], index: [Bar], maxGap: TimeInterval, daily: Bool) -> [Double?] {
        let idx = index.filter { $0.close > 0 }.sorted { $0.time < $1.time }
        let cal = Calendar.utcGregorian
        func key(_ d: Date) -> Date { daily ? cal.startOfDay(for: d) : d }
        var j = -1
        return bars.map { b in
            let t = key(b.time)
            while j + 1 < idx.count, key(idx[j + 1].time) <= t { j += 1 }
            guard j >= 0, t.timeIntervalSince(key(idx[j].time)) <= maxGap else { return nil }
            return idx[j].close
        }
    }

    /// How far a bar may be from the index's last bar: a long weekend for daily bars, a few bars
    /// otherwise (markets that close at different hours).
    public static func maxGap(barSeconds: TimeInterval) -> TimeInterval {
        barSeconds >= 86_400 ? max(5 * 86_400, barSeconds * 1.5) : max(4 * barSeconds, 3_600)
    }

    /// The index line on the price scale: equal to `closes[i]` at the first bar from `from` where
    /// both have a value, moving with the index after that.
    public static func rebased(_ levels: [Double?], closes: [Double], from: Int) -> [Double?] {
        guard let start = (max(0, from)..<min(levels.count, closes.count)).first(where: { levels[$0] != nil && closes[$0] > 0 }),
              let base = levels[start] else { return levels.map { _ in nil } }
        let k = closes[start] / base
        return levels.map { $0.map { $0 * k } }
    }

    /// Percent change from the first to the last bar of `range` that have a value.
    public static func change(_ values: [Double?], in range: Range<Int>) -> Double? {
        let r = range.clamped(to: values.indices)
        guard let a = r.lazy.compactMap({ values[$0] }).first,
              let b = r.reversed().lazy.compactMap({ values[$0] }).first, a > 0 else { return nil }
        return (b / a - 1) * 100
    }
}
