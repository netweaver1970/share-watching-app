// SPDX-License-Identifier: Apache-2.0
// EODHD (eodhd.com) — the original app's data source. Symbols are CODE.EXCHANGE, e.g. AAPL.US.
import Foundation

public struct EODHDProvider: MarketDataProvider {
    public let id: String
    public var displayName: String { "EODHD" }
    let apiKey: String
    let baseURL: URL
    let fetch: HTTPFetcher

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(intervals: [.m1, .m5, .h1, .d1, .w1, .mn1], minPollSeconds: 300)  // quotes are delayed 15–20 min anyway, and every poll costs requests
    }

    public init(id: String, settings: ProviderSettings, fetch: @escaping HTTPFetcher = HTTP.live) throws {
        guard let key = settings["apiKey"] else { throw ProviderError.notConfigured("EODHD API key") }
        self.id = id
        self.apiKey = key
        self.baseURL = URL(string: settings["baseURL"] ?? "https://eodhd.com/api/")!
        self.fetch = fetch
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
                let rows = try await get("intraday/\(symbol)", ["interval": interval.rawValue,
                                                                "from": TimeFormat.unixSeconds.format(from),
                                                                "to": TimeFormat.unixSeconds.format(to)])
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

    public func testConnection() async throws -> String {
        let user = try await get("user") as? [String: Any] ?? [:]
        let plan = JSONPath.string(user["subscriptionType"]) ?? "unknown plan"
        let used = JSONPath.string(user["apiRequests"]) ?? "?"
        let limit = JSONPath.string(user["dailyRateLimit"]) ?? "?"
        return "EODHD: \(plan), \(used)/\(limit) requests used today"
    }
}
