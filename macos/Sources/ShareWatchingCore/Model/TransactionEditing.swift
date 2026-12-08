// SPDX-License-Identifier: Apache-2.0
// Transaction changes shared by the Mac and the iPhone app: save, delete, the bank of a
// transaction, switching a transaction's kind, and CSV import and export.
import Foundation

extension AppData {
    /// The bank of the newest transaction: where a new one most likely happened too.
    public var defaultBank: String? {
        transactions.max { $0.date < $1.date }?.broker
    }

    /// Where an instrument was bought last, so a sell starts at the same bank.
    public func bankOfBuys(_ inst: Instrument) -> String? {
        transactions.filter { $0.kind == .buy && $0.instrument.id == inst.id }.max { $0.date < $1.date }?.broker
    }

    /// Adds a bank with no tariff yet (a unique name). Returns its id.
    @discardableResult
    public mutating func addBank(name: String) -> String {
        var unique = name, n = 2
        while tariffs.contains(where: { $0.name.lowercased() == unique.lowercased() }) { unique = "\(name) \(n)"; n += 1 }
        let t = BrokerTariff(name: unique, venues: [.other: [CommissionTier(upTo: nil)]])
        tariffs.append(t)
        return t.id
    }

    /// A bank by id or name (any case); one not in the list yet is added to it.
    public mutating func resolveBank(_ text: String) -> String {
        if tariffs.contains(where: { $0.id == text }) { return text }
        let key = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let t = tariffs.first(where: { $0.name.lowercased() == key }) { return t.id }
        return addBank(name: text.trimmingCharacters(in: .whitespaces))
    }

    /// Adds a transaction or replaces the one with the same id.
    public mutating func saveTransaction(_ t: Trade) {
        if let i = transactions.firstIndex(where: { $0.id == t.id }) { transactions[i] = t } else { transactions.append(t) }
    }

    public mutating func deleteTransactions(_ ids: Set<UUID>) {
        transactions.removeAll { ids.contains($0.id) }
    }

    /// Marks the transactions as bought, sold or kept at a bank (nil: not said).
    public mutating func setBank(_ bank: String?, for ids: Set<UUID>) {
        for i in transactions.indices where ids.contains(transactions[i].id) { transactions[i].broker = bank }
    }

    /// The securities a transaction can be about: the watchlists', the portfolio's, and its own.
    public func transactionInstruments(including extra: Instrument? = nil) -> [Instrument] {
        var seen = Set<String>(), out: [Instrument] = []
        let all = watchlists.flatMap(\.items).map(\.instrument) + transactions.map(\.instrument) + [extra].compactMap { $0 }
        for i in all where !i.symbol.isEmpty && !i.isCash && seen.insert(i.id).inserted { out.append(i) }
        return out
    }

    /// A new buy of `inst` (or the first watchlist symbol) at `price`, at the usual bank.
    public func newTransaction(_ inst: Instrument?, price: Double?) -> Trade {
        let i = inst ?? watchlists.first?.items.first?.instrument
        return Trade(date: .now, kind: .buy, instrument: i ?? Instrument(symbol: "", providerID: activeProviderID),
                     quantity: 1, price: price ?? 0, broker: defaultBank)
    }

    /// The transactions as CSV: banks by name, unless two share it (then by id, so they don't swap
    /// on reading back).
    public func transactionsCSV() -> String {
        let names = Dictionary(grouping: tariffs, by: { $0.name.lowercased() })
        return PortfolioMath.exportCSV(transactions, brokerName: { id in
            bank(id).flatMap { names[$0.name.lowercased()]?.count == 1 ? $0.name : nil }
        })
    }

    /// Reads transactions from CSV and adds those not there yet (importing the same file twice must
    /// not double every holding). Banks by name or id; one not in the list yet is added to it.
    @discardableResult
    public mutating func importTransactions(csv text: String) throws -> (added: Int, read: Int) {
        let txs = try PortfolioMath.importCSV(text)
        var added = 0
        for var t in txs where !transactions.contains(where: { PortfolioMath.sameTrade($0, t) }) {
            t.broker = t.broker.map { resolveBank($0) }
            transactions.append(t)
            added += 1
        }
        return (added, txs.count)
    }
}

extension Trade {
    /// Switches the kind the way the editor does: cash kinds belong to a cash account in the base
    /// currency (the security is kept in `lastSecurity` to put back), a split starts at 2-for-1 with
    /// no price or fees, and a sell starts at the bank the instrument was bought at.
    public mutating func switchKind(to k: Kind, in data: AppData, lastSecurity: inout Instrument?) {
        let wasCash = kind.isCash
        kind = k
        if k.isCash && !wasCash {
            lastSecurity = instrument
            instrument = .cash(data.baseCurrency)
            quantity = 1
        } else if !k.isCash && wasCash {
            instrument = lastSecurity ?? data.transactionInstruments().first ?? Instrument(symbol: "", providerID: data.activeProviderID)
        }
        if k == .split { price = 0; fees = 0; if quantity == 1 { quantity = 2 } }
        if k == .sell, let b = data.bankOfBuys(instrument) { broker = b }
    }

    /// Whether the editor may save it: a security (or cash account) and, for units, a quantity.
    public var canSave: Bool {
        !instrument.symbol.isEmpty && (kind.isAmount || quantity > 0)
    }
}
