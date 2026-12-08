// SPDX-License-Identifier: Apache-2.0
// Trading through brokers: their configurations, placing and following orders, booking fills
// in the Portfolio, and signing in. Everything goes through the `Broker` protocol, so the same
// code serves the practice broker, a ticket you place yourself and a broker with an API.
import AppKit
import Foundation
import ShareWatchingCore

extension AppModel {
    // MARK: configurations

    func brokerConfig(_ id: String) -> BrokerConfiguration? { desk.brokerConfig(id) }

    /// The broker the order ticket starts with.
    var activeBroker: BrokerConfiguration? { desk.activeBroker }

    func brokerContext() -> BrokerContext { desk.brokerContext() }

    func latestPrice(_ inst: Instrument) -> Double? { quotes[inst.id]?.price }

    func broker(_ id: String) throws -> any Broker { try desk.broker(id) }

    func updateBroker(_ c: BrokerConfiguration) {
        if let i = data.brokers.firstIndex(where: { $0.id == c.id }) {
            guard data.brokers[i] != c else { return }
            let old = data.brokers[i]
            data.brokers[i] = c
            // Rebuilt only when what it is built from changes (not for a name or the Portfolio switch).
            if old.kind != c.kind || old.values != c.values || old.name != c.name { brokerInstances[c.id] = nil }
        } else {
            data.brokers.append(c)
            brokerInstances[c.id] = nil
        }
    }

    /// Adds a broker of a kind (or a preset); practice money is not booked in the Portfolio by default.
    @discardableResult
    func addBroker(kind: String, preset: BrokerConfiguration? = nil) -> String {
        var c = preset ?? BrokerConfiguration(kind: kind, name: BrokerRegistry.shared.kind(kind)?.name ?? kind)
        // Every broker added from a preset gets its own id: the secrets and order history of one
        // removed earlier (orders stay as history under its id) don't attach to the new one.
        if preset != nil { c.id = UUID().uuidString }
        c.addToPortfolio = !isPractice(c)
        updateBroker(c)
        if data.activeBrokerID == nil { data.activeBrokerID = c.id }
        return c.id
    }

    struct BrokerChoice: Identifiable {
        var name: String
        var kind: String
        var preset: BrokerConfiguration?
        var practice: Bool
        var id: String { kind + "/" + (preset?.id ?? "") + "/" + (preset?.bankID ?? "") }
    }

    /// Ways to trade with practice money that belong to no bank (the practice broker).
    var practiceChoices: [BrokerChoice] {
        BrokerRegistry.shared.allKinds.flatMap { k in
            (k.presetsOnly ? [] : [BrokerConfiguration(kind: k.id, name: k.name)]) + k.presets
        }
        .filter { $0.bankID == nil && isPractice($0) }
        .map { BrokerChoice(name: $0.name, kind: $0.kind, preset: $0.kind == BrokerRegistry.practice ? nil : $0, practice: true) }
    }

    /// The ways to connect to one bank or broker of the list: the connections made for it (an
    /// API, its test environment), else an order ticket that opens its website.
    func connectionChoices(for bank: BrokerTariff) -> [BrokerChoice] {
        let made = BrokerRegistry.shared.allKinds.flatMap(\.presets).filter { $0.bankID == bank.id }
        var out = made.map { p -> BrokerChoice in
            var c = p
            c.name = p.name == bank.name || p.name.hasPrefix(bank.name) ? p.name : bank.name + " – " + p.name
            return BrokerChoice(name: c.name + (isPractice(p) ? " (practice money)" : ""), kind: p.kind, preset: c, practice: isPractice(p))
        }
        if !made.contains(where: { $0.kind == BrokerRegistry.ticket }) {
            var values = ["tariffID": bank.id]
            if let w = bank.website, !w.isEmpty { values["url"] = w }
            let ticket = BrokerConfiguration(id: "ticket-" + bank.id, kind: BrokerRegistry.ticket, name: bank.name, values: values)
            out.append(BrokerChoice(name: bank.name + (made.isEmpty ? "" : " – order ticket"), kind: BrokerRegistry.ticket, preset: ticket, practice: false))
        }
        return out
    }

    /// Whether a configuration trades practice money (built to ask, as it depends on its settings).
    func isPractice(_ c: BrokerConfiguration) -> Bool {
        (try? BrokerRegistry.shared.make(c, context: brokerContext()))?.capabilities.practice ?? true
    }

    // MARK: banks and brokers

    /// Adds a bank or broker to the list (without prices yet) and returns its id.
    @discardableResult
    func addBank(name: String) -> String { data.addBank(name: name) }

    /// What still uses a bank: transactions, connections, the plan. It can be removed only when nothing does.
    func bankUses(_ id: String) -> [String] {
        var out: [String] = []
        if BrokerTariff.alwaysPresent.contains(id) { out.append("it is always in the list") }
        let n = data.transactions.filter { $0.broker == id }.count
        if n > 0 { out.append("\(n) transaction\(n == 1 ? "" : "s")") }
        let c = data.brokers.filter { $0.bankID == id }.count
        if c > 0 { out.append("\(c) connection\(c == 1 ? "" : "s") in Settings → Brokers") }
        if id == data.activeTariffID { out.append("it is your main bank") }
        return out
    }

    func removeBank(_ id: String) {
        guard bankUses(id).isEmpty else { return }
        data.tariffs.removeAll { $0.id == id }
        if BrokerTariff.builtIns.contains(where: { $0.id == id }), !data.removedBuiltInBrokers.contains(id) { data.removedBuiltInBrokers.append(id) }
        if data.plan?.tariffID == id { data.plan?.tariffID = nil }
    }

    /// Puts the built-in banks back as they come with the app; banks you added stay.
    func restoreBuiltInBanks() {
        for b in BrokerTariff.builtIns {
            if let i = data.tariffs.firstIndex(where: { $0.id == b.id }) { data.tariffs[i] = b } else { data.tariffs.append(b) }
        }
        data.removedBuiltInBrokers = []
    }

    /// The bank id for a name or id read from a file; a name not in the list is added to it.
    func resolveBank(_ text: String) -> String { data.resolveBank(text) }

    /// Removes a broker and its Keychain items. Its orders stay in the list as history.
    func removeBroker(_ id: String) {
        guard let c = brokerConfig(id) else { return }
        let kind = BrokerRegistry.shared.kind(c.kind)
        for f in kind?.fields ?? [] where f.secret { secrets.set(nil, account: c.secretAccount(f.key)) }
        for k in kind?.internalSecrets ?? [] { secrets.set(nil, account: c.secretAccount(k)) }
        data.brokers.removeAll { $0.id == id }
        brokerInstances[id] = nil
        if data.activeBrokerID == id { data.activeBrokerID = data.brokers.first?.id }
        secretsRevision += 1
    }

    func setBrokerSecret(_ value: String, field: String, broker id: String) {
        guard let c = brokerConfig(id) else { return }
        secrets.set(value.trimmingCharacters(in: .whitespacesAndNewlines), account: c.secretAccount(field))
        brokerInstances[id] = nil
        secretsRevision += 1
    }

    func hasBrokerSecret(field: String, broker id: String) -> Bool {
        _ = secretsRevision
        return brokerConfig(id).map { secrets.exists(account: $0.secretAccount(field)) } ?? false
    }

    // Costs, checks, what can be traded and the orders themselves: the shared desk (Core).

    func tariff(for c: BrokerConfiguration) -> BrokerTariff { desk.tariff(for: c) }

    func estimate(_ inst: Instrument, side: OrderSide, quantity: Double, price: Double, broker c: BrokerConfiguration) -> OrderCost {
        desk.estimate(inst, side: side, quantity: quantity, price: price, broker: c)
    }

    func entryCheck(_ inst: Instrument, side: OrderSide, quantity: Double, price: Double?, broker c: BrokerConfiguration,
                    bars: [Bar], now: Date = .now) -> EntryCheck {
        desk.entryCheck(inst, side: side, quantity: quantity, price: price, broker: c, bars: bars, now: now)
    }

    func sellable(_ inst: Instrument, broker c: BrokerConfiguration, practice: Bool) -> Double {
        desk.sellable(inst, broker: c, practice: practice)
    }

    func practiceCash(_ c: BrokerConfiguration) -> Double? { desk.practiceCash(c) }

    // MARK: orders

    enum ISINSource: Equatable { case saved, name, provider(String) }

    /// The instrument's ISIN: the saved one, one written in its name, or the data provider's
    /// (one request at EODHD, once a session). Nothing is saved here: the trade screen saves the
    /// ISIN of an order you place, so a provider's guess is never kept unchecked.
    func findISIN(_ inst: Instrument) async -> (isin: String, source: ISINSource)? {
        if let s = data.costInfo(for: inst).isin, !s.isEmpty { return (s, .saved) }
        if let n = ISIN.find(in: inst.name) { return (n, .name) }
        guard let p = try? provider(inst.providerID) else { return nil }
        let source = ISINSource.provider(config(inst.providerID)?.name ?? p.displayName)
        if let known = providerISINs[inst.id] { return known.map { ($0, source) } }
        let lookup = isinLookups[inst.id] ?? Task { @MainActor in
            do {
                let found = try await p.isin(for: inst)
                return .success(found.flatMap { ISIN.isValid($0) ? $0.uppercased() : nil })
            } catch { return .failure(error) }
        }
        isinLookups[inst.id] = lookup
        let result = await lookup.value
        isinLookups[inst.id] = nil
        // A failed request (offline, held back) is asked again later; an answer is kept.
        guard case .success(let found) = result else { return nil }
        providerISINs[inst.id] = .some(found)
        return found.map { ($0, source) }
    }

    func validate(_ r: OrderRequest, broker c: BrokerConfiguration, capabilities caps: BrokerCapabilities) throws {
        try desk.validate(r, broker: c, capabilities: caps)
    }

    @discardableResult
    func place(_ r: OrderRequest, via c: BrokerConfiguration) async throws -> BrokerOrder { try await desk.place(r, via: c) }
    func apply(_ u: OrderUpdate, to id: UUID) { desk.apply(u, to: id) }
    func book(_ fills: [OrderFill], order id: UUID) { desk.book(fills, order: id) }
    func shouldAsk(_ o: BrokerOrder, now: Date = .now) -> Bool { desk.shouldAsk(o, now: now) }
    func refreshOrders(force: Bool = false) async { await desk.refreshOrders(force: force) }
    func watchOrders() { desk.watchOrders() }
    var followsOpenOrders: Bool { desk.followsOpenOrders }
    func cancelOrder(_ id: UUID) async throws { try await desk.cancelOrder(id) }
    func recordFill(_ fill: OrderFill, order id: UUID) { desk.recordFill(fill, order: id) }
    func removeOrder(_ id: UUID) { desk.removeOrder(id) }

    // MARK: signing in

    /// Signs in to a broker in the browser: opens its page, catches the redirect on this Mac,
    /// and lets the broker exchange the code. Returns the broker's summary.
    func signIn(broker id: String) async throws -> String {
        guard let b = try broker(id) as? any BrowserSignIn else { throw BrokerError.unsupported("signing in in the browser") }
        signingIn = id
        defer { signingIn = nil }
        let catcher = try LoopbackRedirect(path: b.redirectTemplate.path.isEmpty ? "/" : b.redirectTemplate.path)
        defer { catcher.stop() }
        let redirect = try await catcher.start()
        let state = UUID().uuidString
        let (url, verifier) = try b.signInRequest(redirect: redirect, state: state)
        NSWorkspace.shared.open(url)
        let reply = try await catcher.wait(seconds: 300)
        // Only an answer to this sign-in counts (its state), an error included.
        guard reply["state"] == state else { throw BrokerError.notSignedIn("\(b.displayName): the answer did not match this sign-in") }
        if let e = reply["error"] { throw BrokerError.notSignedIn("\(b.displayName): \(reply["error_description"] ?? e)") }
        guard let code = reply["code"] else { throw BrokerError.notSignedIn("\(b.displayName): no code in the answer") }
        let summary = try await b.completeSignIn(code: code, verifier: verifier, redirect: redirect)
        secretsRevision += 1
        return summary
    }

    func signOut(broker id: String) async {
        guard let b = try? broker(id) as? any BrowserSignIn else { return }
        await b.signOut()
        secretsRevision += 1
    }
}

// MARK: capital gains tax start values

extension AppModel {
    /// The tax start for a ledger whose trades are in `currency` (nil: each listing's own). The
    /// values are kept in the listing's currency and converted at the rate of their day.
    func taxStart(in currency: String?) -> TaxStart {
        let values = data.taxStartValues
        let fx = data.convertCurrencies ? self.fx : nil
        let day = TaxStart.belgium { _ in nil }.valueDate
        return .belgium { inst in
            guard let v = values[inst.id]?.price else { return nil }
            guard let currency, !inst.currency.isEmpty, inst.currency != currency else { return v }
            // Without rates the trades stay in their own currency too (the ledger reports them).
            guard let fx else {
                return Currencies.major(inst.currency).code == Currencies.major(currency).code
                    ? v * Currencies.major(inst.currency).factor / Currencies.major(currency).factor : v
            }
            // Pence to pounds needs no rate; another currency without a rate that day: unknown.
            return fx.factor(from: inst.currency, to: currency, on: day).map { v * $0 }
        }
    }

    /// Buys from before the tax began that carry their own tax basis, by instrument id.
    var ownBasisBeforeTaxStart: [String: [Trade]] {
        let start = TaxStart.belgium { _ in nil }.date
        return Dictionary(grouping: data.transactions.filter { $0.kind == .buy && $0.date < start && $0.taxBasis != nil }, by: \.instrument.id)
    }

    /// Moves the own tax basis of an instrument's buys from before the tax began into its start
    /// value (as the app asked before it knew the start rule), so the higher purchase price
    /// counts for sales up to 2030 again.
    func moveOwnBasisToStartValue(_ id: String) {
        let start = TaxStart.belgium { _ in nil }.date
        let buys = data.transactions.filter { $0.instrument.id == id && $0.kind == .buy && $0.date < start && $0.taxBasis != nil }
        if data.taxStartValues[id] == nil, let b = buys.last?.taxBasis {
            data.taxStartValues[id] = TaxStartValue(price: b, manual: true)
        }
        for i in data.transactions.indices where buys.contains(where: { $0.id == data.transactions[i].id }) {
            data.transactions[i].taxBasis = nil
        }
    }

    /// Splits recorded after the tax began: a provider's history adjusted for them gives the
    /// start value per unit after the split, not per unit held then.
    func splitsSinceTaxStart(_ id: String) -> Bool {
        let start = TaxStart.belgium { _ in nil }.date
        return data.transactions.contains { $0.instrument.id == id && $0.kind == .split && $0.date >= start }
    }

    /// Instruments held at the end of the day before the tax began: those that need a start value.
    var heldAtTaxStart: [Instrument] {
        let start = TaxStart.belgium { _ in nil }.date
        let before = data.transactions.filter { $0.date < start }
        guard let l = try? PortfolioMath.ledger(before, method: data.costMethod) else { return [] }
        return l.positions.filter { $0.quantity > 1e-9 && !$0.instrument.isCash }.map(\.instrument)
    }

    /// Fetches the close of the last trading day before the tax began for holdings without a
    /// start value (one daily-bars request each, once: the value is kept). Returns problems.
    @discardableResult
    func fetchTaxStartValues() async -> [String] {
        let ts = TaxStart.belgium { _ in nil }
        var problems: [String] = []
        for inst in heldAtTaxStart where data.taxStartValues[inst.id] == nil && !taxStartMissing.contains(inst.id) {
            // The demo feed's prices are made up: no tax figures from them.
            if config(inst.providerID)?.kind == ProviderRegistry.demo { continue }
            guard let p = try? provider(inst.providerID) else { problems.append("\(inst.symbol): its data provider was removed"); continue }
            let range = DateInterval(start: ts.date.addingTimeInterval(-21 * 86_400), end: ts.date)
            do {
                let bars = try await cache.bars(provider: p, symbol: inst.symbol, interval: .d1, range: range)
                guard let last = bars.last(where: { $0.time < ts.date && $0.close > 0 }) else {
                    taxStartMissing.insert(inst.id)
                    problems.append("\(inst.symbol): no price for the end of \(Calendar.utcGregorian.component(.year, from: ts.valueDate))")
                    continue
                }
                // Not over a value entered meanwhile.
                if data.taxStartValues[inst.id] == nil {
                    data.taxStartValues[inst.id] = TaxStartValue(price: last.close, manual: false, date: last.time)
                }
            } catch {
                problems.append("\(inst.symbol): \(error.localizedDescription)")
            }
        }
        return problems
    }
}

extension AppModel: OrderDeskHost {
    func latestQuote(_ id: String) -> Quote? { quotes[id] }
    var portfolioPositions: [Position] { (try? positions.get()) ?? [] }
}
