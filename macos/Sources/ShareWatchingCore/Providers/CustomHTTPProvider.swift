// SPDX-License-Identifier: Apache-2.0
// The no-code provider: describe any REST/JSON market-data API (your own server, Polygon,
// Alpaca, Twelve Data, Alpha Vantage, Binance, ...) with URL templates and JSON field mappings.
//
// URL placeholders: {symbol} {symbols} {query} {interval} {from} {to} {apiKey} and {<any field>}.
// Header values may use the same placeholders (e.g. "Authorization": "Bearer {apiKey}").
import Foundation

public struct CustomHTTPProfile: Codable, Hashable, Sendable {
    public enum Layout: String, Codable, CaseIterable, Identifiable, Sendable {
        /// An array of rows: objects ({"t":..,"o":..}) or arrays ([t, o, h, l, c, v]: use "[0]" paths).
        case rows = "Array of rows"
        /// Parallel arrays: {"t":[...], "o":[...], ...} (Yahoo, Finnhub style).
        case columns = "Parallel arrays"
        /// An object keyed by time: {"2024-01-02": {"1. open": ...}} (Alpha Vantage style).
        case keyedByTime = "Object keyed by time"
        public var id: String { rawValue }
    }

    public struct BarMapping: Codable, Hashable, Sendable {
        public var listPath = "$"
        public var layout = Layout.rows
        public var time = "t", open = "o", high = "h", low = "l", close = "c", volume = "v"
        public var timeFormat = TimeFormat.auto
        public init() {}
    }

    public struct QuoteMapping: Codable, Hashable, Sendable {
        /// Template; use {symbol} for one-per-request or {symbols} (comma-joined) for batches.
        public var urlTemplate = ""
        public var listPath = "$"
        public var symbol = "symbol", price = "price", previousClose = "previousClose", time = ""
        public var timeFormat = TimeFormat.auto
        public init() {}
    }

    public struct SearchMapping: Codable, Hashable, Sendable {
        public var urlTemplate = ""
        public var listPath = "$"
        public var symbol = "symbol", name = "name", exchange = "exchange", currency = "currency", type = "type"
        public init() {}
    }

    public var baseURL = "https://api.example.com"
    public var headers: [String: String] = [:]
    public var barsURLTemplate = "/bars/{symbol}?interval={interval}&from={from}&to={to}"
    /// Provider name per supported interval, e.g. [.d1: "1day"]. Only these are requested natively.
    public var intervalNames: [BarInterval: String] = [.d1: "1d"]
    /// Format of {from} and {to}.
    public var rangeFormat = TimeFormat.unixSeconds
    public var bars = BarMapping()
    public var quotes = QuoteMapping()
    public var search = SearchMapping()
    public var minPollSeconds = 60
    public var testSymbol = "AAPL"

    public init() {}
}

public struct CustomHTTPProvider: MarketDataProvider {
    public let id: String
    public let displayName: String
    let profile: CustomHTTPProfile
    let settings: ProviderSettings
    let fetch: HTTPFetcher

    public init(id: String, name: String, profile: CustomHTTPProfile, settings: ProviderSettings,
                fetch: @escaping HTTPFetcher = HTTP.live) {
        self.id = id
        self.displayName = name
        self.profile = profile
        self.settings = settings
        self.fetch = fetch
    }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(intervals: Set(profile.intervalNames.keys),
                             search: !profile.search.urlTemplate.isEmpty,
                             quotes: true, minPollSeconds: profile.minPollSeconds)
    }

    // MARK: templating

    func fill(_ template: String, _ vars: [String: String], encode: Bool) -> String {
        var all = settings.values
        for (k, v) in vars { all[k] = v }
        var s = template
        for (k, v) in all {
            let value = encode ? (v.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? v) : v
            s = s.replacingOccurrences(of: "{\(k)}", with: value)
        }
        return s
    }

    func makeURL(_ template: String, _ vars: [String: String]) throws -> URL {
        let filled = fill(template, vars, encode: true)
        let full = filled.lowercased().hasPrefix("http") ? filled
            : profile.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
                + filled.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: full) else { throw ProviderError.notConfigured("invalid URL \(full)") }
        return url
    }

    func get(_ template: String, _ vars: [String: String]) async throws -> Any {
        let headers = profile.headers.mapValues { fill($0, vars, encode: false) }
        let secrets = settings.values.values.filter { $0.count >= 8 }
        return try await HTTP.json(try makeURL(template, vars), headers: headers, fetch: fetch, redact: Array(secrets))
    }

    // MARK: provider

    public func search(_ query: String) async throws -> [Instrument] {
        let m = profile.search
        guard !m.urlTemplate.isEmpty else { throw ProviderError.unsupported("search") }
        let json = try await get(m.urlTemplate, ["query": query])
        guard let list = JSONPath.value(json, m.listPath) as? [Any] else { return [] }
        return list.compactMap { row in
            guard let s = JSONPath.string(JSONPath.value(row, m.symbol)) else { return nil }
            func str(_ p: String) -> String { p.isEmpty ? "" : JSONPath.string(JSONPath.value(row, p)) ?? "" }
            return Instrument(symbol: s, name: str(m.name), exchange: str(m.exchange), currency: str(m.currency),
                              type: str(m.type), providerID: id)
        }
    }

    public func bars(for symbol: String, interval: BarInterval, range: DateInterval) async throws -> [Bar] {
        guard let name = profile.intervalNames[interval] else { throw ProviderError.unsupported(interval.rawValue) }
        let json = try await get(profile.barsURLTemplate, [
            "symbol": symbol, "interval": name,
            "from": profile.rangeFormat.format(range.start), "to": profile.rangeFormat.format(range.end),
        ])
        return Self.parseBars(json, profile.bars).filter { $0.time >= range.start && $0.time <= range.end }
    }

    static func parseBars(_ json: Any, _ m: CustomHTTPProfile.BarMapping) -> [Bar] {
        guard let node = JSONPath.value(json, m.listPath) else { return [] }
        func make(_ t: Any?, _ o: Any?, _ h: Any?, _ l: Any?, _ c: Any?, _ v: Any?) -> Bar? {
            guard let time = m.timeFormat.parse(t), let o = JSONPath.double(o), let h = JSONPath.double(h),
                  let l = JSONPath.double(l), let c = JSONPath.double(c) else { return nil }
            let b = Bar(time: time, open: o, high: h, low: l, close: c, volume: JSONPath.double(v))
            return b.isValid ? b : nil
        }
        var bars: [Bar]
        switch m.layout {
        case .rows:
            bars = (node as? [Any] ?? []).compactMap { r in
                make(JSONPath.value(r, m.time), JSONPath.value(r, m.open), JSONPath.value(r, m.high),
                     JSONPath.value(r, m.low), JSONPath.value(r, m.close), m.volume.isEmpty ? nil : JSONPath.value(r, m.volume))
            }
        case .columns:
            let col = { (p: String) -> [Any] in p.isEmpty ? [] : JSONPath.value(node, p) as? [Any] ?? [] }
            let t = col(m.time), o = col(m.open), h = col(m.high), l = col(m.low), c = col(m.close), v = col(m.volume)
            bars = t.indices.compactMap { i in
                guard i < o.count, i < h.count, i < l.count, i < c.count else { return nil }
                return make(t[i], o[i], h[i], l[i], c[i], i < v.count ? v[i] : nil)
            }
        case .keyedByTime:
            bars = (node as? [String: Any] ?? [:]).compactMap { key, r in
                make(key, JSONPath.value(r, m.open), JSONPath.value(r, m.high), JSONPath.value(r, m.low),
                     JSONPath.value(r, m.close), m.volume.isEmpty ? nil : JSONPath.value(r, m.volume))
            }
        }
        return bars.sorted { $0.time < $1.time }
    }

    public func quotes(for symbols: [String]) async throws -> [Quote] {
        let m = profile.quotes
        guard !m.urlTemplate.isEmpty else {
            // No quote endpoint: use the last two daily bars.
            return try await withThrowingTaskGroup(of: Quote?.self) { g in
                for s in symbols {
                    g.addTask {
                        let r = DateInterval(start: .now.addingTimeInterval(-10 * 86_400), end: .now)
                        let b = try await resolvedBars(for: s, interval: .d1, range: r)
                        guard let last = b.last else { return nil }
                        return Quote(symbol: s, price: last.close, previousClose: b.dropLast().last?.close, time: last.time)
                    }
                }
                return try await g.reduce(into: []) { if let q = $1 { $0.append(q) } }
            }
        }
        let batched = m.urlTemplate.contains("{symbols}")
        var out: [Quote] = []
        for chunk in batched ? [symbols] : symbols.map({ [$0] }) {
            let json = try await get(m.urlTemplate, ["symbols": chunk.joined(separator: ","), "symbol": chunk[0]])
            let node = JSONPath.value(json, m.listPath)
            let rows: [Any] = (node as? [Any]) ?? (node.map { [$0] } ?? [])
            for r in rows {
                guard let price = JSONPath.double(JSONPath.value(r, m.price)) else { continue }
                let sym = m.symbol.isEmpty ? chunk[0] : JSONPath.string(JSONPath.value(r, m.symbol)) ?? chunk[0]
                let prev = m.previousClose.isEmpty ? nil : JSONPath.double(JSONPath.value(r, m.previousClose))
                let t = m.time.isEmpty ? Date.now : m.timeFormat.parse(JSONPath.value(r, m.time)) ?? .now
                out.append(Quote(symbol: sym, price: price, previousClose: prev, time: t))
            }
        }
        return out
    }

    public func testConnection() async throws -> String {
        let iv = profile.intervalNames.keys.contains(.d1) ? BarInterval.d1 : profile.intervalNames.keys.sorted { $0.seconds > $1.seconds }.first
        guard let iv else { throw ProviderError.notConfigured("no intervals") }
        let b = try await bars(for: profile.testSymbol, interval: iv,
                               range: DateInterval(start: .now.addingTimeInterval(-max(iv.seconds * 30, 10 * 86_400)), end: .now))
        guard let last = b.last else { throw ProviderError.badResponse("no bars parsed for \(profile.testSymbol) — check the bar mapping") }
        return "\(b.count) \(iv.rawValue) bars for \(profile.testSymbol), last close \(last.close)"
    }
}

extension CharacterSet {
    static let urlQueryValueAllowed: CharacterSet = {
        var c = CharacterSet.urlQueryAllowed
        c.remove(charactersIn: "&=+?#")
        return c
    }()
}
