// SPDX-License-Identifier: Apache-2.0
// What the portfolio holds by asset class (shares, bonds, gold, cash), the risk level that
// amounts to, and what is kept at each bank or broker, from the transactions.
import Foundation
import ShareWatchingCore

extension AppModel {
    /// The bank a new transaction starts with: that of the latest one (none when it says none).
    var defaultBank: String? {
        data.transactions.max { $0.date < $1.date }?.broker
    }

    /// Where an instrument was bought last, so a sell starts at the same bank.
    func bankOfBuys(_ inst: Instrument) -> String? {
        data.transactions.filter { $0.kind == .buy && $0.instrument.id == inst.id }.max { $0.date < $1.date }?.broker
    }

    /// Cash in the base currency, adding up what can be converted, and the currencies without a rate.
    func cashInBase(_ byCurrency: [String: Double]) -> (total: Double, missing: [String]) {
        var total = 0.0, missing: [String] = []
        for (c, v) in byCurrency where abs(v) > 0.005 {
            if let b = convert(v, from: c, to: data.baseCurrency) { total += b } else { missing.append(c) }
        }
        return (total, missing.sorted())
    }

    enum MixSource { case yours, provider(FundAllocation), guessed }

    /// Where an instrument's split comes from: your own, the data provider's, or the name guess.
    func mixSource(_ inst: Instrument) -> MixSource {
        if data.assetMix[inst.id] != nil { return .yours }
        if let f = data.fundAllocations[inst.id], f.usable { return .provider(f) }
        return .guessed
    }

    /// Your split of an instrument, else the data provider's, else the one guessed from its name and type.
    func assetMix(_ inst: Instrument) -> AssetMix {
        switch mixSource(inst) {
        case .yours: data.assetMix[inst.id]!
        case .provider(let f): f.mix
        case .guessed: .guess(inst)
        }
    }

    /// Held instruments whose data provider can say what they hold (cash and your own splits left out).
    var askableForMix: [Instrument] {
        heldInstruments.map(\.0).filter { inst in
            !inst.isCash && (try? provider(inst.providerID))?.offersFundAllocation == true
        }
    }

    /// Asks the data provider what each held fund holds, once per instrument (or again with
    /// `again`). Answers are kept; your own splits stay ahead of them.
    func askProviderForMixes(again: Bool = false) async -> (asked: Int, found: Int, errors: [String]) {
        var asked = 0, found = 0, errors: [String] = []
        for inst in askableForMix where again || data.fundAllocations[inst.id] == nil {
            guard let p = try? provider(inst.providerID), p.offersFundAllocation else { continue }
            asked += 1
            do {
                if let f = try await p.fundAllocation(for: inst) {
                    data.fundAllocations[inst.id] = f
                    found += 1
                } else {
                    errors.append("\(inst.symbol): \(p.displayName) has no split for it")
                }
            } catch ProviderError.notInPlan(let what) {
                learnPlan(inst.providerID) { $0.fundamentals = .no }
                errors.append("\(p.displayName): your plan doesn't include \(what)")
                break
            } catch {
                errors.append("\(inst.symbol): \(error.localizedDescription)")
                if case ProviderError.quotaExceeded = error { break }
            }
        }
        return (asked, found, errors)
    }

    /// The fund's page on justETF, by its ISIN (saved, in the name, or found by the data provider:
    /// one request at EODHD, once a session), else a search there.
    func fundPage(_ inst: Instrument) async -> URL {
        if let found = await findISIN(inst) { return FundPage.justETF(isin: found.isin) }
        return FundPage.justETFSearch(inst)
    }

    /// Money held elsewhere (from the allocation groups) with what it is.
    var elsewhere: [(AssetClass, Double)] { data.allocation.map { ($0.outsideClass, $0.outside) } }

    /// The holdings still held, with their value in the base currency.
    var heldInstruments: [(Instrument, Double)] {
        guard case .success(let ps) = positions else { return [] }
        let values = holdingValues()
        return ps.filter { $0.quantity > 0 }.map { ($0.instrument, values[$0.id] ?? 0) }
    }

    /// Everything by asset class: the holdings, the cash account and money held elsewhere.
    var assetBreakdown: AssetBreakdown {
        let cash = cashBalances
        return AssetBreakdown.of(holdings: heldInstruments, cash: cash.hasAccount ? cashInBase(cash.byCurrency).total : 0,
                                 elsewhere: elsewhere, mix: assetMix)
    }

    struct BankHoldings: Identifiable {
        /// The bank's id, or "" for transactions that don't say.
        var id: String
        var name: String
        var holdings: [(instrument: Instrument, quantity: Double, value: Double)]
        /// Cash at the bank in the base currency, when deposits or withdrawals are marked with it.
        var cash: Double?
        /// Holdings without a price or exchange rate, left out of the value.
        var unpriced: [String] = []
        var breakdown: AssetBreakdown
        /// Why the figures don't add up (sold more there than bought there).
        var problem: String?
        var value: Double { holdings.map(\.value).reduce(0, +) + max(0, cash ?? 0) }
    }

    /// What is held at each bank, from the transactions marked with it. Splits count everywhere.
    var bankHoldings: [BankHoldings] {
        let keepsCash = cashBalances.hasAccount
        let ids = Set(data.transactions.filter { $0.kind != .split }.map { $0.broker ?? "" })
        let order = data.tariffs.map(\.id) + [""]
        return ids.sorted { (order.firstIndex(of: $0) ?? order.count) < (order.firstIndex(of: $1) ?? order.count) }.map { id in
            let txs = data.transactions.filter { ($0.broker ?? "") == id || $0.kind == .split }
            let name = id.isEmpty ? "Bank not said" : data.bank(id)?.name ?? id
            do {
                let l = try PortfolioMath.ledger(txs, method: data.costMethod, fees: feeCurrency)
                var held: [(Instrument, Double, Double)] = [], unpriced: [String] = []
                for p in l.positions where p.quantity > 1e-9 {
                    // At today's price in the base currency; without one, the cost converted today.
                    let native = p.marketValue(quotes[p.id]?.price) ?? p.costBasis
                    if let v = toBase(native, p.instrument.currency) { held.append((p.instrument, p.quantity, v)) }
                    else { unpriced.append(p.instrument.symbol) }
                }
                // Cash only where money is put in or taken out at this bank: buys alone would show
                // the bank as owing what was paid from an account that isn't marked.
                let ownCash = keepsCash && txs.contains { ($0.kind == .deposit || $0.kind == .withdrawal) && ($0.broker ?? "") == id }
                let cash = ownCash ? cashInBase(l.cash).total : nil
                let b = AssetBreakdown.of(holdings: held.map { ($0.0, $0.2) }, cash: cash ?? 0, mix: assetMix)
                return BankHoldings(id: id, name: name, holdings: held.map { (instrument: $0.0, quantity: $0.1, value: $0.2) },
                                    cash: cash, unpriced: unpriced, breakdown: b)
            } catch {
                return BankHoldings(id: id, name: name, holdings: [], cash: nil, breakdown: AssetBreakdown(),
                                    problem: error.localizedDescription + " here: mark the buys and sells with the same bank.")
            }
        }
    }
}
