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

    public init(id: UUID = UUID(), date: Date, kind: Kind, instrument: Instrument, quantity: Double,
                price: Double, fees: Double = 0, note: String = "") {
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

public enum PortfolioMath {
    public static func positions(_ txs: [Trade], method: CostMethod) throws -> [Position] {
        struct Lot { var qty: Double; var unitCost: Double }
        var lots: [String: [Lot]] = [:]
        var pos: [String: Position] = [:]
        for t in txs.sorted(by: { $0.date < $1.date }) {
            let k = t.instrument.id
            var p = pos[k] ?? Position(instrument: t.instrument, quantity: 0, costBasis: 0, realised: 0)
            switch t.kind {
            case .buy:
                let unit = (t.quantity * t.price + t.fees) / t.quantity
                lots[k, default: []].append(Lot(qty: t.quantity, unitCost: unit))
                p.quantity += t.quantity
                p.costBasis += t.quantity * t.price + t.fees
            case .sell:
                guard t.quantity <= p.quantity + 1e-9 else { throw PortfolioError.oversold(symbol: t.instrument.symbol, date: t.date) }
                var cost = 0.0
                switch method {
                case .average:
                    cost = p.averageCost * t.quantity
                    lots[k] = [Lot(qty: p.quantity - t.quantity, unitCost: p.averageCost)]
                case .fifo:
                    var remaining = t.quantity
                    var l = lots[k] ?? []
                    while remaining > 1e-12, !l.isEmpty {
                        let take = min(remaining, l[0].qty)
                        cost += take * l[0].unitCost
                        l[0].qty -= take
                        remaining -= take
                        if l[0].qty <= 1e-12 { l.removeFirst() }
                    }
                    lots[k] = l
                }
                p.quantity -= t.quantity
                p.costBasis = max(0, p.costBasis - cost)
                if p.quantity <= 1e-12 { p.quantity = 0; p.costBasis = 0 }
                p.realised += t.quantity * t.price - t.fees - cost
            case .dividend:
                p.realised += t.price - t.fees
            }
            pos[k] = p
        }
        return pos.values.sorted { $0.instrument.symbol < $1.instrument.symbol }
    }

    static let header = "date,kind,provider,symbol,name,currency,quantity,price,fees,note"

    public static func exportCSV(_ txs: [Trade]) -> String {
        func esc(_ s: String) -> String { s.contains(where: { ",\"\n".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        let rows = txs.sorted { $0.date < $1.date }.map { t in
            [TimeFormat.date.format(t.date), t.kind.rawValue, t.instrument.providerID, t.instrument.symbol, t.instrument.name,
             t.instrument.currency, String(t.quantity), String(t.price), String(t.fees), t.note].map(esc).joined(separator: ",")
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
                                   fees: Double(f[8]) ?? 0, note: f.count > 9 ? f[9] : ""))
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
