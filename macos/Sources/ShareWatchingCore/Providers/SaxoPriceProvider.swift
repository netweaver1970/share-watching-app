// SPDX-License-Identifier: Apache-2.0
// Prices from Saxo Bank's OpenAPI, through a Saxo connection you signed in to (Settings →
// Brokers). Read-only: it asks for instruments (/ref/v1/instruments), latest prices with bid and
// ask (/trade/v1/infoprices/list) and price history (/chart/v3/charts); it never places orders.
// Saxo has no daily allowance, only 120 requests a minute per service group. Prices are delayed
// (usually 15 minutes) unless the account pays for real-time data; a SIM (test) account sees
// prices only for what its linked live account can trade.
import Foundation

public actor SaxoPriceProvider: MarketDataProvider {
    public nonisolated let id: String
    public nonisolated let displayName: String
    let broker: SaxoBroker
    /// Saxo symbol ("VWCE:xetr") → instrument key, learnt from searches.
    private var keys: [String: SaxoKey] = [:]

    public init(id: String, name: String, broker: SaxoBroker) {
        self.id = id
        displayName = name
        self.broker = broker
    }

    /// The provider kind; the app builds it from the chosen Saxo connection.
    public static var kind: ProviderKind {
        ProviderKind(id: ProviderRegistry.saxoPrices, name: "Saxo Bank (prices)",
                     summary: "Delayed prices, bid and ask, and price history from your Saxo connection (Settings → Brokers). No daily call limit; it never places orders.",
                     fields: []) { _, _ in
            throw ProviderError.notConfigured("a Saxo connection: add one under Settings → Brokers and sign in")
        }
    }

    public nonisolated var capabilities: ProviderCapabilities {
        ProviderCapabilities(intervals: [.m1, .m5, .m15, .m30, .h1, .h4, .d1, .w1, .mn1], search: true, quotes: true,
                             minPollSeconds: 60)
    }

    // MARK: instruments

    /// An instrument at Saxo: its Uic and asset type.
    public struct SaxoKey: Hashable, Sendable {
        public var uic: String
        public var assetType: String
        public init(uic: String, assetType: String) {
            self.uic = uic
            self.assetType = assetType
        }
        /// The symbol the app keeps for it: "12345:Etf".
        public var symbol: String { "\(uic):\(assetType)" }

        /// "12345:Etf" (a Uic and an asset type) or nil for a Saxo symbol like "VWCE:xetr".
        public static func parse(_ symbol: String) -> SaxoKey? {
            let p = symbol.split(separator: ":", maxSplits: 1).map(String.init)
            guard p.count == 2, !p[0].isEmpty, p[0].allSatisfy(\.isNumber), let f = p[1].first, f.isUppercase else { return nil }
            return SaxoKey(uic: p[0], assetType: p[1])
        }
    }

    static let assetTypes = "Stock,Etf,Etc,Etn,Fund"

    public func search(_ query: String) async throws -> [Instrument] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let rows = try await Self.rows(call("/ref/v1/instruments", ["Keywords": q, "AssetTypes": Self.assetTypes]))
        let found = Self.instruments(rows, providerID: id)
        for (inst, key) in found { keys[inst.symbol.lowercased()] = key }
        return found.map(\.0)
    }

    /// Saxo's whole list of one asset type (StockIndex, CfdOnIndex), asked once.
    private var indexLists: [String: [(Instrument, SaxoKey)]] = [:]

    func indexList(_ assetType: String) async throws -> [(Instrument, SaxoKey)] {
        if let l = indexLists[assetType] { return l }
        var rows: [[String: Any]] = []
        while rows.count < 5_000 {
            let page = Self.rows(try await call("/ref/v1/instruments", ["AssetTypes": assetType, "$top": "1000", "$skip": String(rows.count)]))
            rows += page
            if page.count < 1_000 { break }
        }
        let l = Self.instruments(rows, providerID: id)
        indexLists[assetType] = l
        return l
    }

    /// An index at Saxo by one of its names, as `assetType` (StockIndex, or CfdOnIndex for a CFD
    /// that follows it): its symbol ("uic:Type"), nil when not found. Saxo's whole list of that
    /// type first (its keyword search misses some names), then a search by each name.
    public func findIndex(_ names: [String], assetType: String) async throws -> String? {
        let names = names.filter { !$0.isEmpty }
        if let all = try? await indexList(assetType), let k = Self.pickIndex(all, names: names) { return k.symbol }
        for name in names {
            let rows = try await Self.rows(call("/ref/v1/instruments", ["Keywords": name, "AssetTypes": assetType]))
            if let k = Self.bestIndex(Self.instruments(rows, providerID: id), name: name) { return k.symbol }
        }
        return nil
    }

    static func norm(_ x: String) -> String { x.lowercased().filter { $0.isLetter || $0.isNumber } }
    /// Saxo's symbol without its market suffix: "UK100.I" → "uk100".
    static func normSymbol(_ x: String) -> String { norm(String(x.split(separator: ".").first ?? "")) }

    /// In a whole list: the one whose description or symbol is one of the names, else the shortest
    /// that starts with one (never one that merely contains it: "DAX" is in "TecDAX" and "MDAX").
    static func pickIndex(_ found: [(Instrument, SaxoKey)], names: [String]) -> SaxoKey? {
        let ns = names.map(norm).filter { !$0.isEmpty }
        let cands = found.map { (name: norm($0.0.name), symbol: normSymbol($0.0.symbol), key: $0.1) }
        for n in ns { if let c = cands.first(where: { $0.name == n || $0.symbol == n }) { return c.key } }
        for n in ns {
            if let c = cands.filter({ $0.name.hasPrefix(n) || $0.symbol.hasPrefix(n) }).min(by: { $0.name.count < $1.name.count }) { return c.key }
        }
        return nil
    }

    /// The answer that names the index: by description or Saxo's symbol, the same, then one that
    /// starts with or contains it (spaces and signs ignored). None otherwise: a wrong index is
    /// worse than none.
    static func bestIndex(_ found: [(Instrument, SaxoKey)], name: String) -> SaxoKey? {
        let n = norm(name)
        guard !n.isEmpty else { return nil }
        let names = found.map { ([norm($0.0.name), norm($0.0.symbol)], $0.1) }
        for test in [{ (x: String) in x == n }, { $0.hasPrefix(n) }, { $0.contains(n) }] {
            if let hit = names.first(where: { $0.0.contains(where: test) }) { return hit.1 }
        }
        return nil
    }

    /// Search answers as instruments with their Saxo key (the symbol is Saxo's, e.g. "VWCE:xetr").
    static func instruments(_ rows: [[String: Any]], providerID: String) -> [(Instrument, SaxoKey)] {
        rows.compactMap { r in
            guard (r["SummaryType"] as? String).map({ $0 == "Instrument" }) ?? true,
                  let uic = SaxoBroker.string(r["Identifier"]), let type = r["AssetType"] as? String else { return nil }
            let key = SaxoKey(uic: uic, assetType: type)
            let symbol = (r["Symbol"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key.symbol
            return (Instrument(symbol: symbol, name: (r["Description"] as? String) ?? "", exchange: (r["ExchangeId"] as? String) ?? "",
                               currency: (r["CurrencyCode"] as? String) ?? "", type: type, providerID: providerID), key)
        }
    }

    /// Candidates for an instrument kept at another source: by ISIN when known, else by its code;
    /// listings on the same exchange and in the same currency first.
    public func matches(for inst: Instrument, isin: String?) async throws -> [(Instrument, SaxoKey)] {
        let code = inst.symbol.split(separator: ".").first.map(String.init) ?? inst.symbol
        let q = (isin?.isEmpty == false) ? isin! : code
        let rows = try await Self.rows(call("/ref/v1/instruments", ["Keywords": q, "AssetTypes": Self.assetTypes]))
        return Self.rank(Self.instruments(rows, providerID: id), for: inst)
    }

    /// Every exchange listing of the same fund or share at Saxo: by ISIN when known (Saxo's search
    /// answers each listing of it), else those with the description of the best match by code.
    /// `primary` marks Saxo's primary listing.
    public func listings(of inst: Instrument, isin: String?) async throws -> [SaxoListing] {
        let byISIN = isin?.isEmpty == false
        let code = inst.symbol.split(whereSeparator: { $0 == "." || $0 == ":" }).first.map(String.init) ?? inst.symbol
        let rows = try await Self.rows(call("/ref/v1/instruments", ["Keywords": byISIN ? isin! : code, "AssetTypes": Self.assetTypes]))
        let found = Self.listings(rows, of: inst, byISIN: byISIN, providerID: id)
        for l in found { keys[l.instrument.symbol.lowercased()] = l.key }
        return found
    }

    public struct SaxoListing: Sendable {
        public var instrument: Instrument
        public var key: SaxoKey
        public var primary: Bool
    }

    static func listings(_ rows: [[String: Any]], of inst: Instrument, byISIN: Bool, providerID: String) -> [SaxoListing] {
        var primaries: [String: String] = [:]
        for r in rows {
            if let uic = SaxoBroker.string(r["Identifier"]), let p = SaxoBroker.string(r["PrimaryListing"]) { primaries[uic] = p }
        }
        // Funds at Saxo are bought from the fund, not on an exchange.
        var found = instruments(rows, providerID: providerID).filter { $0.1.assetType != "Fund" }
        if !byISIN {
            // Searched by code: other funds can answer too; keep the best match's own listings.
            found = rank(found, for: inst)
            guard let top = found.first else { return [] }
            found = found.filter { norm($0.0.name) == norm(top.0.name) }
        }
        return found.map { SaxoListing(instrument: $0.0, key: $0.1, primary: primaries[$0.1.uic] == $0.1.uic) }
    }

    static func rank(_ found: [(Instrument, SaxoKey)], for inst: Instrument) -> [(Instrument, SaxoKey)] {
        let code = (inst.symbol.split(separator: ".").first.map(String.init) ?? inst.symbol).lowercased()
        let exchange = inst.symbol.split(separator: ".").dropFirst().first.map { String($0).lowercased() } ?? inst.exchange.lowercased()
        func score(_ c: Instrument) -> Int {
            let saxoCode = (c.symbol.split(separator: ":").first.map(String.init) ?? c.symbol).lowercased()
            var s = 0
            if saxoCode == code { s += 4 }
            if !inst.currency.isEmpty, c.currency.caseInsensitiveCompare(inst.currency) == .orderedSame { s += 2 }
            if !exchange.isEmpty, Self.sameExchange(c.exchange, exchange) { s += 3 }
            return s
        }
        return found.enumerated().sorted { a, b in
            let (sa, sb) = (score(a.element.0), score(b.element.0))
            return sa != sb ? sa > sb : a.offset < b.offset
        }.map(\.element)
    }

    /// Saxo's exchange ids next to the codes other sources use (EODHD: XETRA, PA, AS, BR, LSE…).
    static func sameExchange(_ saxo: String, _ other: String) -> Bool {
        let s = saxo.lowercased(), o = other.lowercased()
        if s == o { return true }
        let aliases: [String: [String]] = ["xetr": ["xetra", "de", "f"], "par": ["pa"], "ams": ["as"], "bru": ["br"],
                                           "lse_etf": ["lse", "l"], "lse": ["lse", "l"], "mil_etf": ["mi"], "swx_etf": ["sw"],
                                           "nasdaq": ["us"], "nyse": ["us"], "nyse_arca": ["us"]]
        return aliases[s]?.contains(o) == true || s.hasPrefix(o + "_")
    }

    /// The Saxo key of a symbol: "12345:Etf" as it is, a Saxo symbol from a search (or a new one).
    func key(_ symbol: String) async throws -> SaxoKey {
        if let k = SaxoKey.parse(symbol) { return k }
        if let k = keys[symbol.lowercased()] { return k }
        let rows = try await Self.rows(call("/ref/v1/instruments", ["Keywords": symbol, "AssetTypes": Self.assetTypes]))
        for (inst, k) in Self.instruments(rows, providerID: id) { keys[inst.symbol.lowercased()] = k }
        guard let k = keys[symbol.lowercased()] else { throw ProviderError.unknownSymbol(symbol) }
        return k
    }

    // MARK: prices

    public func quotes(for symbols: [String]) async throws -> [Quote] {
        var byKey: [SaxoKey: String] = [:]
        for s in symbols { byKey[try await key(s)] = s }
        var out: [Quote] = []
        // One asset type per request (Saxo's rule), 50 instruments at a time.
        for (type, ks) in Dictionary(grouping: byKey.keys, by: \.assetType) {
            for chunk in stride(from: 0, to: ks.count, by: 50).map({ Array(ks[$0..<min($0 + 50, ks.count)]) }) {
                let j = try await call("/trade/v1/infoprices/list", ["AssetType": type, "Uics": chunk.map(\.uic).joined(separator: ","),
                                                                     "FieldGroups": "Quote,PriceInfo,PriceInfoDetails"])
                for (k, q) in Self.parseQuotes(j) { if let s = byKey[k] { out.append(Quote(symbol: s, price: q.price, previousClose: q.previousClose, time: q.time, delayed: q.delayed, bid: q.bid, ask: q.ask)) } }
            }
        }
        return out
    }

    static func parseQuotes(_ j: [String: Any]) -> [(SaxoKey, Quote)] {
        (j["Data"] as? [[String: Any]] ?? []).compactMap { r in
            guard let uic = SaxoBroker.string(r["Uic"]), let type = r["AssetType"] as? String else { return nil }
            let q = r["Quote"] as? [String: Any] ?? [:], d = r["PriceInfoDetails"] as? [String: Any] ?? [:]
            func positive(_ v: Any?) -> Double? { SaxoBroker.number(v).flatMap { $0 > 0 ? $0 : nil } }
            let bid = positive(q["Bid"]), ask = positive(q["Ask"])
            let mid = positive(q["Mid"]) ?? ((bid != nil && ask != nil) ? (bid! + ask!) / 2 : nil)
            guard let price = positive(d["LastTraded"]) ?? mid ?? positive(d["LastClose"]) else { return nil }
            let time = (r["LastUpdated"] as? String).flatMap(parseTime) ?? .now
            let delay = SaxoBroker.number(q["DelayedByMinutes"]) ?? 0
            return (SaxoKey(uic: uic, assetType: type),
                    Quote(symbol: "\(uic):\(type)", price: price, previousClose: positive(d["LastClose"]), time: time,
                          delayed: delay > 0, bid: bid, ask: ask))
        }
    }

    public func bars(for symbol: String, interval: BarInterval, range: DateInterval) async throws -> [Bar] {
        let k = try await key(symbol)
        let horizon: Int = switch interval {
        case .m1: 1
        case .m5: 5
        case .m15: 15
        case .m30: 30
        case .h1: 60
        case .h4: 240
        case .d1: 1_440
        case .w1: 10_080
        case .mn1: 43_200
        }
        var out: [Bar] = []
        var upTo = range.end
        // 1200 samples a request, backwards from the end; at most 10 requests.
        for _ in 0..<10 {
            let j: [String: Any]
            do {
                j = try await call("/chart/v3/charts", ["AssetType": k.assetType, "Uic": k.uic, "Horizon": String(horizon), "Count": "1200",
                                                        "Mode": "UpTo", "Time": Self.isoTime.string(from: upTo)])
            } catch {
                if out.isEmpty { throw error }   // an older page that fails ends the history there
                break
            }
            let page = Self.parseBars(j)
            guard let first = page.first else { break }
            out = page.filter { $0.time < (out.first?.time ?? .distantFuture) } + out
            if first.time <= range.start || page.count < 1200 { break }
            upTo = first.time.addingTimeInterval(-1)
        }
        return out.filter { range.start <= $0.time && $0.time <= range.end }
    }

    /// The last `count` daily bars in one request (for the average volume of a listing).
    public func recentDailyBars(_ symbol: String, count: Int = 30) async throws -> [Bar] {
        let k = try await key(symbol)
        return Self.parseBars(try await call("/chart/v3/charts", ["AssetType": k.assetType, "Uic": k.uic, "Horizon": "1440", "Count": String(count)]))
    }

    static func parseBars(_ j: [String: Any]) -> [Bar] {
        (j["Data"] as? [[String: Any]] ?? []).compactMap { r in
            guard let t = (r["Time"] as? String).flatMap(parseTime) else { return nil }
            func v(_ k: String) -> Double? {
                SaxoBroker.number(r[k]) ?? {
                    guard let b = SaxoBroker.number(r[k + "Bid"]), let a = SaxoBroker.number(r[k + "Ask"]) else { return nil }
                    return (a + b) / 2
                }()
            }
            guard let c = v("Close"), c > 0 else { return nil }
            let o = v("Open") ?? c
            return Bar(time: t, open: o, high: v("High") ?? max(o, c), low: v("Low") ?? min(o, c), close: c, volume: SaxoBroker.number(r["Volume"]))
        }.sorted { $0.time < $1.time }
    }

    public func testConnection() async throws -> String {
        do {
            return try await broker.testConnection() + " Prices come from this connection; most are delayed by 15 minutes."
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: requests

    func call(_ path: String, _ query: [String: String]) async throws -> [String: Any] {
        do {
            let data = try await broker.readJSON(path, query: query)
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        } catch {
            throw Self.map(error)
        }
    }

    /// Broker errors in the terms of a data provider.
    static func map(_ error: Error) -> Error {
        switch error as? BrokerError {
        case .notSignedIn(let who): ProviderError.notConfigured("sign in to \(who) under Settings → Brokers")
        case .http(let status, let message): status == 429 ? ProviderError.rateLimited(retryAfter: 60) : ProviderError.http(status: status, message: message)
        case .rejected(let m): ProviderError.badResponse(m)
        default: error
        }
    }

    /// The array of a search answer, whether it comes bare or in Data.
    static func rows(_ j: [String: Any]) -> [[String: Any]] { j["Data"] as? [[String: Any]] ?? [] }

    nonisolated(unsafe) static let isoTime: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseTime(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? isoTime.date(from: s)
    }
}

extension AppData {
    /// The Saxo connection a "Saxo Bank (prices)" provider uses: the one it names, else a SIM one,
    /// else any.
    public func saxoPriceConnection(_ c: ProviderConfiguration) -> BrokerConfiguration? {
        let saxo = brokers.filter { $0.kind == BrokerRegistry.saxo }
        if let id = c.values["connection"], let b = saxo.first(where: { $0.id == id }) { return b }
        return saxo.first { $0.values["environment"] != "live" } ?? saxo.first
    }
}
