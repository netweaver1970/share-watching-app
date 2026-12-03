// SPDX-License-Identifier: Apache-2.0
// The data-provider contract. Everything the app shows comes through this protocol, so any
// source (a commercial API, your own server, a local script) can be plugged in.
import Foundation

/// A setting a provider needs (API key, base URL, ...). Secret fields are stored in the Keychain,
/// everything else in the provider's JSON configuration.
public struct ProviderField: Codable, Hashable, Identifiable, Sendable {
    public var key: String
    public var label: String
    public var placeholder: String
    public var secret: Bool
    public var optional: Bool
    public var id: String { key }

    public init(key: String, label: String, placeholder: String = "", secret: Bool = false, optional: Bool = false) {
        self.key = key
        self.label = label
        self.placeholder = placeholder
        self.secret = secret
        self.optional = optional
    }
}

/// What a provider can do. The UI greys out what is missing instead of failing.
public struct ProviderCapabilities: Codable, Hashable, Sendable {
    /// Intervals the provider serves natively. Coarser intervals are built locally.
    public var intervals: Set<BarInterval>
    public var search: Bool
    public var quotes: Bool
    /// Quotes are pushed through `quoteStream` instead of polled.
    public var streaming: Bool
    /// Seconds between quote polls the provider tolerates.
    public var minPollSeconds: Int

    public init(intervals: Set<BarInterval>, search: Bool = true, quotes: Bool = true, streaming: Bool = false,
                minPollSeconds: Int = 30) {
        self.intervals = intervals
        self.search = search
        self.quotes = quotes
        self.streaming = streaming
        self.minPollSeconds = minPollSeconds
    }
}

/// A configured provider instance's settings: non-secret values plus the resolved secrets.
public struct ProviderSettings: Sendable {
    public var values: [String: String]
    public init(values: [String: String] = [:]) { self.values = values }
    public subscript(key: String) -> String? {
        let v = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (v?.isEmpty ?? true) ? nil : v
    }
}

public enum ProviderError: LocalizedError, Sendable {
    case notConfigured(String)
    case unsupported(String)
    case http(status: Int, message: String)
    case unauthorized
    case rateLimited(retryAfter: Int?)
    case unknownSymbol(String)
    case badResponse(String)
    /// The plan's request allowance is used up (HTTP 402), usually until the next day.
    case quotaExceeded(String)
    /// The provider refused a feature the plan doesn't include (e.g. intraday prices).
    case notInPlan(String)
    /// The request planner kept a background request back to save calls for what you open.
    case heldBack(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let what): "Not configured: \(what)"
        case .unsupported(let what): "Not supported by this provider: \(what)"
        case .http(let s, let m): "HTTP \(s): \(m)"
        case .unauthorized: "The provider refused the key (401/403)."
        case .quotaExceeded(let m): "Request limit of your plan reached" + (m.isEmpty ? "" : ": \(m)")
        case .rateLimited(let r): "Rate limited" + (r.map { ", retry after \($0) s" } ?? "")
        case .unknownSymbol(let s): "Unknown symbol \(s)"
        case .badResponse(let m): "Unexpected response: \(m)"
        case .notInPlan(let what): "Your plan doesn't include \(what)."
        case .heldBack(let why): "Held back to save API calls (\(why))."
        }
    }
}

/// Implement this to add a data provider. Register a factory in `ProviderRegistry` (Swift
/// providers), or use the no-code `CustomHTTPProvider` / `CommandProvider` profiles.
public protocol MarketDataProvider: Sendable {
    /// Stable id, also stored in watchlist entries.
    var id: String { get }
    var displayName: String { get }
    var capabilities: ProviderCapabilities { get }

    func search(_ query: String) async throws -> [Instrument]
    /// Bars in ascending time order within `range`, at `interval` (one of `capabilities.intervals`).
    func bars(for symbol: String, interval: BarInterval, range: DateInterval) async throws -> [Bar]
    func quotes(for symbols: [String]) async throws -> [Quote]
    /// Pushed quotes, for providers with `capabilities.streaming`. Default: nil (the app polls).
    func quoteStream(for symbols: [String]) -> AsyncThrowingStream<Quote, Error>?
    /// A cheap call proving the settings work; returns a short human-readable summary.
    func testConnection() async throws -> String
    /// Share splits since `from` (corporate actions). Default: not supported.
    func splits(for symbol: String, from: Date) async throws -> [StockSplit]
    /// The instrument's ISIN, for brokers that find instruments by it. Default: not supported.
    func isin(for instrument: Instrument) async throws -> String?
    /// Whether it can say what a fund holds (shares, bonds, cash); asked before `fundAllocation`.
    var offersFundAllocation: Bool { get }
    /// What a fund holds, by asset class; nil when the provider has nothing for this instrument.
    func fundAllocation(for instrument: Instrument) async throws -> FundAllocation?
}

public struct StockSplit: Codable, Hashable, Sendable {
    public var date: Date
    /// New units per old unit.
    public var ratio: Double
    /// As the provider writes it ("4/1").
    public var label: String
    public init(date: Date, ratio: Double, label: String) {
        self.date = date
        self.ratio = ratio
        self.label = label
    }
}

public extension MarketDataProvider {
    func quoteStream(for symbols: [String]) -> AsyncThrowingStream<Quote, Error>? { nil }

    func splits(for symbol: String, from: Date) async throws -> [StockSplit] { throw ProviderError.unsupported("splits") }

    func isin(for instrument: Instrument) async throws -> String? { throw ProviderError.unsupported("ISIN lookup") }
    var offersFundAllocation: Bool { false }
    func fundAllocation(for instrument: Instrument) async throws -> FundAllocation? { throw ProviderError.unsupported("fund allocations") }

    func testConnection() async throws -> String {
        let q = try await quotes(for: ["AAPL"])
        return q.isEmpty ? "Connected" : "Connected — AAPL \(q[0].price)"
    }

    /// Bars at any interval: native when supported, otherwise aggregated from the finest
    /// supported interval that divides it.
    func resolvedBars(for symbol: String, interval: BarInterval, range: DateInterval) async throws -> [Bar] {
        if capabilities.intervals.contains(interval) {
            return try await bars(for: symbol, interval: interval, range: range)
        }
        guard let source = BarAggregator.bestSource(for: interval, available: capabilities.intervals) else {
            throw ProviderError.unsupported("\(interval.rawValue) bars")
        }
        let raw = try await bars(for: symbol, interval: source, range: range)
        return BarAggregator.aggregate(raw, to: interval)
    }
}
