// SPDX-License-Identifier: Apache-2.0
// EODHD (eodhd.com) — the original app's data source. Symbols are CODE.EXCHANGE, e.g. AAPL.US.
import Foundation

public struct EODHDProvider: MarketDataProvider {
    public let id: String
    public var displayName: String { "EODHD" }
    let apiKey: String
    let baseURL: URL
    let fetch: HTTPFetcher
    /// What the plan was found to allow (see EODHDPlan): intraday prices, real-time streaming.
    let intraday: Availability
    let realtime: Availability
    let fundamentals: Availability

    public static let intradayIntervals: Set<BarInterval> = [.m1, .m5, .h1]

    public var capabilities: ProviderCapabilities {
        // Without intraday prices only daily, weekly and monthly bars. Until a stream is
        // confirmed quotes are polled (delayed 15–20 min, and every poll costs requests).
        ProviderCapabilities(intervals: intraday == .no ? [.d1, .w1, .mn1] : [.m1, .m5, .h1, .d1, .w1, .mn1],
                             streaming: realtime == .yes, minPollSeconds: 300)
    }

    /// `fetch` nil: through the key's shared request planner.
    public init(id: String, settings: ProviderSettings, fetch: HTTPFetcher? = nil) throws {
        guard let key = settings["apiKey"] else { throw ProviderError.notConfigured("EODHD API key") }
        self.id = id
        self.apiKey = key
        self.baseURL = URL(string: settings["baseURL"] ?? "https://eodhd.com/api/")!
        self.fetch = fetch ?? EODHDPlanner.shared(key: key).fetcher
        self.intraday = settings["plan.intraday"].flatMap(Availability.init(rawValue:)) ?? .unknown
        self.realtime = settings["plan.realtime"].flatMap(Availability.init(rawValue:)) ?? .unknown
        self.fundamentals = settings["plan.fundamentals"].flatMap(Availability.init(rawValue:)) ?? .unknown
    }

    func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        var c = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "api_token", value: apiKey), URLQueryItem(name: "fmt", value: "json")]
        return c.url!
    }

    func get(_ path: String, _ query: [String: String] = [:]) async throws -> Any {
        try await HTTP.json(url(path, query), fetch: fetch, redact: [apiKey])
    }

    public func search(_ query: String) async throws -> [Instrument] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let rows = try await get("search/\(q)", ["limit": "30"]) as? [[String: Any]] ?? []
        return rows.compactMap { r in
            guard let code = JSONPath.string(r["Code"]), let ex = JSONPath.string(r["Exchange"]) else { return nil }
            return Instrument(symbol: "\(code).\(ex)", name: JSONPath.string(r["Name"]) ?? "", exchange: ex,
                              currency: JSONPath.string(r["Currency"]) ?? "", type: JSONPath.string(r["Type"]) ?? "",
                              providerID: id)
        }
    }

    /// The search answers with the ISIN of each listing: one call, for the code of the symbol.
    public func isin(for instrument: Instrument) async throws -> String? {
        let parts = instrument.symbol.split(separator: ".", maxSplits: 1).map(String.init)
        guard let code = parts.first, !code.isEmpty else { return nil }
        let exchange = parts.count > 1 ? parts[1] : nil
        let rows = try await get("search/\(code)", ["limit": "50"]) as? [[String: Any]] ?? []
        return Self.isin(in: rows, code: code, exchange: exchange)
    }

    /// Fundamentals cost 10 calls and are in the Fundamentals and All-In-One plans only.
    public var offersFundAllocation: Bool { fundamentals != .no }

    /// The fund's asset allocation from its fundamentals (one request, 10 API calls).
    public func fundAllocation(for instrument: Instrument) async throws -> FundAllocation? {
        guard fundamentals != .no else { throw ProviderError.notInPlan("fundamentals (what a fund holds)") }
        let o: Any
        do {
            o = try await get("fundamentals/\(instrument.symbol)", ["filter": "General,ETF_Data"])
        } catch ProviderError.unauthorized {
            // The key works for prices, so a refusal here is the plan.
            throw ProviderError.notInPlan("fundamentals (what a fund holds)")
        }
        return Self.fundAllocation(o, date: .now)
    }

    /// Reads General and ETF_Data (or a whole fundamentals answer). A company's shares are all
    /// shares; a fund without an asset allocation gives nil.
    static func fundAllocation(_ o: Any, date: Date) -> FundAllocation? {
        guard let d = o as? [String: Any] else { return nil }
        let general = d["General"] as? [String: Any]
        let type = (general.flatMap { JSONPath.string($0["Type"]) } ?? "").lowercased()
        if type.contains("stock") { return FundAllocation(mix: .only(.shares), other: 0, source: "EODHD", date: date) }
        let etf = d["ETF_Data"] as? [String: Any] ?? (d["Asset_Allocation"] != nil ? d : nil)
        guard let alloc = etf?["Asset_Allocation"] as? [String: Any] else { return nil }
        return FundAllocation.from(alloc.compactMapValues { v -> Double? in
            guard let e = v as? [String: Any] else { return JSONPath.double(v) }
            return JSONPath.double(e["Net_Assets_%"]) ?? JSONPath.double(e["Long_%"])
        }, source: "EODHD", date: date)
    }

    /// The ISIN of the row for this code (and exchange, when the symbol has one).
    static func isin(in rows: [[String: Any]], code: String, exchange: String?) -> String? {
        let same = rows.filter { JSONPath.string($0["Code"])?.caseInsensitiveCompare(code) == .orderedSame }
        let listed = exchange.map { ex in same.filter { JSONPath.string($0["Exchange"])?.caseInsensitiveCompare(ex) == .orderedSame } } ?? same
        return listed.lazy.compactMap { JSONPath.string($0["ISIN"]).map { $0.uppercased() } }.first(where: ISIN.isValid)
    }

    public func bars(for symbol: String, interval: BarInterval, range: DateInterval) async throws -> [Bar] {
        switch interval {
        case .d1, .w1, .mn1:
            let period = interval == .d1 ? "d" : interval == .w1 ? "w" : "m"
            let rows = try await get("eod/\(symbol)", ["from": TimeFormat.date.format(range.start),
                                                       "to": TimeFormat.date.format(range.end), "period": period])
            try Self.expectRows(rows)
            return Self.parseBars(rows, timeKey: "date", format: .date)
        case .m1, .m5, .h1:
            // EODHD caps one intraday request at 120 days (1m), 600 days (5m) or 7200 days (1h).
            let maxDays: Double = interval == .m1 ? 120 : interval == .m5 ? 600 : 7_200
            var out: [Bar] = []
            var from = range.start
            while from < range.end {
                let to = min(range.end, from.addingTimeInterval(maxDays * 86_400))
                guard intraday != .no else { throw ProviderError.notInPlan("intraday prices") }
                let rows: Any
                do {
                    rows = try await get("intraday/\(symbol)", ["interval": interval.rawValue,
                                                                "from": TimeFormat.unixSeconds.format(from),
                                                                "to": TimeFormat.unixSeconds.format(to)])
                } catch ProviderError.unauthorized {
                    // The key works for other data, so a 403 here is the plan (or this market).
                    throw ProviderError.notInPlan("intraday prices")
                }
                out += Self.parseBars(rows, timeKey: "timestamp", format: .unixSeconds)
                from = to
            }
            return out
        default:
            throw ProviderError.unsupported(interval.rawValue)
        }
    }

    /// EODHD answers some refusals (e.g. history beyond the plan) with an object or a string, not rows.
    static func expectRows(_ json: Any) throws {
        if json is [Any] { return }
        let text = (json as? [String: Any]).flatMap { JSONPath.string($0["message"]) ?? JSONPath.string($0["error"]) }
            ?? (json as? String) ?? "unexpected answer"
        throw ProviderError.badResponse(text)
    }

    static func parseBars(_ json: Any, timeKey: String, format: TimeFormat) -> [Bar] {
        (json as? [[String: Any]] ?? []).compactMap { r in
            guard let t = format.parse(r[timeKey]),
                  let o = JSONPath.double(r["open"]), let h = JSONPath.double(r["high"]),
                  let l = JSONPath.double(r["low"]), let c = JSONPath.double(r["close"]) else { return nil }
            let b = Bar(time: t, open: o, high: h, low: l, close: c, volume: JSONPath.double(r["volume"]))
            return b.isValid ? b : nil
        }
    }

    public func quotes(for symbols: [String]) async throws -> [Quote] {
        guard let first = symbols.first else { return [] }
        var q: [String: String] = [:]
        if symbols.count > 1 { q["s"] = symbols.dropFirst().joined(separator: ",") }
        let json = try await get("real-time/\(first)", q)
        let rows = (json as? [[String: Any]]) ?? [(json as? [String: Any]) ?? [:]]
        return rows.compactMap { r in
            guard let code = JSONPath.string(r["code"]), let price = JSONPath.double(r["close"]) else { return nil }
            let t = TimeFormat.unixSeconds.parse(r["timestamp"]) ?? .now
            return Quote(symbol: code, price: price, previousClose: JSONPath.double(r["previousClose"]), time: t, delayed: true)
        }
    }

    /// Splits, e.g. [{"date":"2020-08-31","split":"4.000000/1.000000"}] (one API call).
    public func splits(for symbol: String, from: Date) async throws -> [StockSplit] {
        let rows = try await get("splits/\(symbol)", ["from": TimeFormat.date.format(from)])
        try Self.expectRows(rows)
        return Self.parseSplits(rows)
    }

    static func parseSplits(_ json: Any) -> [StockSplit] {
        (json as? [[String: Any]] ?? []).compactMap { r in
            guard let d = TimeFormat.date.parse(r["date"]), let text = JSONPath.string(r["split"]) else { return nil }
            let p = text.split(separator: "/").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard p.count == 2, p[0] > 0, p[1] > 0 else { return nil }
            func n(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...4)).grouping(.never)) }
            return StockSplit(date: d, ratio: p[0] / p[1], label: "\(n(p[0]))-for-\(n(p[1]))")
        }
    }

    /// The account (/user): plan name, allowance and data feeds. It costs no API call.
    public func account() async throws -> [String: Any] {
        try await get("user") as? [String: Any] ?? [:]
    }

    public func testConnection() async throws -> String {
        let user = try await account()
        let plan = JSONPath.string(user["subscriptionType"]) ?? "unknown plan"
        let used = JSONPath.string(user["apiRequests"]) ?? "?"
        let limit = JSONPath.string(user["dailyRateLimit"]) ?? "?"
        return "EODHD: \(plan), \(used)/\(limit) requests used today"
    }
}
