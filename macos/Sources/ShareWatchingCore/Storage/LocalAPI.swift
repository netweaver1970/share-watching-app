// SPDX-License-Identifier: Apache-2.0
// Ask the local store like the EODHD API: the same endpoints and answer shapes, served only from
// what the app has stored (bars, the last quotes, splits, the symbols you follow). It never makes
// a network request or spends an API call.
import Foundation

public enum LocalQuery: String, CaseIterable, Identifiable, Sendable {
    case eod, intraday, realTime = "real-time", search, exchangeSymbolList = "exchange-symbol-list", splits, div, coverage
    public var id: String { rawValue }

    public var needsDates: Bool { [.eod, .intraday, .splits, .div].contains(self) }
    public var prompt: String {
        switch self {
        case .search: "Text to look for"
        case .exchangeSymbolList: "Exchange (e.g. US, XETRA)"
        default: "Symbol (e.g. AAPL.US)"
        }
    }
}

public struct LocalStore: Sendable {
    /// Stored bars by symbol and interval.
    public var bars: @Sendable (String, BarInterval) -> [Bar]
    public var quotes: [String: Quote]               // by symbol
    public var instruments: [Instrument]
    public var splits: @Sendable (String) -> [StockSplit]?

    public init(bars: @escaping @Sendable (String, BarInterval) -> [Bar], quotes: [String: Quote], instruments: [Instrument],
                splits: @escaping @Sendable (String) -> [StockSplit]?) {
        self.bars = bars
        self.quotes = quotes
        self.instruments = instruments
        self.splits = splits
    }
}

public enum LocalAPI {
    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// The answer as JSON-compatible values, like EODHD's.
    public static func run(_ q: LocalQuery, _ arg: String, from: Date, to: Date, interval: BarInterval = .m5,
                           store: LocalStore) -> Any {
        let s = arg.trimmingCharacters(in: .whitespaces)
        // Decimal numbers print as written (a Double would print 109.23999999999999).
        func r4(_ v: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.4f", v)).adding(.zero) }
        switch q {
        case .eod:
            let end = to.addingTimeInterval(86_399)
            return store.bars(s, .d1).filter { $0.time >= from && $0.time <= end }.map { b -> [String: Any] in
                var o: [String: Any] = ["date": day.string(from: b.time), "open": r4(b.open), "high": r4(b.high),
                                        "low": r4(b.low), "close": r4(b.close), "adjusted_close": r4(b.close)]
                o["volume"] = b.volume.map { Int($0) } ?? 0
                return o
            }
        case .intraday:
            let end = to.addingTimeInterval(86_399)
            return store.bars(s, interval).filter { $0.time >= from && $0.time <= end }.map { b -> [String: Any] in
                ["timestamp": Int(b.time.timeIntervalSince1970), "gmtoffset": 0, "datetime": stamp.string(from: b.time),
                 "open": r4(b.open), "high": r4(b.high), "low": r4(b.low), "close": r4(b.close), "volume": b.volume.map { Int($0) } ?? 0]
            }
        case .realTime:
            guard let q = store.quotes[s] ?? store.quotes.first(where: { $0.key.caseInsensitiveCompare(s) == .orderedSame })?.value else {
                return ["code": s, "error": "no quote stored for this symbol in this session"]
            }
            var o: [String: Any] = ["code": s, "timestamp": Int(q.time.timeIntervalSince1970), "close": r4(q.price)]
            if let p = q.previousClose, p > 0 {
                o["previousClose"] = r4(p)
                o["change"] = r4(q.price - p)
                o["change_p"] = r4((q.price / p - 1) * 100)
            }
            return o
        case .search:
            let hits = store.instruments.filter {
                s.isEmpty || $0.symbol.localizedCaseInsensitiveContains(s) || $0.name.localizedCaseInsensitiveContains(s)
            }
            return hits.prefix(30).map(row)
        case .exchangeSymbolList:
            return store.instruments.filter { exchange(of: $0).caseInsensitiveCompare(s) == .orderedSame }.map(row)
        case .splits:
            guard let sp = store.splits(s) else { return [] as [Any] }
            return sp.filter { $0.date >= from && $0.date <= to.addingTimeInterval(86_399) }.map { x -> [String: Any] in
                let r = x.ratio >= 1 ? String(format: "%.6f/1.000000", x.ratio) : String(format: "1.000000/%.6f", 1 / x.ratio)
                return ["date": day.string(from: x.date), "split": r]
            }
        case .div:
            return [] as [Any]   // dividends are not stored
        case .coverage:
            return BarInterval.allCases.compactMap { iv -> [String: Any]? in
                let b = store.bars(s, iv)
                guard let f = b.first, let l = b.last else { return nil }
                return ["interval": iv.rawValue, "bars": b.count, "from": stamp.string(from: f.time), "to": stamp.string(from: l.time)]
            }
        }
    }

    static func exchange(of i: Instrument) -> String {
        if let dot = i.symbol.lastIndex(of: ".") { return String(i.symbol[i.symbol.index(after: dot)...]) }
        return i.exchange
    }

    static func row(_ i: Instrument) -> [String: Any] {
        let code = i.symbol.lastIndex(of: ".").map { String(i.symbol[..<$0]) } ?? i.symbol
        return ["Code": code, "Exchange": exchange(of: i), "Name": i.name, "Type": i.type, "Currency": i.currency]
    }

    /// Pretty JSON text of an answer, cut at `limit` characters.
    public static func text(_ answer: Any, limit: Int = 400_000) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: answer, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]) else { return "\(answer)" }
        let t = String(decoding: d, as: UTF8.self)
        return t.count > limit ? String(t.prefix(limit)) + "\n… (cut off)" : t
    }
}
