// SPDX-License-Identifier: Apache-2.0
// Exchange rates for showing everything in one base currency. Rates are the ECB's daily euro
// reference rates (free, no key, no request allowance used); other pairs cross through the euro.
import Foundation

public enum Currencies {
    /// Quotes in minor units: London in pence (GBX), Johannesburg in cents (ZAc), Tel Aviv in agorot.
    public static func major(_ code: String) -> (code: String, factor: Double) {
        switch code {
        case "GBX", "GBp", "GBPX": ("GBP", 0.01)
        case "ZAc", "ZAC": ("ZAR", 0.01)
        case "ILA", "ILa": ("ILS", 0.01)
        case "USX": ("USD", 0.01)
        default: (code.uppercased(), 1)
        }
    }

    public static func symbol(_ code: String) -> String {
        switch code.uppercased() {
        case "EUR": "€"
        case "USD": "$"
        case "GBP": "£"
        case "JPY": "¥"
        default: code.uppercased()
        }
    }

    /// Base currencies offered (the ECB publishes these against the euro).
    public static let common = ["EUR", "USD", "GBP", "CHF", "SEK", "NOK", "DKK", "PLN", "CZK", "HUF", "JPY", "CAD", "AUD", "ZAR"]
}

/// Units of each currency per euro, by day.
public struct FXTable: Codable, Sendable, Equatable {
    public var days: [Date]
    public var rates: [[String: Double]]
    public var fetched: Date

    public init(days: [Date] = [], rates: [[String: Double]] = [], fetched: Date = .now) {
        self.days = days
        self.rates = rates
        self.fetched = fetched
    }

    public var latestDay: Date? { days.last }

    /// The rates of the last day at or before `date` (the latest when nil).
    func day(_ date: Date?) -> [String: Double]? {
        guard !days.isEmpty else { return nil }
        guard let date else { return rates.last }
        var lo = 0, hi = days.count - 1
        if date < days[0] { return rates[0] }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if days[mid] <= date { lo = mid } else { hi = mid - 1 }
        }
        return rates[lo]
    }

    /// Multiply an amount quoted in `from` by this to get it in `to` (major units), at the
    /// rate of `date` (or the latest). nil when a currency has no rate.
    public func factor(from: String, to: String, on date: Date? = nil) -> Double? {
        let f = Currencies.major(from), t = Currencies.major(to)
        if f.code == t.code { return f.factor / t.factor }
        guard let r = day(date) else { return nil }
        func perEuro(_ c: String) -> Double? { c == "EUR" ? 1 : r[c] }
        guard let a = perEuro(f.code), let b = perEuro(t.code), a > 0 else { return nil }
        return f.factor * b / a / t.factor
    }

    /// Adds days from another table (newer values win).
    public func merged(_ other: FXTable) -> FXTable {
        var byDay: [Date: [String: Double]] = [:]
        for (d, r) in zip(days, rates) { byDay[d] = r }
        for (d, r) in zip(other.days, other.rates) { byDay[d] = r }
        let sorted = byDay.keys.sorted()
        return FXTable(days: sorted, rates: sorted.map { byDay[$0]! }, fetched: max(fetched, other.fetched))
    }
}

public enum ECBRates {
    public static let daily = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!
    public static let history = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-hist.xml")!

    /// Parses the ECB's eurofxref XML: <Cube time="…"> days holding <Cube currency="…" rate="…"/>.
    public static func parse(_ xml: String, fetched: Date = .now) -> FXTable {
        var days: [Date: [String: Double]] = [:]
        var current: Date?
        let tags = xml.components(separatedBy: "<Cube").dropFirst()
        for tag in tags {
            if let t = attribute("time", tag), let d = TimeFormat.date.parse(t) {
                current = d
                days[d] = days[d] ?? [:]
            } else if let c = attribute("currency", tag), let r = attribute("rate", tag).flatMap(Double.init), let d = current {
                days[d]?[c] = r
            }
        }
        let sorted = days.keys.sorted()
        return FXTable(days: sorted, rates: sorted.map { days[$0]! }, fetched: fetched)
    }

    static func attribute(_ name: String, _ tag: String) -> String? {
        for q in ["'", "\""] {
            if let r = tag.range(of: name + "=" + q) {
                let rest = tag[r.upperBound...]
                if let end = rest.firstIndex(of: Character(q)) { return String(rest[..<end]) }
            }
        }
        return nil
    }

    public static func fetch(_ url: URL, fetch: HTTPFetcher = HTTP.live) async throws -> FXTable {
        let (data, status) = try await fetch(URLRequest(url: url, timeoutInterval: 60))
        guard (200..<300).contains(status) else { throw ProviderError.http(status: status, message: "ECB exchange rates") }
        let t = parse(String(decoding: data, as: UTF8.self))
        guard !t.days.isEmpty else { throw ProviderError.badResponse("no exchange rates in the ECB file") }
        return t
    }
}

public extension PortfolioMath {
    /// The trades with prices (and dividend amounts) converted to `base` at each trade's date, for
    /// totals and tax in one currency. Fees on buys and sells are in the account currency
    /// (`feesIn`, brokers charge them there) and are converted from it; other fees (withholding
    /// tax on a dividend) are in the listing's currency. Trades in a currency without a rate are
    /// left as they are and their instrument ids returned in `missing`.
    static func converted(_ trades: [Trade], to base: String, fx: FXTable, feesIn account: String? = nil) -> (trades: [Trade], missing: Set<String>) {
        var missing = Set<String>()
        let out = trades.map { t -> Trade in
            guard !t.instrument.currency.isEmpty else { return t }
            guard let f = fx.factor(from: t.instrument.currency, to: base, on: t.date) else { missing.insert(t.instrument.id); return t }
            var c = t
            c.price *= f
            c.taxBasis = t.taxBasis.map { $0 * f }
            if t.kind == .buy || t.kind == .sell {
                if let account, t.fees != 0 {
                    if let g = fx.factor(from: account, to: base, on: t.date) { c.fees = t.fees * g } else { missing.insert(t.instrument.id) }
                }
            } else {
                c.fees = t.fees * f
            }
            return c
        }
        return (out, missing)
    }
}
