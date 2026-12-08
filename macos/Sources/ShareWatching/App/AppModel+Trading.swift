// SPDX-License-Identifier: Apache-2.0
// Trading through brokers: their configurations, placing and following orders, booking fills
// in the Portfolio, and signing in. Everything goes through the `Broker` protocol, so the same
// code serves the practice broker, a ticket you place yourself and a broker with an API.
import AppKit
import Foundation
import ShareWatchingCore

enum TradeError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let m): m }
    }
}

extension AppModel {
    // MARK: configurations

    func brokerConfig(_ id: String) -> BrokerConfiguration? { data.brokers.first { $0.id == id } }

    /// The broker the order ticket starts with.
    var activeBroker: BrokerConfiguration? { data.activeBrokerID.flatMap(brokerConfig) ?? data.brokers.first }

    func brokerContext() -> BrokerContext {
        BrokerContext(secrets: secrets, price: { [weak self] inst in await self?.latestPrice(inst) })
    }

    func latestPrice(_ inst: Instrument) -> Double? { quotes[inst.id]?.price }

    func broker(_ id: String) throws -> any Broker {
        if let b = brokerInstances[id] { return b }
        guard let c = brokerConfig(id) else { throw BrokerError.unsupported("the broker was removed") }
        let b = try BrokerRegistry.shared.make(c, context: brokerContext())
        brokerInstances[id] = b
        return b
    }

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
    func addBank(name: String) -> String {
        var unique = name, n = 2
        while data.tariffs.contains(where: { $0.name.lowercased() == unique.lowercased() }) { unique = "\(name) \(n)"; n += 1 }
        let t = BrokerTariff(name: unique, venues: [.other: [CommissionTier(upTo: nil)]])
        data.tariffs.append(t)
        return t.id
    }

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
    func resolveBank(_ text: String) -> String {
        if data.tariffs.contains(where: { $0.id == text }) { return text }
        let key = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let t = data.tariffs.first(where: { $0.name.lowercased() == key }) { return t.id }
        return addBank(name: text.trimmingCharacters(in: .whitespaces))
    }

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

    /// The tariff the app estimates a broker's costs with.
    func tariff(for c: BrokerConfiguration) -> BrokerTariff {
        data.bank(c.bankID) ?? data.activeTariff
    }

    /// The order's estimated costs: tiers in euro, so the amount is converted when it can be.
    func estimate(_ inst: Instrument, side: OrderSide, quantity: Double, price: Double, broker c: BrokerConfiguration) -> OrderCost {
        let native = quantity * price
        let amount = inst.currency.isEmpty ? native : (convert(native, from: inst.currency, to: "EUR") ?? native)
        return CostCalculator.cost(amount: amount, side: side, symbol: inst.symbol, currency: inst.currency,
                                   tariff: tariff(for: c), info: data.costInfo(for: inst))
    }

    /// What to look at before an order (hours, spread, fees, the price against its year).
    func entryCheck(_ inst: Instrument, side: OrderSide, quantity: Double, price: Double?, broker c: BrokerConfiguration,
                    bars: [Bar], now: Date = .now) -> EntryCheck {
        var fees: Double?
        if let p = price, quantity > 0 {
            let cost = estimate(inst, side: side, quantity: quantity, price: p, broker: c)
            let native = quantity * p
            let amount = inst.currency.isEmpty ? native : (convert(native, from: inst.currency, to: "EUR") ?? native)
            if amount > 0 { fees = (cost.total - cost.spread) / amount * 100 }
        }
        let q = quotes[inst.id]
        // Where the price stands is about the market price, not your limit.
        var check = EntryCheck.make(inst, price: q?.price ?? price, previousClose: q?.previousClose, bars: bars, now: now,
                                    spreadPercent: data.costInfo(for: inst).spreadPercent, feesPercent: fees, liveSpread: q?.spreadPercent)
        if let p = q?.price ?? price ?? bars.last?.close, let l = EntryCheck.decline(p, bars: bars, currency: inst.currency) {
            check.lines.append(l)
        }
        // What the order does to your mix (in the base currency).
        if let p = price, quantity > 0 {
            let amount = quantity * p * (fxFactor(inst.currency) ?? 1) * (side == .buy ? 1 : -1)
            let targets = effectiveTargets
            if let l = EntryCheck.allocation(id: inst.id, symbol: inst.symbol, values: holdingValues(), amount: amount,
                                             target: targets.isEmpty ? nil : targets[inst.id] ?? 0) {
                check.lines.append(l)
            }
        }
        // What you wrote last time about it.
        if let e = data.journal.first(where: { $0.instrumentID == inst.id && !$0.why.isEmpty }) {
            var d = "\u{201C}\(e.why)\u{201D}"
            if !e.changeMind.isEmpty { d += " Would change your mind: \u{201C}\(e.changeMind)\u{201D}" }
            check.lines.append(EntryCheck.Line(.neutral, "Your journal, \(e.date.formatted(date: .abbreviated, time: .omitted)) (\(e.kind.rawValue.lowercased()))", d))
        }
        return check
    }

    // MARK: what can be traded

    /// Units that can be sold through a broker: its practice holdings, or the Portfolio's, less
    /// what open sell orders already set aside.
    func sellable(_ inst: Instrument, broker c: BrokerConfiguration, practice: Bool) -> Double {
        let held = practice
            ? OrderBook.holdings(data.brokerOrders, broker: c.id)[inst.id] ?? 0
            : (try? positions.get())?.first { $0.id == inst.id }?.quantity ?? 0
        return max(0, held - OrderBook.reserved(data.brokerOrders, broker: c.id, instrument: inst.id).units)
    }

    /// Practice cash left, in the broker's currency (nil when a rate is missing).
    func practiceCash(_ c: BrokerConfiguration) -> Double? {
        let ccy = (c.values["currency"]?.isEmpty == false ? c.values["currency"]! : "EUR").uppercased()
        var total = c.values["startingCash"].flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } ?? 10_000
        let reserved = OrderBook.reserved(data.brokerOrders, broker: c.id).buyValue
        for (cur, v) in OrderBook.cashFlows(data.brokerOrders, broker: c.id, account: ccy).merging(reserved.mapValues { -$0 }, uniquingKeysWith: +) {
            guard let x = cur.isEmpty || cur.uppercased() == ccy ? v : convert(v, from: cur, to: ccy) else { return nil }
            total += x
        }
        return total
    }

    // MARK: orders

    /// Checks an order before it goes out. Throws with the reason it can't.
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
        guard r.quantity > 0, r.quantity.isFinite else { throw TradeError.invalid("Enter a quantity above 0.") }
        if !caps.fractional && r.quantity != r.quantity.rounded() { throw TradeError.invalid("\(c.name) trades whole units only.") }
        if r.type == .limit, !(r.limitPrice.map { $0 > 0 } ?? false) { throw TradeError.invalid("Enter a limit price.") }
        if caps.needsISIN && (r.isin ?? "").isEmpty { throw TradeError.invalid("\(c.name) needs the ISIN.") }
        if caps.needsISIN, let i = r.isin, !ISIN.isValid(i) { throw TradeError.invalid("\(i) is not a valid ISIN: check it.") }
        if r.type == .limit && r.currencyDiffers {
            throw TradeError.invalid("The limit is in \(r.instrument.currency), but this listing at \(c.name) trades in \(r.brokerInstrument.currency). Choose the \(r.instrument.currency) listing, or use a market order.")
        }
        if r.type == .market && r.duration != .day { throw TradeError.invalid("A market order is a day order.") }
        if r.side == .sell {
            let can = sellable(r.instrument, broker: c, practice: caps.practice)
            if r.quantity > can + 1e-9 {
                throw TradeError.invalid("You can sell at most \(can.formatted()) \(r.instrument.symbol)" + (caps.practice ? " with practice money." : " (Portfolio, less open sell orders)."))
            }
        } else if caps.practice, c.kind == BrokerRegistry.practice, let cash = practiceCash(c) {
            let price = r.limitPrice ?? latestPrice(r.instrument) ?? 0
            let ccy = (c.values["currency"]?.isEmpty == false ? c.values["currency"]! : "EUR").uppercased()
            let need = (convert(r.quantity * price, from: r.instrument.currency, to: ccy) ?? r.quantity * price) + (r.estimatedFees ?? 0)
            if need > cash + 0.005 { throw TradeError.invalid("Not enough practice cash: \(Fmt.money(cash)) \(ccy) left, the order needs about \(Fmt.money(need)).") }
        }
    }

    /// Places an order through a broker. The order is kept before it is sent, so an answer that
    /// gets lost (a timeout) leaves an order to check, not one to send again. One at a time.
    @discardableResult
    func place(_ r: OrderRequest, via c: BrokerConfiguration) async throws -> BrokerOrder {
        guard !placingOrder else { throw TradeError.invalid("Another order is on its way: wait for its answer.") }
        let b = try broker(c.id)
        try validate(r, broker: c, capabilities: b.capabilities)
        placingOrder = true
        defer { placingOrder = false }
        let o = BrokerOrder(brokerID: c.id, brokerName: c.name, practice: b.capabilities.practice, request: r, status: .unknown,
                            message: "Sending to \(c.name)…", book: c.addToPortfolio)
        data.brokerOrders.insert(o, at: 0)
        sendingOrder = o.id
        defer { sendingOrder = nil }
        do {
            let u = try await b.place(r, reference: o.id.uuidString)
            if let i = data.brokerOrders.firstIndex(where: { $0.id == o.id }) { data.brokerOrders[i].message = nil }
            apply(u, to: o.id)
        } catch {
            guard let i = data.brokerOrders.firstIndex(where: { $0.id == o.id }) else { throw error }
            if BrokerError.outcomeUncertain(error) {
                data.brokerOrders[i].message = "No clear answer from \(c.name) (\(error.localizedDescription)). The order may have reached it: the app checks; don't send it again."
                watchOrders()
            } else {
                data.brokerOrders[i].status = .rejected
                data.brokerOrders[i].message = error.localizedDescription
            }
            throw error
        }
        watchOrders()
        return data.brokerOrders.first { $0.id == o.id } ?? o
    }

    /// Applies a broker's update to a kept order and books the fills it adds.
    func apply(_ u: OrderUpdate, to id: UUID) {
        guard let i = data.brokerOrders.firstIndex(where: { $0.id == id }) else { return }
        var cur = data.brokerOrders[i]
        let fills = OrderBook.apply(u, to: &cur, at: .now)
        if cur != data.brokerOrders[i] { data.brokerOrders[i] = cur }
        book(fills, order: id)
    }

    /// Books fills as Portfolio trades when the order was placed to be.
    func book(_ fills: [OrderFill], order id: UUID) {
        guard !fills.isEmpty, let i = data.brokerOrders.firstIndex(where: { $0.id == id }), data.brokerOrders[i].book else { return }
        for f in fills {
            // Practice money is held at no bank, even when it is booked.
            let o = data.brokerOrders[i]
            let t = OrderBook.trade(f, of: o, bank: o.practice ? nil : brokerConfig(o.brokerID)?.bankID)
            data.transactions.append(t)
            data.brokerOrders[i].tradeIDs.append(t.id)
        }
    }

    /// Whether to ask a broker about an order now: every time while it is working, at most once a
    /// minute while its state is unknown, and no more after a day of not knowing.
    func shouldAsk(_ o: BrokerOrder, now: Date = .now) -> Bool {
        guard o.status.isOpen, o.status != .ticket, o.id != sendingOrder else { return false }
        guard o.status == .unknown else { return true }
        if now.timeIntervalSince(o.updated) > 86_400 { return false }
        return orderAsked[o.id].map { now.timeIntervalSince($0) >= 60 } ?? true
    }

    /// Asks the brokers about their open orders and books what filled.
    func refreshOrders(force: Bool = false) async {
        for o in data.brokerOrders where force ? (o.status.isOpen && o.status != .ticket && o.id != sendingOrder) : shouldAsk(o) {
            guard let b = try? broker(o.brokerID), b.capabilities.placesOrders else { continue }
            // An order placed with practice money is never asked about at the real-money side, nor the reverse.
            guard b.capabilities.practice == o.practice else {
                if let i = data.brokerOrders.firstIndex(where: { $0.id == o.id }) {
                    let msg = "Placed with \(o.practice ? "practice" : "real") money: switch \(o.brokerName) back to follow it."
                    if data.brokerOrders[i].message != msg { data.brokerOrders[i].message = msg }
                }
                continue
            }
            orderAsked[o.id] = .now
            do {
                let u = try await b.update(o)
                // An answer about an order that changed meanwhile (placed, cancelled, recorded) is
                // dropped: the next look asks again.
                guard let now = data.brokerOrders.first(where: { $0.id == o.id }), now.status.isOpen, now.updated == o.updated,
                      now.fills.count == o.fills.count else { continue }
                apply(u, to: o.id)
            } catch {
                if let i = data.brokerOrders.firstIndex(where: { $0.id == o.id }) {
                    data.brokerOrders[i].message = "Could not ask \(o.brokerName): \(error.localizedDescription)"
                }
            }
        }
    }

    /// Open orders at brokers that report fills are followed every 10 seconds until they close.
    func watchOrders() {
        guard orderTask == nil else { return }
        orderTask = Task { [weak self] in
            while let self, self.followsOpenOrders {
                await self.refreshOrders()
                try? await Task.sleep(for: .seconds(10))
            }
            self?.orderTask = nil
        }
    }

    var followsOpenOrders: Bool {
        let now = Date.now
        return data.brokerOrders.contains { o in
            o.status.isOpen && o.status != .ticket && !(o.status == .unknown && now.timeIntervalSince(o.updated) > 86_400)
                && (try? broker(o.brokerID))?.capabilities.placesOrders == true
        }
    }

    /// Cancels an order. The broker answers at once (a ticket, practice) or confirms later: then the
    /// order stays open, followed, until it says (a fill may still come first).
    func cancelOrder(_ id: UUID) async throws {
        guard let o = data.brokerOrders.first(where: { $0.id == id }), o.status.isOpen else { return }
        guard let b = try? broker(o.brokerID) else {
            // The broker was removed: only the order here can be closed.
            if let i = data.brokerOrders.firstIndex(where: { $0.id == id }) {
                data.brokerOrders[i].status = data.brokerOrders[i].fills.isEmpty ? .cancelled : .filled
                data.brokerOrders[i].updated = .now
            }
            return
        }
        if let u = try await b.cancel(o) {
            apply(u, to: id)
        } else if let i = data.brokerOrders.firstIndex(where: { $0.id == id }) {
            data.brokerOrders[i].message = "Cancel asked at \(o.brokerName): waiting for it to confirm."
            orderAsked[id] = nil
            watchOrders()
        }
    }

    /// Records an execution you report (a ticket, or an order whose state the broker doesn't give).
    func recordFill(_ fill: OrderFill, order id: UUID) {
        guard let i = data.brokerOrders.firstIndex(where: { $0.id == id }) else { return }
        var o = data.brokerOrders[i]
        OrderBook.record(fill, in: &o)
        if o.status == .filled { o.message = nil }
        data.brokerOrders[i] = o
        book([fill], order: id)
    }

    /// Takes a closed order off the list. It is kept hidden: practice cash and holdings come from
    /// the orders, and trades it booked stay in the Portfolio.
    func removeOrder(_ id: UUID) {
        guard let i = data.brokerOrders.firstIndex(where: { $0.id == id }), !data.brokerOrders[i].status.isOpen else { return }
        data.brokerOrders[i].hidden = true
    }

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
