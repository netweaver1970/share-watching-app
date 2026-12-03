// SPDX-License-Identifier: Apache-2.0
// Trade-based portfolio: FIFO or average cost, realised and unrealised P/L, CSV in and out.
import Foundation

public enum CostMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case fifo = "FIFO", average = "Average cost"
    public var id: String { rawValue }
}

public struct Trade: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case buy = "Buy", sell = "Sell", dividend = "Dividend"
        public var id: String { rawValue }
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    public var instrument: Instrument
    public var quantity: Double
    /// Per unit for buy/sell; total amount for a dividend.
    public var price: Double
    public var fees: Double
    public var note: String
    /// Buys only: the per-unit acquisition value for capital gains tax when it differs from the
    /// price paid (e.g. the 31 Dec 2025 value for shares bought before the Belgian tax began).
    public var taxBasis: Double?

    public init(id: UUID = UUID(), date: Date, kind: Kind, instrument: Instrument, quantity: Double,
                price: Double, fees: Double = 0, note: String = "", taxBasis: Double? = nil) {
        self.taxBasis = taxBasis
        self.id = id
        self.date = date
        self.kind = kind
        self.instrument = instrument
        self.quantity = quantity
        self.price = price
        self.fees = fees
        self.note = note
    }
}

public struct Position: Identifiable, Hashable, Sendable {
    public var instrument: Instrument
    public var quantity: Double
    public var costBasis: Double       // of the units still held, fees included
    public var realised: Double        // from sells and dividends, net of fees
    public var id: String { instrument.id }
    public var averageCost: Double { quantity > 0 ? costBasis / quantity : 0 }

    public func marketValue(_ price: Double?) -> Double? { price.map { $0 * quantity } }
    public func unrealised(_ price: Double?) -> Double? { marketValue(price).map { $0 - costBasis } }
    public func unrealisedPercent(_ price: Double?) -> Double? {
        guard costBasis > 0, let u = unrealised(price) else { return nil }
        return u / costBasis * 100
    }
}

public enum PortfolioError: LocalizedError, Equatable {
    case oversold(symbol: String, date: Date)
    case badCSV(line: Int, reason: String)
    public var errorDescription: String? {
        switch self {
        case .oversold(let s, let d): "Sold more \(s) than held on \(d.formatted(date: .abbreviated, time: .omitted))"
        case .badCSV(let l, let r): "CSV line \(l): \(r)"
        }
    }
}

/// Units bought together and still held. `unitCost` includes buy fees; `unitTaxCost` is the
/// acquisition value used for capital gains tax (the same unless the trade sets a tax basis).
public struct Lot: Hashable, Sendable {
    public var date: Date
    public var quantity: Double
    public var unitCost: Double
    public var unitTaxCost: Double

    static func merge(_ lots: [Lot]) -> Lot {
        let q = lots.map(\.quantity).reduce(0, +)
        guard q > 0 else { return lots.last! }
        return Lot(date: lots.last!.date, quantity: q,
                   unitCost: lots.map { $0.quantity * $0.unitCost }.reduce(0, +) / q,
                   unitTaxCost: lots.map { $0.quantity * $0.unitTaxCost }.reduce(0, +) / q)
    }
}

/// One sale: proceeds net of fees, the cost of the units sold, and their tax acquisition value.
public struct RealisedSale: Hashable, Sendable {
    public var date: Date
    public var instrument: Instrument
    public var quantity: Double
    public var proceeds: Double
    public var cost: Double
    public var taxCost: Double
    public var gain: Double { proceeds - cost }
    public var taxableGain: Double { proceeds - taxCost }
}

public struct Ledger: Sendable {
    public var positions: [Position]
    public var sales: [RealisedSale]
    /// By Instrument.id, oldest first (FIFO) or one merged lot (average cost).
    public var openLots: [String: [Lot]]
}

public enum PortfolioMath {
    public static func positions(_ txs: [Trade], method: CostMethod) throws -> [Position] {
        try ledger(txs, method: method).positions
    }

    /// One pass over the transactions: positions, every realised sale, and the lots still held.
    public static func ledger(_ txs: [Trade], method: CostMethod) throws -> Ledger {
        var lots: [String: [Lot]] = [:]
        var pos: [String: Position] = [:]
        var sales: [RealisedSale] = []
        for t in txs.sorted(by: { $0.date < $1.date }) {
            let k = t.instrument.id
            var p = pos[k] ?? Position(instrument: t.instrument, quantity: 0, costBasis: 0, realised: 0)
            switch t.kind {
            case .buy:
                guard t.quantity > 0 else { continue }
                let unit = (t.quantity * t.price + t.fees) / t.quantity
                let taxUnit = t.taxBasis.map { $0 + t.fees / t.quantity } ?? unit
                lots[k, default: []].append(Lot(date: t.date, quantity: t.quantity, unitCost: unit, unitTaxCost: taxUnit))
                if method == .average { lots[k] = [Lot.merge(lots[k]!)] }
                p.quantity += t.quantity
                p.costBasis += t.quantity * t.price + t.fees
            case .sell:
                guard t.quantity <= p.quantity + 1e-9 else { throw PortfolioError.oversold(symbol: t.instrument.symbol, date: t.date) }
                var cost = 0.0, taxCost = 0.0
                var remaining = t.quantity
                var l = lots[k] ?? []
                while remaining > 1e-12, !l.isEmpty {
                    let take = min(remaining, l[0].quantity)
                    cost += take * l[0].unitCost
                    taxCost += take * l[0].unitTaxCost
                    l[0].quantity -= take
                    remaining -= take
                    if l[0].quantity <= 1e-12 { l.removeFirst() }
                }
                lots[k] = l
                let proceeds = t.quantity * t.price - t.fees
                p.quantity -= t.quantity
                p.costBasis = max(0, p.costBasis - cost)
                if p.quantity <= 1e-12 { p.quantity = 0; p.costBasis = 0 }
                p.realised += proceeds - cost
                sales.append(RealisedSale(date: t.date, instrument: t.instrument, quantity: t.quantity,
                                          proceeds: proceeds, cost: cost, taxCost: taxCost))
            case .dividend:
                p.realised += t.price - t.fees
            }
            pos[k] = p
        }
        return Ledger(positions: pos.values.sorted { $0.instrument.symbol < $1.instrument.symbol },
                      sales: sales, openLots: lots.filter { !$0.value.isEmpty })
    }

    static let header = "date,kind,provider,symbol,name,currency,quantity,price,fees,note,tax_basis"

    public static func exportCSV(_ txs: [Trade]) -> String {
        func esc(_ s: String) -> String { s.contains(where: { ",\"\n".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        let rows = txs.sorted { $0.date < $1.date }.map { t in
            [TimeFormat.date.format(t.date), t.kind.rawValue, t.instrument.providerID, t.instrument.symbol, t.instrument.name,
             t.instrument.currency, String(t.quantity), String(t.price), String(t.fees), t.note,
             t.taxBasis.map { String($0) } ?? ""].map(esc).joined(separator: ",")
        }
        return ([header] + rows).joined(separator: "\n") + "\n"
    }

    public static func importCSV(_ text: String) throws -> [Trade] {
        var out: [Trade] = []
        for (n, line) in text.split(whereSeparator: \.isNewline).enumerated() where n > 0 {
            let f = splitCSV(String(line))
            guard f.count >= 9 else { throw PortfolioError.badCSV(line: n + 1, reason: "expected 10 columns") }
            guard let date = TimeFormat.date.parse(f[0]) ?? TimeFormat.iso8601.parse(f[0]),
                  let kind = Trade.Kind(rawValue: f[1].capitalized),
                  let q = Double(f[6]), let p = Double(f[7]) else {
                throw PortfolioError.badCSV(line: n + 1, reason: "bad date, kind, quantity or price")
            }
            let inst = Instrument(symbol: f[3], name: f[4], currency: f[5], providerID: f[2])
            out.append(Trade(date: date, kind: kind, instrument: inst, quantity: q, price: p,
                                   fees: Double(f[8]) ?? 0, note: f.count > 9 ? f[9] : "",
                                   taxBasis: f.count > 10 ? Double(f[10]) : nil))
        }
        return out
    }

    static func splitCSV(_ line: String) -> [String] {
        var fields: [String] = [], cur = "", quoted = false
        var it = line.makeIterator()
        while let c = it.next() {
            if quoted {
                if c == "\"" {
                    if let n = it.next() {
                        if n == "\"" { cur.append("\"") } else { quoted = false; if n == "," { fields.append(cur); cur = "" } else { cur.append(n) } }
                    } else { quoted = false }
                } else { cur.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "," { fields.append(cur); cur = "" }
            else { cur.append(c) }
        }
        fields.append(cur)
        return fields
    }
}
