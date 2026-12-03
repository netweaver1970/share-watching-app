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
        /// `quantity` is the ratio: new units per old unit (2 for a 2-for-1 split, 0.1 for 1-for-10).
        case split = "Split"
        /// Cash: `price` is the amount, in the cash instrument's currency.
        case deposit = "Deposit", withdrawal = "Withdrawal", interest = "Interest", charge = "Costs"
        public var id: String { rawValue }
        /// Moves cash only (no instrument).
        public var isCash: Bool { [.deposit, .withdrawal, .interest, .charge].contains(self) }
        /// The amount is a total, not a price per unit.
        public var isAmount: Bool { isCash || self == .dividend }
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

extension Instrument {
    public static let cashProvider = "cash"
    /// The pseudo-instrument of a cash account in `currency`.
    public static func cash(_ currency: String) -> Instrument {
        Instrument(symbol: "CASH", name: "Cash", currency: currency, providerID: cashProvider)
    }
    public var isCash: Bool { providerID == Self.cashProvider }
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
    /// Cash by major currency (deposits, withdrawals, trades, dividends, interest and costs).
    public var cash: [String: Double] = [:]
    /// Interest received and costs paid on the cash accounts.
    public var interest: Double = 0
    public var costs: Double = 0
    /// Whether there are deposits or withdrawals (without them the cash balance only mirrors trades).
    public var hasCashAccount = false
}

public enum PortfolioMath {
    public static func positions(_ txs: [Trade], method: CostMethod, fees: FeeCurrency? = nil) throws -> [Position] {
        try ledger(txs, method: method, fees: fees).positions
    }

    /// Fees on buys and sells are in the account currency (brokers charge them there). With
    /// this, the native ledger takes them out of that cash account and adds them to the cost in
    /// the listing's units; without it (no exchange rate) they count as the listing's currency.
    public struct FeeCurrency: Sendable {
        public var account: String
        /// Account-currency amount → this many units of the given currency on that date.
        public var factor: @Sendable (_ to: String, _ on: Date) -> Double?
        public init(account: String, factor: @escaping @Sendable (_ to: String, _ on: Date) -> Double?) {
            self.account = account
            self.factor = factor
        }
    }

    /// One pass over the transactions: positions, every realised sale, and the lots still held.
    public static func ledger(_ txs: [Trade], method: CostMethod, fees feeCurrency: FeeCurrency? = nil) throws -> Ledger {
        var lots: [String: [Lot]] = [:]
        var pos: [String: Position] = [:]
        var sales: [RealisedSale] = []
        var cash: [String: Double] = [:]
        var interest = 0.0, costs = 0.0, hasCash = false
        for t in chronological(txs) {
            let k = t.instrument.id
            // Cash in the major unit (pence to pounds).
            let (ccy, factor) = Currencies.major(t.instrument.currency)
            if t.kind.isCash {
                switch t.kind {
                case .deposit: cash[ccy, default: 0] += t.price * factor; hasCash = true
                case .withdrawal: cash[ccy, default: 0] -= t.price * factor; hasCash = true
                case .interest:
                    cash[ccy, default: 0] += (t.price - t.fees) * factor
                    interest += t.price - t.fees
                default:
                    cash[ccy, default: 0] -= (t.price + t.fees) * factor
                    costs += t.price + t.fees
                }
                continue
            }
            var p = pos[k] ?? Position(instrument: t.instrument, quantity: 0, costBasis: 0, realised: 0)
            // A buy's or sell's fees in the listing's units, and the cash account they come from.
            var fees = t.fees
            var feeCash: (String, Double)? = nil
            if let fc = feeCurrency, t.kind == .buy || t.kind == .sell, t.fees != 0,
               let f = fc.factor(t.instrument.currency, t.date) {
                fees = t.fees * f
                feeCash = (Currencies.major(fc.account).code, t.fees)
            }
            let cashFees = feeCash == nil ? fees : 0
            switch t.kind {
            case .buy:
                guard t.quantity > 0 else { continue }
                if let (acc, amount) = feeCash { cash[acc, default: 0] -= amount }
                let unit = (t.quantity * t.price + fees) / t.quantity
                let taxUnit = t.taxBasis.map { $0 + fees / t.quantity } ?? unit
                lots[k, default: []].append(Lot(date: t.date, quantity: t.quantity, unitCost: unit, unitTaxCost: taxUnit))
                if method == .average { lots[k] = [Lot.merge(lots[k]!)] }
                p.quantity += t.quantity
                p.costBasis += t.quantity * t.price + fees
                cash[ccy, default: 0] -= (t.quantity * t.price + cashFees) * factor
            case .sell:
                guard t.quantity <= p.quantity + 1e-9 else { throw PortfolioError.oversold(symbol: t.instrument.symbol, date: t.date) }
                if let (acc, amount) = feeCash { cash[acc, default: 0] -= amount }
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
                let proceeds = t.quantity * t.price - fees
                cash[ccy, default: 0] += (t.quantity * t.price - cashFees) * factor
                p.quantity -= t.quantity
                p.costBasis = max(0, p.costBasis - cost)
                if p.quantity <= 1e-12 { p.quantity = 0; p.costBasis = 0 }
                p.realised += proceeds - cost
                sales.append(RealisedSale(date: t.date, instrument: t.instrument, quantity: t.quantity,
                                          proceeds: proceeds, cost: cost, taxCost: taxCost))
            case .dividend:
                p.realised += t.price - t.fees
                cash[ccy, default: 0] += (t.price - t.fees) * factor
            case .split:
                // More (or fewer) units for the same cost: lots keep their total cost and date.
                let r = t.quantity
                guard r > 0, r.isFinite else { continue }
                lots[k] = lots[k]?.map { Lot(date: $0.date, quantity: $0.quantity * r, unitCost: $0.unitCost / r, unitTaxCost: $0.unitTaxCost / r) }
                p.quantity *= r
            case .deposit, .withdrawal, .interest, .charge:
                break
            }
            pos[k] = p
        }
        return Ledger(positions: pos.values.sorted { $0.instrument.symbol < $1.instrument.symbol },
                      sales: sales, openLots: lots.filter { !$0.value.isEmpty },
                      cash: cash, interest: interest, costs: costs, hasCashAccount: hasCash)
    }

    /// Splits after a holding's first buy that have no split transaction yet (within a day).
    /// In date order; on the same day money comes in before it goes out (deposits, buys and
    /// splits before sells and withdrawals), whatever the hidden time of day each was entered at.
    public static func chronological(_ txs: [Trade]) -> [Trade] {
        let cal = Calendar.current
        func rank(_ k: Trade.Kind) -> Int { k == .sell || k == .withdrawal ? 1 : 0 }
        return txs.sorted {
            let a = cal.startOfDay(for: $0.date), b = cal.startOfDay(for: $1.date)
            if a != b { return a < b }
            if rank($0.kind) != rank($1.kind) { return rank($0.kind) < rank($1.kind) }
            return $0.date < $1.date
        }
    }

    /// The same trade, as far as an import can tell: same day, kind, instrument, units and price.
    public static func sameTrade(_ a: Trade, _ b: Trade) -> Bool {
        Calendar.current.isDate(a.date, inSameDayAs: b.date) && a.kind == b.kind && a.instrument.id == b.instrument.id
            && abs(a.quantity - b.quantity) < 1e-9 && abs(a.price - b.price) < 1e-9
    }

    public static func splitSuggestions(_ splits: [StockSplit], instrument: Instrument, trades: [Trade]) -> [Trade] {
        let mine = trades.filter { $0.instrument.id == instrument.id }
        guard let first = mine.filter({ $0.kind == .buy }).map(\.date).min() else { return [] }
        return splits.filter { s in
            s.date > first && !mine.contains { $0.kind == .split && abs($0.date.timeIntervalSince(s.date)) < 86_400 }
        }.map { s in
            Trade(date: s.date, kind: .split, instrument: instrument, quantity: s.ratio, price: 0,
                  note: "Split \(s.label) from the provider's corporate actions")
        }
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
        for (i, (n, f)) in csvRecords(text).enumerated() {
            // A header row is skipped; a file without one keeps its first trade.
            if i == 0 && f.first?.trimmingCharacters(in: .whitespaces).lowercased() == "date" { continue }
            guard f.count >= 9 else { throw PortfolioError.badCSV(line: n, reason: "expected at least 9 columns") }
            guard let date = TimeFormat.date.parse(f[0]) ?? TimeFormat.iso8601.parse(f[0]),
                  let kind = Trade.Kind(rawValue: f[1].capitalized),
                  let q = Double(f[6]), let p = Double(f[7]) else {
                throw PortfolioError.badCSV(line: n, reason: "bad date, kind, quantity or price")
            }
            let inst = Instrument(symbol: f[3], name: f[4], currency: f[5], providerID: f[2])
            out.append(Trade(date: date, kind: kind, instrument: inst, quantity: q, price: p,
                                   fees: Double(f[8]) ?? 0, note: f.count > 9 ? f[9] : "",
                                   taxBasis: f.count > 10 ? Double(f[10]) : nil))
        }
        return out
    }

    /// The records of a CSV text with the line each starts on: a quoted field may hold a line
    /// break (a note written over two lines) and then belongs to the same record. Empty lines are skipped.
    static func csvRecords(_ text: String) -> [(line: Int, fields: [String])] {
        var out: [(Int, [String])] = []
        var fields: [String] = [], cur = "", quoted = false, afterQuote = false
        var line = 1, start = 1
        func endRecord() {
            fields.append(cur)
            if !(fields.count == 1 && fields[0].trimmingCharacters(in: .whitespaces).isEmpty) { out.append((start, fields)) }
            fields = []; cur = ""
        }
        for c in text {
            if quoted {
                if c == "\"" { quoted = false; afterQuote = true; continue }
                cur.append(c)
                if c.isNewline { line += 1 }
                continue
            }
            // A quote opens a quoted field only at its start (or doubles one just closed);
            // elsewhere it is a character, so a stray one can't swallow the lines after it.
            if c == "\"" && (afterQuote || cur.allSatisfy { $0 == " " || $0 == "\t" }) {
                if afterQuote { cur.append("\"") }  // "" inside quotes is one quote
                quoted = true; afterQuote = false
                continue
            }
            afterQuote = false
            if c == "," { fields.append(cur); cur = "" }
            else if c.isNewline { endRecord(); line += 1; start = line }
            else { cur.append(c) }
        }
        if !cur.isEmpty || !fields.isEmpty { endRecord() }
        return out
    }
}
